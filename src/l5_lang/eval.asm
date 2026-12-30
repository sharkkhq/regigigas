// src/l5_lang/eval.asm — Layer 5: Regigigas Script Lexer, Parser & Transactional Evaluator
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l2_core/store.asm,
//               src/l2_core/edit_mesh.asm, std/abi/linux.asm, std/mem.asm, std/slab.asm,
//               std/os/vm.asm, std/fmt.asm, std/fmt_float.asm, std/parse.asm, std/ds/bytebuf.asm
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

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/store.asm" as store
import "l2_core/edit_mesh.asm" as em
import "l2_core/csg_fast.hydro" as csg_fast
import "l2_core/csg.asm" as csg
import "l2_core/modeling_ops.hydro" as cad_ops
import "l2_core/brick_tree.asm" as bt
import "l3_domain/tape_verify.asm" as tv
import "l3_domain/sdf/field.asm" as sdf
import "l3_domain/sdf/mesh_sdf.asm" as msdf
import "l3_domain/sdf/to_mesh.asm" as tm
import "l3_domain/remesh.asm" as rm
import "l3_domain/sculpt/sculpt.asm" as sc
import "l3_domain/uv/uv.asm" as uv
import "l3_domain/rig/armature.asm" as rig
import "l3_domain/rig/constraints.asm" as con
import "l3_domain/anim/animation.asm" as anim
import "l3_domain/physics/rigid_sdf.asm" as phys
import "l3_domain/physics/soft_cloth.asm" as cloth
import "l3_domain/physics/fluid_vol.asm" as fvol
import "l3_domain/drawing/drawing.asm" as drw
import "l3_domain/sequencer/sequencer.asm" as seq
import "l3_domain/graph.asm" as ng
import "l4_render/compositor/compositor.asm" as comp
import "l4_render/core/render_core.asm" as rc
import "l6_io/io_util.asm" as iou
import "l6_io/import_glb.asm" as iglb
import "l6_io/import_mesh.asm" as imesh
import "l6_io/codec_model.hydro" as cmod
import "l6_io/codec_pack.hydro" as cpack

MESH_INPUT_BYTES = 67108864
import "l6_io/anim_glb.asm" as aglb
import "l3_domain/modifiers.asm" as mods
import "std/abi/linux.asm" as sys
import "std/math/f64_bits.hydro" as fb
import "std/mem.hydro" as mem
import "std/os/vm.asm" as vm
import "std/parse.hydro" as prs
import "std/ds/bytebuf.asm" as bb

// ---- Unit Scale Constants (to meters, IEEE-754 f64 bits) ----
UNIT_UM_F64         = 0x3EB0C6F7A0B5ED8D    // 1e-6
UNIT_MM_F64         = 0x3F50624DD2F1A9FC    // 0.001
UNIT_CM_F64         = 0x3F847AE147AE147B    // 0.01
UNIT_M_F64          = 0x3FF0000000000000    // 1.0
UNIT_IN_F64         = 0x3F9A027525460AA6    // 0.0254
UNIT_FT_F64         = 0x3FD381D7DBF487FD    // 0.3048
F64_RAD_TO_DEG      = 0x404CA5DC1A63C1F8    // 180.0 / pi
F64_099             = 0x3FEFAE147AE147AE    // 0.99
F64_NEG_099         = 0xBFEFAE147AE147AE    // -0.99
F64_1E_4            = 0x3F1A36E2EB1C432D    // 1e-4
F64_1E_5            = 0x3EE4F8B588E368F1    // 1e-5
F64_1E_7            = 0x3E7AD7F29ABCAF48    // 1e-7
F64_1E_8            = 0x3E45798EE2308C3A    // 1e-8
F64_1E_9            = 0x3E112E0BE826D695    // 1e-9
F64_THREE           = 0x4008000000000000    // 3.0
F64_65535           = 0x40EFFFE000000000    // 65535.0
F64_255             = 0x406FE00000000000    // 255.0
F64_45              = 0x4046800000000000    // 45.0
F64_100             = 0x4059000000000000    // 100.0
F64_180             = 0x4066800000000000    // 180.0
F64_035             = 0x3FD6666666666666    // 0.35
F64_0P1             = 0x3FB999999999999A    // 0.1
F64_0P02            = 0x3F947AE147AE147B    // 0.02
F64_0P01            = 0x3F847AE147AE147B    // 0.01
F64_0P6             = 0x3FE3333333333333    // 0.6
F64_GRAVZ           = 0xC0239EB851EB851F    // -9.81

// Exact Dimensional Unit Kinds
UNIT_NONE           = 0                     // dimensionless
UNIT_LEN            = 1                     // meters
UNIT_ANGLE          = 2                     // radians

EVAL_INIT_VARS      = 64
EVAL_MAX_LOCALS     = 16
EVAL_ALLOC_INIT_CAP = 512
MESH_CHUNK_SLOTS    = 42                    // 16 B hdr + 42 * 96 B EditMesh = 4048 B <= 4096 B
MESH_CHUNK_HDR      = 16

// Shunting-yard math function opcodes (bit 7 = function marker; bit 6 = negate result)
FN_SQRT             = 0x80
FN_SIN              = 0x81
FN_COS              = 0x82
FN_TAN              = 0x83
FN_ABS              = 0x84
FN_FLOOR            = 0x85
FN_CEIL             = 0x86
FN_ROUND            = 0x87
FN_ATAN2            = 0x88
FN_MIN              = 0x89
FN_MAX              = 0x8A
FN_POW              = 0x8B
FN_CLAMP            = 0x8C
FN_LERP             = 0x8D
FN_EASE             = 0x8E
FN_MACRO            = 0x90
FN_NEG_BIT          = 0x40
EVAL_MAX_MACRO_ARGS = 8
EVAL_MAX_MDEPTH     = 4
EVAL_INIT_MACROS    = 16
EVAL_MACRO_FRAME_SZ = 336

// ---- Persistent Parametric Macro (352 bytes) ----
struct EvalMacro, layout=c
	name:        u8[32]                     // +0
	name_len:    u32                        // +32
	param_count: u32                        // +36  0..8
	params:      u8[256]                    // +40  8 * 32 B param names
	param_lens:  u32[8]                     // +296 8 * u32 param name lengths
	body_off:    u64                        // +328 byte offset in EvalMacroTable.arena_ptr
	body_len:    u64                        // +336 byte length of macro body
	_pad:        u64                        // +344..351
end
assert EvalMacro.SIZE == 352

// ---- Dynamic Macro Table + Scratch Frames (lives in 4096 B mmap page) ----
// +0..63 header; +64..1407 expr macro frames (4 * 336 B); +1408..1679 mesh macro save_buf (272 B);
// +1680..1951 tool macro save_buf (272 B); +1952..2303 scratch EvalMacroSpec (352 B);
// +2304..2319 macro snapshot ptr/sz; +2320..2343 EvalSceneMeta ptr/snap_ptr/snap_has
MACRO_EXPR_FRAMES_OFF    = 64
MACRO_MESH_SAVE_OFF      = 1408
MACRO_TOOL_SAVE_OFF      = 1680
MACRO_SNAP_PTR_OFF       = 2304
MACRO_SNAP_SZ_OFF        = 2312
MACRO_SCENE_META_OFF     = 2320
MACRO_SCENE_SNAP_OFF     = 2328
MACRO_SCENE_SNAP_HAS_OFF = 2336

// ---- Track 9B Shared Scene / Rig / Timeline / Compositor Metadata (LOCKED for Wave 9C mcp.asm!) ----
EVAL_MAX_RIG_BONES  = 16
EVAL_MAX_SEQ_STRIPS = 16
EVAL_MAX_RIG_KEYS   = 32
EVAL_SCENE_META_SZ  = 8192

struct EvalRigKey, layout=c
	bone_idx: u32                           // +0
	frame:    u32                           // +4
	rx_rad:   u64                           // +8  f64 radians
	ry_rad:   u64                           // +16 f64 radians
	rz_rad:   u64                           // +24 f64 radians
end
assert EvalRigKey.SIZE == 32

struct EvalSceneMeta, layout=c
	// Matches PtSceneOverrides (144 B) at offset 0 so mcp.asm can pass &meta.has_cam directly!
	has_cam:      u32                       // +0
	has_light:    u32                       // +4
	comp_op:      u32                       // +8   comp.CompOp.* (0 = none)
	comp_p0:      i32                       // +12
	comp_p1:      i32                       // +16
	tone_mode:    u32                       // +20  rc.ToneMode (0=default AGX, rc.ToneMode.AGX/KHRONOS_PBR_NEUTRAL/ACES_2_0)
	cam_pos:      u64[3]                    // +24..47  f64[3] meters
	cam_target:   u64[3]                    // +48..71  f64[3] meters
	cam_fov_deg:  u64                       // +72..79  f64 degrees
	light_pos:    u64[3]                    // +80..103 f64[3] meters
	light_rgb:    u64[3]                    // +104..127 f64[3] linear RGB
	light_radius: u64                       // +128..135 f64 meters
	_pad:         u64                       // +136..143 PtSceneOverrides.post_flags
	// Persistent Rig + Keyframe Animation + Sequencer Timeline (+144..)
	bone_count:   u32                       // +144  0..16
	key_count:    u32                       // +148  0..32
	strip_count:  u32                       // +152  0..16
	seq_fps:      u32                       // +156  default 24
	bones:        u8[4224]                  // +160..4383  16 * rig.Bone.SIZE (16 * 264 = 4224 B)
	keys:         u8[1024]                  // +4384..5407 32 * EvalRigKey.SIZE (32 * 32 = 1024 B)
	strips:       u8[1536]                  // +5408..6943 16 * seq.SeqStrip.SIZE (16 * 96 = 1536 B)
end
assert rig.Bone.SIZE == 264
assert seq.SeqStrip.SIZE == 96
assert EvalSceneMeta.cam_pos == 24
assert EvalSceneMeta.cam_target == 48
assert EvalSceneMeta.cam_fov_deg == 72
assert EvalSceneMeta.light_pos == 80
assert EvalSceneMeta.light_rgb == 104
assert EvalSceneMeta.light_radius == 128
assert EvalSceneMeta._pad == 136
assert EvalSceneMeta.bone_count == 144
assert EvalSceneMeta.bones == 160
assert EvalSceneMeta.keys == 4384
assert EvalSceneMeta.strips == 5408
assert EvalSceneMeta.SIZE == 6944
assert EvalSceneMeta.SIZE <= EVAL_SCENE_META_SZ

struct EvalMacroTable, layout=c
	entries_ptr: u64                        // +0   *EvalMacro[entries_cap]
	entries_cap: u64                        // +8
	entries_msz: u64                        // +16
	count:       u64                        // +24
	arena_ptr:   u64                        // +32  *u8 body text arena
	arena_used:  u64                        // +40
	arena_cap:   u64                        // +48
	snap_count:  u64                        // +56  saved count for session_snapshot/restore
end
assert EvalMacroTable.SIZE == 64

// ---- Persistent Scalar Variable (48 bytes) ----
struct EvalVar, layout=c
	name:      u8[32]                       // +0
	name_len:  u32                          // +32
	unit_kind: u8                           // +36  UNIT_NONE=0, UNIT_LEN=1, UNIT_ANGLE=2
	_pad0:     u8[3]                        // +37..39
	val_f64:   u64                          // +40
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

// ---- Eval Session State (144 bytes, ABI-compatible with McpServer) ----
struct EvalSession, layout=c
	store_ptr:        u64                   // +0   *store.Store
	mesh_head:        u64                   // +8   *MeshChunk (4096 B chained pages, 42 EditMesh/page)
	mesh_free_head:   u64                   // +16  *EditMesh intrusive free-list head
	alloc_cap:        u64                   // +24  capacity (entries) of alloc_ptr
	var_cap:          u64                   // +32  capacity (entries) of vars_ptr (starts 64, grows dynamically)
	vars_map_sz:      u64                   // +40  allocated mmap byte size of vars_ptr
	snap_ptr:         u64                   // +48  *EvalVar snapshot buffer for session_snapshot/restore
	snap_map_sz:      u64                   // +56  allocated mmap byte size of snap_ptr
	snap_unit_scale:  u64                   // +64  saved unit_scale for session_snapshot
	snap_var_count:   u32                   // +72  saved var_count for session_snapshot
	snap_alloc_count: u32                   // +76  saved alloc_count for session_snapshot
	snap_valid:       u32                   // +80  1 if session_snapshot active
	_pad_pool0:       u32                   // +84
	vars_ptr:         u64                   // +88  *EvalVar[var_cap] (dynamically grown mmap)
	locals_ptr:       u64                   // +96  *EvalLocal[16] (4096 B mmap)
	unit_scale:       u64                   // +104 f64 active unit scale (default 1.0 m)
	var_count:        u32                   // +112
	local_count:      u32                   // +116
	alloc_ptr:        u64                   // +120 *u64[alloc_cap] live EditMesh* table (dynamically grown)
	alloc_count:      u32                   // +128 count of tracked EditMesh*
	_pad_macro:       u32                   // +132
	macros_ptr:       u64                   // +136 *EvalMacroTable (4096 B mmap, lazily allocated on first `def`)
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

// hydro: function session_init(sess: *u8, st: *u8, root_fd: i64): i64
contract session_init
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

// hydro: function session_destroy(sess: *u8)
contract session_destroy
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

// hydro: function session_snapshot(sess: *u8): i64
contract session_snapshot
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

// hydro: function session_restore(sess: *u8): i64
contract session_restore
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

// hydro: function session_mark_committed(rev: *const u8)
contract session_mark_committed
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract session_copy_vars
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 320
	stack_net 0
end

contract _eval_grow_vars
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract collect_meshes
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract _inv_bbox_diag
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// hydro: function observe_revision(rev: *const u8, out_bb: *u8, is_lint: u64): i64
contract observe_revision
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4608
	stack_net 0
end

// hydro: function run_script(sess: *u8, tx: *u8, src_ptr: *const u8, src_len: u64, out_bb: *u8): i64
contract run_script
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8448
	stack_net 0
end

contract _eval_alloc_mesh
	inputs    abi.arg0
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract _eval_free_extra
	inputs    abi.arg0
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract _eval_reclaim_mesh
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract _eval_expr_dimless
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 1408
	stack_net 0
end

contract _eval_expr_len
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 1408
	stack_net 0
end

contract _eval_expr_deg
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 1408
	stack_net 0
end

contract _eval_binop
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

contract _eval_offs_push
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

contract _eval_csg_apply_offsets
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 5120
	stack_net 0
end

contract _eval_csg_op
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 7168
	stack_net 0
end

contract _eval_parse_def
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 896
	stack_net 0
end

contract _eval_set_var
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 320
	stack_net 0
end

contract _eval_macro_lookup
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract _eval_macro_define
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 384
	stack_net 0
end

contract _eval_save_bind_params
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 448
	stack_net 0
end

contract _eval_restore_params
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract _eval_parse_pts2d
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 1664
	stack_net 0
end

contract _eval_bvh_unsigned_dist
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1280
	stack_net 0
end

contract _eval_sdf_mesh_op
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2816
	stack_net 0
end

contract _eval_prim_or_ident
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 5568
	stack_net 0
end

contract _eval_pipe_op_non_csg
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 6144
	stack_net 0
end

contract _eval_pipe_op_non_csg_base
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 5632
	stack_net 0
end

contract _eval_tool_mesh
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 6464
	stack_net 0
end

contract _eval_full_pipe
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 7552
	stack_net 0
end

contract _eval_query_section
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

contract _eval_query_features
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

contract _lookup_math_fn
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract _eval_math_fn
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

contract _classify_prim
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract _resolve_prim_kwarg
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract _lookup_mat_preset
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract _eval_mat_op
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1792
	stack_net 0
end

// _eval_make_sdf_prim(arg0=*EditMesh, arg1=kind 0..9, arg2=v0_f64, arg3=v1_f64, arg4=v2_f64) -> ret0=REGI_OK|err
contract _eval_make_sdf_prim
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 5184
	stack_net 0
end

// _eval_try_m5_op(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp, arg3=kw_p, arg4=kw_l) -> ret0=0 OK | 1 unknown | err (<0)
contract _eval_try_m5_op
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 5184
	stack_net 0
end

// _eval_m6_rig_op(arg0=*EditMesh mp, arg1=kind 0=bend_ik|1=skin_twist, arg2=v0, arg3=v1, arg4=v2, arg5=*EvalSession) -> ret0=REGI_OK|err
contract _eval_m6_rig_op
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3072
	stack_net 0
end

// get_scene_meta(arg0=*EvalSession) -> ret0=*EvalSceneMeta | 0
contract get_scene_meta
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, flags
	stack_max 0
	stack_net 0
end

// _eval_ensure_scene_meta(arg0=*EvalSession) -> ret0=*EvalSceneMeta | 0
contract _eval_ensure_scene_meta
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

// _cur_consume_char(arg0=*EvalCur, arg1=ch_u8) -> ret0=1|0
contract _cur_consume_char
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

// _cur_scan_str(arg0=*EvalCur) -> (ret0=str_ptr_or_0, ret1=str_len)
contract _cur_scan_str
	inputs    abi.arg0
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

// _euler_xyz_to_quat(arg0=rx_rad, arg1=ry_rad, arg2=rz_rad, arg3=*rig.Quat out)
contract _euler_xyz_to_quat
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

// _eval_try_scene_stmt(arg0=*EvalSession, arg1=*EvalCur, arg2=lhs_p, arg3=lhs_l) -> (ret0=matched_0_1, ret1=status)
contract _eval_try_scene_stmt
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

// _eval_make_stroke_pts(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
contract _eval_make_stroke_pts
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

// _eval_make_fluid_sim(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
contract _eval_make_fluid_sim
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

// _eval_rigid_sim_op(arg0=*EditMesh mp, arg1=steps, arg2=vx, arg3=vy, arg4=vz, arg5=dt) -> ret0=REGI_OK|err
contract _eval_rigid_sim_op
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4864
	stack_net 0
end

// _eval_rig_pose_op(arg0=*EvalSession, arg1=*EditMesh mp, arg2=frame_f64) -> ret0=REGI_OK|err
contract _eval_rig_pose_op
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

// _eval_try_w9_op(arg0=*EvalSession, arg1=*StoreTx, arg2=*EvalCur, arg3=*EditMesh mp, arg4=kw_p, arg5=kw_l) -> ret0=0 OK | 1 unknown | err (<0)
contract _eval_try_w9_op
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 5184
	stack_net 0
end

// _eval_make_m7_prim(arg0=*EditMesh mp, arg1=kind 0=stroke_ribbon|1=stroke_loop|2=cloth_drape|3=stroke_fill, arg2=v0, arg3=v1, arg4=v2) -> ret0=REGI_OK|err
contract _eval_make_m7_prim
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3072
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

// CAD primitives & modifier helpers
contract _resolve_cad_kwarg
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract _cad_bevel_sel
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

// _eval_make_terrain_prim(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
contract _eval_make_terrain_prim
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// _eval_make_ico_prim(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
contract _eval_make_ico_prim
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// _eval_make_arc_tube_prim(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
contract _eval_make_arc_tube_prim
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// _eval_op_solidify(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
contract _eval_op_solidify
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// _eval_op_radial(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
contract _eval_op_radial
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 2048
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

contract match_suffix
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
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
	stack_max 1280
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

region rodata
	emit_once cpack.rodata
s_kw_units:      byte "units"
s_kw_let:        byte "let"
s_kw_def:        byte "def"
s_kw_del:        byte "del"
s_kw_at:         byte "at"
s_kw_for:        byte "for"
s_kw_range:      byte "range"
s_kw_um:         byte "um"
s_kw_mm:         byte "mm"
s_kw_cm:         byte "cm"
s_kw_m:          byte "m"
s_kw_in:         byte "in"
s_kw_ft:         byte "ft"
s_kw_deg:        byte "deg"
s_kw_rad:        byte "rad"
s_kw_pi:         byte "pi"
s_kw_sqrt:       byte "sqrt"
s_kw_sin:        byte "sin"
s_kw_cos:        byte "cos"
s_kw_tan:        byte "tan"
s_kw_atan2:      byte "atan2"
s_kw_abs:        byte "abs"
s_kw_floor:      byte "floor"
s_kw_ceil:       byte "ceil"
s_kw_round:      byte "round"
s_kw_min:        byte "min"
s_kw_max:        byte "max"
s_kw_clamp:      byte "clamp"
s_kw_pow:        byte "pow"
s_kw_lerp:       byte "lerp"
s_kw_ease:       byte "ease"
s_kw_observe:    byte "observe"
s_kw_lint:       byte "lint"
s_kw_clearance:  byte "clearance"
s_kw_section:    byte "section"
s_kw_features:   byte "features"
s_kw_box:        byte "box"
s_kw_cyl:        byte "cyl"
s_kw_cone:       byte "cone"
s_kw_sphere:     byte "sphere"
s_kw_plane:      byte "plane"
s_kw_terrain:    byte "terrain"
s_kw_icosphere:  byte "icosphere"
s_kw_arc_tube:   byte "arc_tube"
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
s_kw_sdf_box:       byte "sdf.box"
s_kw_sdf_sphere:    byte "sdf.sphere"
s_kw_sdf_cyl:       byte "sdf.cyl"
s_kw_sdf_cone:      byte "sdf.cone"
s_kw_sdf_capsule:   byte "sdf.capsule"
s_kw_sdf_union:     byte "sdf_union"
s_kw_sdf_cut:       byte "sdf_cut"
s_kw_sdf_onion:     byte "sdf_onion"
s_kw_pipe:          byte "pipe"
s_kw_gear:          byte "gear"
s_kw_loft:          byte "loft"
s_kw_revolve:       byte "revolve"
s_kw_extrude2d:     byte "extrude2d"
s_kw_r_out:         byte "r_out"
s_kw_ro:            byte "ro"
s_kw_outer:         byte "outer"
s_kw_r_in:          byte "r_in"
s_kw_ri:            byte "ri"
s_kw_inner:         byte "inner"
s_kw_r1:            byte "r1"
s_kw_teeth:         byte "teeth"
s_kw_module:        byte "module"
s_kw_height:        byte "height"
s_kw_bore:          byte "bore"
s_kw_bore_r:        byte "bore_r"
s_kw_bend:          byte "bend"
s_kw_drawing_ribbon: byte "drawing.ribbon"
s_kw_drawing_loop:  byte "drawing.loop"
s_kw_drawing_fill:  byte "drawing.fill"
s_kw_seg:           byte "seg"
s_kw_segments:      byte "segments"
s_kw_radius:        byte "radius"
s_kw_r0:            byte "r0"
s_kw_rx:            byte "rx"
s_kw_ry:            byte "ry"
s_kw_rz:            byte "rz"
s_kw_pitch:         byte "pitch"
s_kw_turns:         byte "turns"
s_kw_width:         byte "width"
s_kw_size:          byte "size"
s_kw_sph_r:         byte "sph_r"
s_kw_steps:         byte "steps"
s_kw_len:           byte "len"
s_kw_amp:           byte "amp"
s_kw_thick:         byte "thick"
s_kw_metallic:      byte "metallic"
s_kw_roughness:     byte "roughness"
s_kw_alpha:         byte "alpha"
s_kw_color:         byte "color"
s_kw_axis:          byte "axis"
s_kw_count:         byte "count"
s_kw_res:           byte "res"
s_kw_seed:          byte "seed"
s_kw_octaves:       byte "octaves"
s_kw_falloff:       byte "falloff"
s_kw_subdiv:        byte "subdiv"
s_kw_arc_seg:       byte "arc_seg"
s_kw_sx:            byte "sx"
s_kw_sy:            byte "sy"
s_kw_flat_x:        byte "flat_x"
s_kw_flat_y:        byte "flat_y"
s_kw_flat_r:        byte "flat_r"
s_kw_ridged:        byte "ridged"
s_kw_r:             byte "r"
s_kw_top:           byte "top"
s_kw_bottom:        byte "bottom"
s_kw_side:          byte "side"
s_kw_sharp:         byte "sharp"
s_kw_all:           byte "all"
s_kw_axis_x:        byte "x"
s_kw_axis_y:        byte "y"
s_kw_axis_z:        byte "z"
s_kw_load:          byte "load"
load_suffixes:
	byte 4, 1, ".obj"
	byte 4, 2, ".stl"
	byte 6, 3, ".model"
	byte 10, 3, ".model.txt"
	byte 5, 5, ".pack"
	// LEGACY_FORMAT_SHIM_START
	byte 5, 3, ".mexb"
	byte 4, 3, ".mex"
	byte 4, 5, ".spk"
	// LEGACY_FORMAT_SHIM_END
	byte 0, 0
texture_suffixes:
	byte 8, 1, ".texture"
	byte 4, 1, ".png"
	// LEGACY_FORMAT_SHIM_START
	byte 4, 1, ".tex"
	// LEGACY_FORMAT_SHIM_END
	byte 0, 0
s_kw_texture:       byte "texture"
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
s_kw_solidify:   byte "solidify"
s_kw_radial:     byte "radial"
s_kw_shell:      byte "shell"
s_kw_mat:        byte "mat"
s_kw_intent:     byte "mesh_intent"
s_kw_solid:      byte "solid"
s_kw_surface:    byte "surface"
s_kw_general:    byte "general"

// Track 9B Scene / Timeline / Rig / Domain Op Keywords
s_kw_camera:          byte "camera"
s_kw_light:           byte "light"
s_kw_comp:            byte "comp"
s_kw_world:           byte "world"
s_kw_sky:             byte "sky"
s_kw_bloom:           byte "bloom"
s_kw_lens:            byte "lens"
s_kw_firefly:         byte "firefly"
s_kw_true:            byte "true"
s_kw_false:           byte "false"
s_kw_seq_strip:       byte "seq.strip"
s_kw_rig_bone:        byte "rig.bone"
s_kw_rig_key:         byte "rig.key"
s_kw_rig_constrain:   byte "rig.constrain"
s_kw_rig_pose:        byte "rig.pose"
s_kw_exposure:        byte "exposure"
s_kw_gamma:           byte "gamma"
s_kw_saturation:      byte "saturation"
s_kw_sharpen:         byte "sharpen"
s_kw_blur:            byte "blur"
s_kw_bright_contrast: byte "bright_contrast"
s_kw_vignette:        byte "vignette"
s_kw_tone:            byte "tone"
s_kw_agx:             byte "agx"
s_kw_neutral:         byte "neutral"
s_kw_aces2:           byte "aces2"
s_kw_filmic:          byte "filmic"
s_kw_srgb:            byte "srgb"
s_kw_limit_rot:       byte "limit_rot"
s_kw_copy_loc:        byte "copy_loc"
s_kw_track_to:        byte "track_to"
s_kw_stroke_pts:      byte "stroke_pts"
s_kw_fluid_sim:       byte "fluid_sim"
s_kw_closed:          byte "closed"
s_kw_sides:           byte "sides"
s_kw_geo_field:       byte "geo_field"
s_kw_scatter:         byte "scatter"
s_kw_draw_fx:         byte "draw_fx"
s_kw_rigid_sim:       byte "rigid_sim"
s_kw_normal:          byte "normal"
s_kw_flip:            byte "flip"
s_kw_pixelate:        byte "pixelate"
s_kw_rim:             byte "rim"
s_kw_shadow:          byte "shadow"
s_kw_colorize:        byte "colorize"
s_kw_glow:            byte "glow"
s_kw_strip_def:       byte "strip"

// Named studio colors & PBR material presets
s_col_clay:       byte "clay"
s_col_terracotta: byte "terracotta"
s_col_steel:      byte "steel"
s_col_brass:      byte "brass"
s_col_copper:     byte "copper"
s_col_gold:       byte "gold"
s_col_chrome:     byte "chrome"
s_col_titanium:   byte "titanium"
s_col_slate:      byte "slate"
s_col_oak:        byte "oak"
s_col_wood:       byte "wood"
s_col_plastic:    byte "plastic"
s_col_rubber:     byte "rubber"
s_col_ceramic:    byte "ceramic"
s_col_red:        byte "red"
s_col_green:      byte "green"
s_col_blue:       byte "blue"
s_col_white:      byte "white"
s_col_black:      byte "black"
s_col_gray:       byte "gray"
s_col_aluminum:   byte "aluminum"
s_col_aluminium:  byte "aluminium"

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
s_obs_near_pre:  byte "warning: near-miss "
s_obs_near_gap:  byte ": gap="
s_obs_near_hint: byte " (join with union() or move one)\n"
s_obs_near_hint_end:
s_lint_ok:       byte "lint: OK (0 issues)\n"
s_lint_ok_end:
s_lint_bad:      byte "lint: FAIL "
s_err_parse:     byte "error: syntax error near line "
s_err_strict:    byte "error: mesh_intent strict topology check failed (non-watertight or non-manifold)\n"
s_err_strict_end:
s_err_undef:     byte "error: undefined identifier or mesh\n"
s_err_undef_end:
s_err_geom:      byte "error: invalid parameter or geometry operation\n"
s_err_geom_end:
s_eval_ok:       byte "ok\n"
// Section / Features query fragments
s_sec_pre:       byte "section("
s_sec_z:         byte ", z="
s_sec_loops:     byte "): loops="
s_sec_area:      byte " area="
s_sec_perim:     byte " perim="
s_feat_pre:      byte "features("
s_feat_size:     byte "): size=("
s_feat_sym:      byte " sym=["
s_feat_fpz:      byte "] faces(+z="
s_feat_fnz:      byte " -z="
s_feat_fpx:      byte " +x="
s_feat_fnx:      byte " -x="
s_feat_fpy:      byte " +y="
s_feat_fny:      byte " -y="
s_feat_fob:      byte " oblique="
end

region text
	emit_once cpack.decode

// ---- Small Formatting Helpers ----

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

// Match a bounded path against (length, result, lowercase suffix) records.
align 4
match_suffix:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, n @ abi.arg3, p @ abi.arg4, i @ abi.arg5
		let t0 @ abi.t0, t1 @ abi.t1, r0 @ abi.ret0
		n = mem8[a2]
		while n ~= 0 do
			if a1 >=u n then
				p = a0
				p += a1
				p -= n
				i = 0
				while i <u n do
					t0 = mem8[p + i]
					if t0 >=u 'A' then
						if t0 <=u 'Z' then
							t0 |= 0x20
						end
					end
					t1 = a2
					t1 += i
					t1 = mem8[t1 + 2]
					if t0 ~= t1 then
						break
					end
					i += 1
				end
				if i == n then
					break
				end
			end
			a2 += n
			a2 += 2
			n = mem8[a2]
		end
		r0 = mem8[a2 + 1]
		ret
	end

// ---- Session Lifecycle ----

// eval_session_init(arg0=*EvalSession, arg1=*Store, arg2=page_size) -> ret0=REGI_OK / error
align 4
session_init:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, align 16
			let sess @ abi.s0, st @ abi.s1
			sess = a0
			st = a1

			a0 = sess
			a1 = EvalSession.SIZE
			invoke mem.zero

			mem64[sess + EvalSession.store_ptr] = st
			movi @t0, UNIT_M_F64
			mem64[sess + EvalSession.unit_scale] = t0

			// 1. Dynamically growable EvalVar[var_cap] table (starts at 64 vars -> 4096 B)
			movi @a0, 4096
			invoke vm.alloc_rw
			if r0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				mem64[sess + EvalSession.vars_ptr] = r0
				movi @t0, EVAL_INIT_VARS
				mem64[sess + EvalSession.var_cap] = t0
				movi @t0, 4096
				mem64[sess + EvalSession.vars_map_sz] = t0

				// 2. Transaction-local EvalLocal[16] page (4096 B)
				movi @a0, 4096
				invoke vm.alloc_rw
				if r0 == 0 then
					a0 = mem64[sess + EvalSession.vars_ptr]
					movi @a1, 4096
					invoke vm.free
					t0 = 0
					mem64[sess + EvalSession.vars_ptr] = t0
					r0 = abi0.REGI_ERR_OOM
				else
					mem64[sess + EvalSession.locals_ptr] = r0

					// 3. Dynamically growable EditMesh* tracking array (starts at 512 entries = 4096 B)
					movi @a0, 4096
					invoke vm.alloc_rw
					if r0 == 0 then
						a0 = mem64[sess + EvalSession.locals_ptr]
						movi @a1, 4096
						invoke vm.free
						a0 = mem64[sess + EvalSession.vars_ptr]
						movi @a1, 4096
						invoke vm.free
						t0 = 0
						mem64[sess + EvalSession.vars_ptr] = t0
						mem64[sess + EvalSession.locals_ptr] = t0
						r0 = abi0.REGI_ERR_OOM
					else
						mem64[sess + EvalSession.alloc_ptr] = r0
						movi @t0, EVAL_ALLOC_INIT_CAP
						mem64[sess + EvalSession.alloc_cap] = t0
						r0 = abi0.REGI_OK
					end
				end
			end
		end
		ret
	end

// _eval_free_extra(arg0=*MeshExtra) — frees texture, anim, and skin mmaps owned by MeshExtra
align 4
_eval_free_extra:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		frame save abi.lr, abi.s0, align 16
			let ex @ abi.s0
			ex = a0
			if ex ~= 0 then
				a0 = mem64[ex + abi0.MeshExtra.tex_rgba]
				a1 = mem64[ex + abi0.MeshExtra.tex_map_size]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
				a0 = mem64[ex + abi0.MeshExtra.tex_extra]
				a1 = mem64[ex + abi0.MeshExtra.tex_extra + 16]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
				a0 = mem64[ex + abi0.MeshExtra.tex_extra + 24]
				a1 = mem64[ex + abi0.MeshExtra.tex_extra + 40]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
				a0 = mem64[ex + abi0.MeshExtra.tex_extra + 48]
				a1 = mem64[ex + abi0.MeshExtra.tex_extra + 64]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
				a0 = mem64[ex + abi0.MeshExtra.anim_buffer]
				a1 = mem64[ex + abi0.MeshExtra.anim_map_sz]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
				a0 = mem64[ex + abi0.MeshExtra.skin_map_p]
				a1 = mem64[ex + abi0.MeshExtra.skin_map_size]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
			end
		end
		ret
	end

// _eval_alloc_mesh(arg0=*EvalSession) -> (ret0=*EditMesh, ret1=REGI_OK|REGI_ERR_OOM)
// Allocates a zeroed EditMesh from the free-list or chained 4096 B MeshChunk pages (unbounded!)
// and appends it to the dynamically grown sess.alloc_ptr tracking table.
align 4
_eval_alloc_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let sess @ abi.s0, mp @ abi.s1, ok @ abi.s2
			sess = a0
			mp = 0
			ok = 1

			// 1. Grow sess.alloc_ptr if full (2x capacity via vm.alloc_rw + mem.copy + vm.free)
			t0 = mem32[sess + EvalSession.alloc_count]
			t1 = mem64[sess + EvalSession.alloc_cap]
			if t0 >=u t1 then
				a0 = t1
				a0 <<= 4                        // new_cap * 8 = old_cap * 16
				invoke vm.alloc_rw
				if r0 == 0 then
					ok = 0
				else
					mp = r0                     // temporarily hold new_ptr
					a0 := r0
					a1 = mem64[sess + EvalSession.alloc_ptr]
					a2 = mem64[sess + EvalSession.alloc_cap]
					a2 <<= 3
					invoke mem.copy
					a0 = mem64[sess + EvalSession.alloc_ptr]
					a1 = mem64[sess + EvalSession.alloc_cap]
					a1 <<= 3
					invoke vm.free
					mem64[sess + EvalSession.alloc_ptr] = mp
					t0 = mem64[sess + EvalSession.alloc_cap]
					t0 <<= 1
					mem64[sess + EvalSession.alloc_cap] = t0
					mp = 0
				end
			end

			if ok == 0 then
				r0 = 0
				r1 = abi0.REGI_ERR_OOM
			else
				// 2. Pop from free-list if available, else bump from chained 4096 B MeshChunk pages
				mp = mem64[sess + EvalSession.mesh_free_head]
				if mp ~= 0 then
					t0 = mem64[mp]
					mem64[sess + EvalSession.mesh_free_head] = t0
					t0 = 0
					mem64[mp] = t0
				else
					t0 = mem64[sess + EvalSession.mesh_head]
					t1 = 1
					if t0 ~= 0 then
						a0 = mem32[t0 + 8]
						if a0 <u MESH_CHUNK_SLOTS then
							t1 = 0
						end
					end
					if t1 ~= 0 then
						movi @a0, 4096
						invoke vm.alloc_rw
						if r0 == 0 then
							ok = 0
						else
							t0 = mem64[sess + EvalSession.mesh_head]
							mem64[r0 + 0] = t0
							t0 = 0
							mem32[r0 + 8] = t0:32
							mem64[sess + EvalSession.mesh_head] = r0
							t0 = r0
						end
					end
					if ok ~= 0 then
						t0 = mem64[sess + EvalSession.mesh_head]
						a0 = mem32[t0 + 8]
						t1 = a0
						t1 += 1
						mem32[t0 + 8] = t1:32
						// slot_off = MESH_CHUNK_HDR + idx * 96 (64 + 32)
						t1 = a0
						t1 <<= 6
						a0 <<= 5
						t1 += a0
						mp = t0
						mp += MESH_CHUNK_HDR
						mp += t1
					end
				end

				if ok == 0 then
					r0 = 0
					r1 = abi0.REGI_ERR_OOM
				else
					t0 = mem32[sess + EvalSession.alloc_count]
					a0 = t0
					a0 <<= 3
					a1 = mem64[sess + EvalSession.alloc_ptr]
					mem64[a1 + a0] = mp
					t0 += 1
					mem32[sess + EvalSession.alloc_count] = t0:32
					r0 = mp
					r1 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// _eval_reclaim_mesh(arg0=*EvalSession, arg1=*EditMesh mp)
// Safely frees an uncommitted/aborted or local _tmp EditMesh, unmaps unshared MeshExtra,
// removes it from sess.alloc_ptr, and returns the 96 B slot to sess.mesh_free_head.
align 4
_eval_reclaim_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let sess @ abi.s0, mp @ abi.s1, ex @ abi.s2
			sess = a0
			mp = a1
			if mp ~= 0 then
				// Remove mp from sess.alloc_ptr (scan backwards, swap-with-last)
				a0 = mem64[sess + EvalSession.alloc_ptr]
				t0 = mem32[sess + EvalSession.alloc_count]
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

				// Free MeshExtra ONLY if owned (not borrowed, not committed) and not shared with any remaining live EditMesh
				ex = 0
				t0 = mem32[mp + abi0.EditMesh.flags]
				t1 = t0
				t1 &= abi0.MESH_FLAG_HAS_EXTRA
				if t1 ~= 0 then
					t1 = t0
					t1 &= (abi0.MESH_FLAG_BORROWED_EXTRA | abi0.MESH_FLAG_COMMITTED)
					if t1 == 0 then
						ex = mem64[mp + abi0.EditMesh.name_off]
					end
				end
				if ex ~= 0 then
					a0 = mem64[sess + EvalSession.alloc_ptr]
					t1 = mem32[sess + EvalSession.alloc_count]
					t0 = 0
					while t0 <u t1 do
						a1 = t0
						a1 <<= 3
						a1 = mem64[a0 + a1]
						if a1 ~= 0 then
							a1 = mem64[a1 + abi0.EditMesh.name_off]
							if a1 == ex then
								ex = 0
								break
							end
						end
						t0 += 1
					end
					if ex ~= 0 then
						a0 = ex
						invoke _eval_free_extra
					end
				end

				a0 = mp
				invoke em.free

				// Push zeroed slot onto intrusive free-list
				t0 = mem64[sess + EvalSession.mesh_free_head]
				mem64[mp] = t0
				mem64[sess + EvalSession.mesh_free_head] = mp
			end
		end
		ret
	end

// get_scene_meta(arg0=*EvalSession) -> ret0=*EvalSceneMeta | 0
align 4
get_scene_meta:
	do
		let sess @ abi.arg0, r0 @ abi.ret0, t0 @ abi.t0
		t0 = sess
		r0 = 0
		if t0 ~= 0 then
			t0 = mem64[t0 + EvalSession.macros_ptr]
			if t0 ~= 0 then
				r0 = mem64[t0 + MACRO_SCENE_META_OFF]
			end
		end
		ret
	end

// _eval_ensure_scene_meta(arg0=*EvalSession) -> ret0=*EvalSceneMeta | 0
align 4
_eval_ensure_scene_meta:
	do
		let a0 @ abi.arg0, r0 @ abi.ret0, t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, align 16
			let sess @ abi.s0, mt @ abi.s1
			sess = a0
			r0 = 0
			if sess ~= 0 then
				mt = mem64[sess + EvalSession.macros_ptr]
				if mt == 0 then
					movi @a0, 4096
					invoke vm.alloc_rw
					mt = r0
					if mt ~= 0 then
						mem64[sess + EvalSession.macros_ptr] = mt
					end
				end
				if mt ~= 0 then
					r0 = mem64[mt + MACRO_SCENE_META_OFF]
					if r0 == 0 then
						movi @a0, EVAL_SCENE_META_SZ
						invoke vm.alloc_rw
						if r0 ~= 0 then
							mem64[mt + MACRO_SCENE_META_OFF] = r0
							t0 = 24
							mem32[r0 + EvalSceneMeta.seq_fps] = t0:32
						end
					end
				else
					r0 = 0
				end
			end
		end
		ret
	end

// eval_session_destroy(arg0=*EvalSession)
align 4
session_destroy:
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
								a0 = ex
								invoke _eval_free_extra
							end
						end
						a0 = mp
						invoke em.free
					end
					i0 += 1
					t1 = mem32[sess + EvalSession.alloc_count]
				end
				a0 = mem64[sess + EvalSession.alloc_ptr]
				a1 = mem64[sess + EvalSession.alloc_cap]
				a1 <<= 3
				if a1 ~= 0 then
					invoke vm.free
				end
			end

			// Free all chained 4096 B MeshChunk pages
			mp = mem64[sess + EvalSession.mesh_head]
			while mp ~= 0 do
				ex = mem64[mp + 0]
				a0 = mp
				movi @a1, 4096
				invoke vm.free
				mp = ex
			end

			a0 = mem64[sess + EvalSession.vars_ptr]
			if a0 ~= 0 then
				a1 = mem64[sess + EvalSession.vars_map_sz]
				if a1 ~= 0 then
					invoke vm.free
				end
			end
			a0 = mem64[sess + EvalSession.locals_ptr]
			if a0 ~= 0 then
				movi @a1, 4096
				invoke vm.free
			end
			a0 = mem64[sess + EvalSession.snap_ptr]
			if a0 ~= 0 then
				a1 = mem64[sess + EvalSession.snap_map_sz]
				if a1 ~= 0 then
					invoke vm.free
				end
			end
			mp = mem64[sess + EvalSession.macros_ptr]
			if mp ~= 0 then
				a0 = mem64[mp + EvalMacroTable.entries_ptr]
				a1 = mem64[mp + EvalMacroTable.entries_msz]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
				a0 = mem64[mp + EvalMacroTable.arena_ptr]
				a1 = mem64[mp + EvalMacroTable.arena_cap]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
				a0 = mem64[mp + MACRO_SNAP_PTR_OFF]
				a1 = mem64[mp + MACRO_SNAP_SZ_OFF]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
				a0 = mem64[mp + MACRO_SCENE_META_OFF]
				if a0 ~= 0 then
					movi @a1, EVAL_SCENE_META_SZ
					invoke vm.free
				end
				a0 = mem64[mp + MACRO_SCENE_SNAP_OFF]
				if a0 ~= 0 then
					movi @a1, EVAL_SCENE_META_SZ
					invoke vm.free
				end
				a0 = mp
				movi @a1, 4096
				invoke vm.free
			end
		end
		ret
	end

// _eval_grow_vars(arg0=*EvalSession) -> ret0=REGI_OK | REGI_ERR_OOM
// Doubles EvalSession.var_cap via vm.alloc_rw + mem.copy + vm.free (unbounded let variables!).
align 4
_eval_grow_vars:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let sess @ abi.s0, new_cap @ abi.s1, new_sz @ abi.s2, new_p @ abi.s3
			sess = a0
			new_cap = mem64[sess + EvalSession.var_cap]
			if new_cap == 0 then
				new_cap = EVAL_INIT_VARS
			else
				new_cap <<= 1
			end
			// new_sz = align4096(new_cap * 48)
			t0 = new_cap
			t0 <<= 5
			t1 = new_cap
			t1 <<= 4
			t0 += t1
			t0 += 4095
			movi @t1, 0xFFFFFFFFFFFFF000
			t0 &= t1
			new_sz = t0

			a0 = new_sz
			invoke vm.alloc_rw
			if r0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				new_p = r0
				t0 = mem32[sess + EvalSession.var_count]
				if t0 >u 0 then
					a2 = t0
					a2 <<= 5
					t1 = t0
					t1 <<= 4
					a2 += t1
					a0 = new_p
					a1 = mem64[sess + EvalSession.vars_ptr]
					invoke mem.copy
				end
				a0 = mem64[sess + EvalSession.vars_ptr]
				a1 = mem64[sess + EvalSession.vars_map_sz]
				if a0 ~= 0 then
					if a1 ~= 0 then
						invoke vm.free
					end
				end
				mem64[sess + EvalSession.vars_ptr] = new_p
				mem64[sess + EvalSession.var_cap] = new_cap
				mem64[sess + EvalSession.vars_map_sz] = new_sz
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

// _eval_set_var(arg0=*EvalSession, arg1=name_p, arg2=name_l, arg3=val_f64, arg4=unit_kind) -> ret0=REGI_OK|err
// Inserts or overwrites a scalar variable in sess.vars_ptr (grows dynamically if needed).
align 4
_eval_set_var:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(uk: u64, found: u64, idx: u64), align 16
			let sess @ abi.s0, np @ abi.s1, nl @ abi.s2, val @ abi.s3, vp @ abi.s4
			sess = a0
			np = a1
			nl = a2
			val = a3
			mem64[stack + frame.uk] = a4
			t0 = 0
			mem64[stack + frame.found] = t0
			mem64[stack + frame.idx] = t0

			if nl == 0 then
				r0 = abi0.REGI_ERR_PARSE
			elseif nl >u 31 then
				r0 = abi0.REGI_ERR_PARSE
			else
				t1 = mem32[sess + EvalSession.var_count]
				while t0 <u t1 do
					vp = t0
					vp <<= 5
					a1 = t0
					a1 <<= 4
					vp += a1
					a1 = mem64[sess + EvalSession.vars_ptr]
					vp += a1
					a1 = mem32[vp + EvalVar.name_len]
					if a1 == nl then
						a0 = vp
						a1 = np
						a2 = nl
						invoke mem.eq
						if r0 ~= 0 then
							mem64[stack + frame.found] = vp
							break
						end
					end
					t0 = mem64[stack + frame.idx]
					t0 += 1
					mem64[stack + frame.idx] = t0
					t1 = mem32[sess + EvalSession.var_count]
				end

				vp = mem64[stack + frame.found]
				if vp ~= 0 then
					mem64[vp + EvalVar.val_f64] = val
					t0 = mem64[stack + frame.uk]
					mem8[vp + EvalVar.unit_kind] = t0
					r0 = abi0.REGI_OK
				else
					t0 = mem32[sess + EvalSession.var_count]
					t1 = mem64[sess + EvalSession.var_cap]
					r0 = abi0.REGI_OK
					if t0 >=u t1 then
						a0 = sess
						invoke _eval_grow_vars
					end
					if r0 == abi0.REGI_OK then
						t0 = mem32[sess + EvalSession.var_count]
						vp = t0
						vp <<= 5
						a1 = t0
						a1 <<= 4
						vp += a1
						a1 = mem64[sess + EvalSession.vars_ptr]
						vp += a1
						a0 = vp
						a1 = np
						a2 = nl
						mem32[vp + EvalVar.name_len] = nl:32
						invoke mem.copy
						mem64[vp + EvalVar.val_f64] = val
						t0 = mem64[stack + frame.uk]
						mem8[vp + EvalVar.unit_kind] = t0
						t0 = mem32[sess + EvalSession.var_count]
						t0 += 1
						mem32[sess + EvalSession.var_count] = t0:32
						r0 = abi0.REGI_OK
					end
				end
			end
		end
		ret
	end

// _eval_macro_lookup(arg0=*EvalSession, arg1=name_p, arg2=name_l) -> ret0=*EvalMacro or 0
align 4
_eval_macro_lookup:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let mt @ abi.s0, np @ abi.s1, nl @ abi.s2, i @ abi.s3, ent @ abi.s4
			mt = mem64[a0 + EvalSession.macros_ptr]
			np = a1
			nl = a2
			r0 = 0
			if mt ~= 0 then
				if nl >u 0 then
					if nl <=u 31 then
						i = 0
						t1 = mem64[mt + EvalMacroTable.count]
						while i <u t1 do
							a0 = i
							a1 = EvalMacro.SIZE
							a0 *= a1
							ent = mem64[mt + EvalMacroTable.entries_ptr]
							ent += a0
							t0 = mem32[ent + EvalMacro.name_len]
							if t0 == nl then
								a0 = ent
								a1 = np
								a2 = nl
								invoke mem.eq
								if r0 ~= 0 then
									r0 = ent
									break
								end
							end
							i += 1
							t1 = mem64[mt + EvalMacroTable.count]
							r0 = 0
						end
					end
				end
			end
		end
		ret
	end

// _eval_macro_define(arg0=*EvalSession, arg1=*EvalMacro spec, arg2=body_p, arg3=body_l) -> ret0=REGI_OK|err
align 4
_eval_macro_define:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(mt: u64, boff: u64, new_p: u64, new_sz: u64, rc: i64), align 16
			let sess @ abi.s0, spec @ abi.s1, bodyp @ abi.s2, bodyl @ abi.s3, dst @ abi.s4
			sess = a0
			spec = a1
			bodyp = a2
			bodyl = a3
			t0 = abi0.REGI_OK
			mem64[stack + frame.rc] = t0

			// 1. Lazily allocate EvalMacroTable (4096 B) + initial entries & arena
			t0 = mem64[sess + EvalSession.macros_ptr]
			if t0 == 0 then
				movi @a0, 4096
				invoke vm.alloc_rw
				if r0 == 0 then
					t0 = abi0.REGI_ERR_OOM
					mem64[stack + frame.rc] = t0
				else
					mem64[sess + EvalSession.macros_ptr] = r0
					mem64[stack + frame.mt] = r0
					// Initial entries: 16 * 352 = 5632 -> 8192 B
					movi @a0, 8192
					invoke vm.alloc_rw
					if r0 == 0 then
						t0 = abi0.REGI_ERR_OOM
						mem64[stack + frame.rc] = t0
					else
						dst = mem64[stack + frame.mt]
						mem64[dst + EvalMacroTable.entries_ptr] = r0
						t0 = EVAL_INIT_MACROS
						mem64[dst + EvalMacroTable.entries_cap] = t0
						movi @t0, 8192
						mem64[dst + EvalMacroTable.entries_msz] = t0
						movi @a0, 4096
						invoke vm.alloc_rw
						if r0 == 0 then
							t0 = abi0.REGI_ERR_OOM
							mem64[stack + frame.rc] = t0
						else
							dst = mem64[stack + frame.mt]
							mem64[dst + EvalMacroTable.arena_ptr] = r0
							movi @t0, 4096
							mem64[dst + EvalMacroTable.arena_cap] = t0
						end
					end
				end
			else
				mem64[stack + frame.mt] = t0
			end

			// 2. Append body bytes into arena (grow 2x while needed)
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				dst = mem64[stack + frame.mt]
				t0 = mem64[dst + EvalMacroTable.arena_used]
				mem64[stack + frame.boff] = t0
				t1 = t0
				t1 += bodyl
				t1 += 1
				a0 = mem64[dst + EvalMacroTable.arena_cap]
				if t1 >u a0 then
					while a0 <u t1 do
						a0 <<= 1
					end
					mem64[stack + frame.new_sz] = a0
					invoke vm.alloc_rw
					if r0 == 0 then
						t0 = abi0.REGI_ERR_OOM
						mem64[stack + frame.rc] = t0
					else
						mem64[stack + frame.new_p] = r0
						a0 := r0
						a1 = mem64[dst + EvalMacroTable.arena_ptr]
						a2 = mem64[dst + EvalMacroTable.arena_used]
						if a2 >u 0 then
							invoke mem.copy
						end
						a0 = mem64[dst + EvalMacroTable.arena_ptr]
						a1 = mem64[dst + EvalMacroTable.arena_cap]
						invoke vm.free
						a0 = mem64[stack + frame.new_p]
						mem64[dst + EvalMacroTable.arena_ptr] = a0
						a0 = mem64[stack + frame.new_sz]
						mem64[dst + EvalMacroTable.arena_cap] = a0
					end
				end
			end

			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				dst = mem64[stack + frame.mt]
				a0 = mem64[dst + EvalMacroTable.arena_ptr]
				t0 = mem64[stack + frame.boff]
				a0 += t0
				a1 = bodyp
				a2 = bodyl
				if a2 >u 0 then
					invoke mem.copy
				end
				t0 = mem64[stack + frame.boff]
				t0 += bodyl
				mem64[dst + EvalMacroTable.arena_used] = t0
				t0 = mem64[stack + frame.boff]
				mem64[spec + EvalMacro.body_off] = t0
				mem64[spec + EvalMacro.body_len] = bodyl

				// 3. Overwrite existing macro with same name or append
				a0 = sess
				a1 = spec
				a2 = mem32[spec + EvalMacro.name_len]
				invoke _eval_macro_lookup
				if r0 ~= 0 then
					a0 := r0
					a1 = spec
					a2 = EvalMacro.SIZE
					invoke mem.copy
				else
					dst = mem64[stack + frame.mt]
					t0 = mem64[dst + EvalMacroTable.count]
					t1 = mem64[dst + EvalMacroTable.entries_cap]
					if t0 >=u t1 then
						t1 <<= 1
						mem64[stack + frame.boff] = t1          // reuse for new_cap
						a0 = t1
						a1 = EvalMacro.SIZE
						a0 *= a1
						a0 += 4095
						movi @a1, 0xFFFFFFFFFFFFF000
						a0 &= a1
						mem64[stack + frame.new_sz] = a0
						invoke vm.alloc_rw
						if r0 == 0 then
							t0 = abi0.REGI_ERR_OOM
							mem64[stack + frame.rc] = t0
						else
							mem64[stack + frame.new_p] = r0
							a0 := r0
							a1 = mem64[dst + EvalMacroTable.entries_ptr]
							a2 = mem64[dst + EvalMacroTable.count]
							a3 = EvalMacro.SIZE
							a2 *= a3
							invoke mem.copy
							a0 = mem64[dst + EvalMacroTable.entries_ptr]
							a1 = mem64[dst + EvalMacroTable.entries_msz]
							invoke vm.free
							a0 = mem64[stack + frame.new_p]
							mem64[dst + EvalMacroTable.entries_ptr] = a0
							a0 = mem64[stack + frame.boff]
							mem64[dst + EvalMacroTable.entries_cap] = a0
							a0 = mem64[stack + frame.new_sz]
							mem64[dst + EvalMacroTable.entries_msz] = a0
						end
					end

					t0 = mem64[stack + frame.rc]
					if t0 == 0 then
						dst = mem64[stack + frame.mt]
						t0 = mem64[dst + EvalMacroTable.count]
						a0 = t0
						a1 = EvalMacro.SIZE
						a0 *= a1
						a1 = mem64[dst + EvalMacroTable.entries_ptr]
						a0 += a1
						a1 = spec
						a2 = EvalMacro.SIZE
						invoke mem.copy
						t0 = mem64[dst + EvalMacroTable.count]
						t0 += 1
						mem64[dst + EvalMacroTable.count] = t0
					end
				end
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// _eval_save_bind_params(arg0=*EvalSession, arg1=*EvalMacro mac, arg2=*u64 vals, arg3=*u8 uks, arg4=*u8 save_buf_272B) -> ret0=REGI_OK|err
// Saves any shadowed variables and binds mac.params[0..pcnt-1] = (vals[k], uks[k]).
align 4
_eval_save_bind_params:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(uks: u64, sbuf: u64, k: u64, vi: u64, pcnt: u64, rc: i64), align 16
			let sess @ abi.s0, mac @ abi.s1, vals @ abi.s2, pnp @ abi.s3, pnl @ abi.s4
			sess = a0
			mac = a1
			vals = a2
			mem64[stack + frame.uks] = a3
			mem64[stack + frame.sbuf] = a4
			t0 = abi0.REGI_OK
			mem64[stack + frame.rc] = t0

			// Save original var_count at save_buf + 0
			t0 = mem32[sess + EvalSession.var_count]
			mem64[a4 + 0] = t0
			t0 = mem32[mac + EvalMacro.param_count]
			mem64[stack + frame.pcnt] = t0

			t0 = 0
			mem64[stack + frame.k] = t0
			t1 = mem64[stack + frame.pcnt]
			while t0 <u t1 do
				// pnp = &mac.params[k * 32], pnl = mac.param_lens[k]
				pnp = t0
				pnp <<= 5
				pnp += mac
				pnp += EvalMacro.params
				a0 = t0
				a0 <<= 2
				a0 += mac
				pnl = mem32[a0 + EvalMacro.param_lens]

				// Slot in save_buf: sbuf + 8 + k * 32 -> {existed(0), var_idx(8), old_val(16), old_uk(24)}
				a1 = t0
				a1 <<= 5
				t0 = mem64[stack + frame.sbuf]
				a1 += t0
				a1 += 8
				t0 = 0
				mem64[a1 + 0] = t0
				mem64[a1 + 8] = t0
				mem64[a1 + 16] = t0
				mem64[a1 + 24] = t0

				// Check if param already exists in sess.vars[0..var_count-1]
				t0 = 0
				mem64[stack + frame.vi] = t0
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
					if a1 == pnl then
						a1 = pnp
						a2 = pnl
						invoke mem.eq
						if r0 ~= 0 then
							t0 = mem64[stack + frame.vi]
							a0 = t0
							a0 <<= 5
							a1 = t0
							a1 <<= 4
							a0 += a1
							a1 = mem64[sess + EvalSession.vars_ptr]
							a0 += a1
							a2 = mem64[stack + frame.k]
							a2 <<= 5
							a3 = mem64[stack + frame.sbuf]
							a2 += a3
							a2 += 8
							a3 = 1
							mem64[a2 + 0] = a3
							mem64[a2 + 8] = t0
							a3 = mem64[a0 + EvalVar.val_f64]
							mem64[a2 + 16] = a3
							a3 = mem8[a0 + EvalVar.unit_kind]
							mem64[a2 + 24] = a3
							break
						end
					end
					t0 = mem64[stack + frame.vi]
					t0 += 1
					mem64[stack + frame.vi] = t0
					t1 = mem32[sess + EvalSession.var_count]
				end

				// Bind param k
				t0 = mem64[stack + frame.k]
				a3 = t0
				a3 <<= 3
				a3 = mem64[vals + a3]
				a4 = mem64[stack + frame.uks]
				a4 = mem8[a4 + t0]
				a0 = sess
				a1 = pnp
				a2 = pnl
				invoke _eval_set_var
				if r0 ~= abi0.REGI_OK then
					mem64[stack + frame.rc] = r0
					break
				end

				t0 = mem64[stack + frame.k]
				t0 += 1
				mem64[stack + frame.k] = t0
				t1 = mem64[stack + frame.pcnt]
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// _eval_restore_params(arg0=*EvalSession, arg1=*EvalMacro mac, arg2=*u8 save_buf_272B)
align 4
_eval_restore_params:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let sess @ abi.s0, sbuf @ abi.s1, k @ abi.s2
			sess = a0
			sbuf = a2
			k = mem32[a1 + EvalMacro.param_count]

			// Restore shadowed vars in reverse order
			while k >u 0 do
				k -= 1
				t0 = k
				t0 <<= 5
				t0 += sbuf
				t0 += 8
				t1 = mem64[t0 + 0]
				if t1 ~= 0 then
					a0 = mem64[t0 + 8]          // var_idx
					a1 = a0
					a1 <<= 5
					a0 <<= 4
					a1 += a0
					a0 = mem64[sess + EvalSession.vars_ptr]
					a0 += a1
					a1 = mem64[t0 + 16]
					mem64[a0 + EvalVar.val_f64] = a1
					a1 = mem64[t0 + 24]
					mem8[a0 + EvalVar.unit_kind] = a1
				end
			end

			t0 = mem64[sbuf + 0]
			mem32[sess + EvalSession.var_count] = t0:32
		end
		ret
	end

// session_snapshot(arg0=*EvalSession) -> ret0=REGI_OK | REGI_ERR_OOM
// Saves unit_scale, var_count, vars[0..var_count], and alloc_count for tx(action:"begin").
align 4
session_snapshot:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(mc: u64, ok: u64), align 16
			let sess @ abi.s0, vc @ abi.s1, need_sz @ abi.s2, mt @ abi.s3
			sess = a0
			t0 = 1
			mem64[stack + frame.ok] = t0
			t0 = mem64[sess + EvalSession.unit_scale]
			mem64[sess + EvalSession.snap_unit_scale] = t0
			vc = mem32[sess + EvalSession.var_count]
			mem32[sess + EvalSession.snap_var_count] = vc:32
			t0 = mem32[sess + EvalSession.alloc_count]
			mem32[sess + EvalSession.snap_alloc_count] = t0:32

			// Snapshot macro count AND entries[0..count] so redefined macros roll back cleanly!
			mt = mem64[sess + EvalSession.macros_ptr]
			if mt ~= 0 then
				t1 = mem64[mt + EvalMacroTable.count]
				mem64[mt + EvalMacroTable.snap_count] = t1
				mem64[stack + frame.mc] = t1
				if t1 >u 0 then
					a2 = t1
					a1 = EvalMacro.SIZE
					a2 *= a1
					t0 = a2
					t0 += 4095
					movi @t1, 0xFFFFFFFFFFFFF000
					t0 &= t1
					need_sz = t0

					t1 = mem64[mt + MACRO_SNAP_SZ_OFF]
					if t1 <u need_sz then
						a0 = mem64[mt + MACRO_SNAP_PTR_OFF]
						if a0 ~= 0 then
							a1 = t1
							if a1 ~= 0 then
								invoke vm.free
							end
							t0 = 0
							mem64[mt + MACRO_SNAP_PTR_OFF] = t0
							mem64[mt + MACRO_SNAP_SZ_OFF] = t0
						end
						a0 = need_sz
						invoke vm.alloc_rw
						if r0 == 0 then
							t0 = 0
							mem64[stack + frame.ok] = t0
							mem32[sess + EvalSession.snap_valid] = t0:32
						else
							mem64[mt + MACRO_SNAP_PTR_OFF] = r0
							mem64[mt + MACRO_SNAP_SZ_OFF] = need_sz
						end
					end

					t0 = mem64[stack + frame.ok]
					if t0 ~= 0 then
						a0 = mem64[mt + MACRO_SNAP_PTR_OFF]
						a1 = mem64[mt + EvalMacroTable.entries_ptr]
						a2 = mem64[stack + frame.mc]
						t1 = EvalMacro.SIZE
						a2 *= t1
						invoke mem.copy
					end
				end

				// Snapshot EvalSceneMeta (8192 B) if active!
				t0 = mem64[stack + frame.ok]
				if t0 ~= 0 then
					t1 = mem64[mt + MACRO_SCENE_META_OFF]
					if t1 == 0 then
						t0 = 0
						mem64[mt + MACRO_SCENE_SNAP_HAS_OFF] = t0
					else
						a0 = mem64[mt + MACRO_SCENE_SNAP_OFF]
						if a0 == 0 then
							movi @a0, EVAL_SCENE_META_SZ
							invoke vm.alloc_rw
							if r0 == 0 then
								t0 = 0
								mem64[stack + frame.ok] = t0
								mem32[sess + EvalSession.snap_valid] = t0:32
							else
								mem64[mt + MACRO_SCENE_SNAP_OFF] = r0
								a0 := r0
							end
						end
						t0 = mem64[stack + frame.ok]
						if t0 ~= 0 then
							a0 = mem64[mt + MACRO_SCENE_SNAP_OFF]
							a1 = mem64[mt + MACRO_SCENE_META_OFF]
							movi @a2, EvalSceneMeta.SIZE
							invoke mem.copy
							t0 = 1
							mem64[mt + MACRO_SCENE_SNAP_HAS_OFF] = t0
						end
					end
				end
			end

			t0 = mem64[stack + frame.ok]
			if t0 == 0 then
				r0 = abi0.REGI_ERR_OOM
			elseif vc == 0 then
				t0 = 1
				mem32[sess + EvalSession.snap_valid] = t0:32
				r0 = abi0.REGI_OK
			else
				// need_sz = align4096(vc * 48)
				t0 = vc
				t0 <<= 5
				t1 = vc
				t1 <<= 4
				t0 += t1
				t0 += 4095
				movi @t1, 0xFFFFFFFFFFFFF000
				t0 &= t1
				need_sz = t0

				t1 = mem64[sess + EvalSession.snap_map_sz]
				if t1 <u need_sz then
					a0 = mem64[sess + EvalSession.snap_ptr]
					if a0 ~= 0 then
						a1 = t1
						if a1 ~= 0 then
							invoke vm.free
						end
						t0 = 0
						mem64[sess + EvalSession.snap_ptr] = t0
						mem64[sess + EvalSession.snap_map_sz] = t0
					end
					a0 = need_sz
					invoke vm.alloc_rw
					if r0 == 0 then
						t0 = 0
						mem32[sess + EvalSession.snap_valid] = t0:32
						r0 = abi0.REGI_ERR_OOM
					else
						mem64[sess + EvalSession.snap_ptr] = r0
						mem64[sess + EvalSession.snap_map_sz] = need_sz
					end
				end

				a0 = mem64[sess + EvalSession.snap_ptr]
				if a0 == 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					a1 = mem64[sess + EvalSession.vars_ptr]
					a2 = vc
					a2 <<= 5
					t0 = vc
					t0 <<= 4
					a2 += t0
					invoke mem.copy
					t0 = 1
					mem32[sess + EvalSession.snap_valid] = t0:32
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// session_restore(arg0=*EvalSession) -> ret0=REGI_OK
// Restores snapshotted unit_scale, var_count, vars[0..var_count], and reclaims uncommitted meshes.
// Committed meshes (MESH_FLAG_COMMITTED) are NEVER reclaimed and are compacted cleanly in alloc_ptr.
align 4
session_restore:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let sess @ abi.s0, idx @ abi.s1, snap_ac @ abi.s2
			sess = a0
			t0 = mem32[sess + EvalSession.snap_valid]
			if t0 ~= 0 then
				// Reclaim uncommitted meshes allocated since session_snapshot; keep committed meshes intact!
				idx = mem32[sess + EvalSession.alloc_count]
				snap_ac = mem32[sess + EvalSession.snap_alloc_count]
				while idx >u snap_ac do
					idx -= 1
					a0 = mem64[sess + EvalSession.alloc_ptr]
					a1 = idx
					a1 <<= 3
					a1 = mem64[a0 + a1]
					if a1 ~= 0 then
						t0 = mem32[a1 + abi0.EditMesh.flags]
						t0 &= abi0.MESH_FLAG_COMMITTED
						if t0 == 0 then
							a0 = sess
							invoke _eval_reclaim_mesh
						end
					end
				end

				t0 = 0
				mem32[sess + EvalSession.local_count] = t0:32
				t0 = mem64[sess + EvalSession.macros_ptr]
				if t0 ~= 0 then
					t1 = mem64[t0 + EvalMacroTable.snap_count]
					mem64[t0 + EvalMacroTable.count] = t1
					if t1 >u 0 then
						a1 = mem64[t0 + MACRO_SNAP_PTR_OFF]
						if a1 ~= 0 then
							a0 = mem64[t0 + EvalMacroTable.entries_ptr]
							a2 = t1
							t1 = EvalMacro.SIZE
							a2 *= t1
							invoke mem.copy
						end
					end

					// Restore or clear EvalSceneMeta atomically!
					t0 = mem64[sess + EvalSession.macros_ptr]
					t1 = mem64[t0 + MACRO_SCENE_SNAP_HAS_OFF]
					if t1 ~= 0 then
						a1 = mem64[t0 + MACRO_SCENE_SNAP_OFF]
						if a1 ~= 0 then
							a0 = mem64[t0 + MACRO_SCENE_META_OFF]
							if a0 == 0 then
								movi @a0, EVAL_SCENE_META_SZ
								invoke vm.alloc_rw
								t0 = mem64[sess + EvalSession.macros_ptr]
								mem64[t0 + MACRO_SCENE_META_OFF] = r0
								a0 := r0
								a1 = mem64[t0 + MACRO_SCENE_SNAP_OFF]
							end
							if a0 ~= 0 then
								movi @a2, EvalSceneMeta.SIZE
								invoke mem.copy
							end
						end
					else
						a0 = mem64[t0 + MACRO_SCENE_META_OFF]
						if a0 ~= 0 then
							movi @a1, EVAL_SCENE_META_SZ
							invoke vm.free
							t0 = mem64[sess + EvalSession.macros_ptr]
							t1 = 0
							mem64[t0 + MACRO_SCENE_META_OFF] = t1
						end
					end
				end
				t0 = mem64[sess + EvalSession.snap_unit_scale]
				mem64[sess + EvalSession.unit_scale] = t0
				t0 = mem32[sess + EvalSession.snap_var_count]
				mem32[sess + EvalSession.var_count] = t0:32
				if t0 >u 0 then
					a2 = t0
					a2 <<= 5
					t1 = t0
					t1 <<= 4
					a2 += t1
					a0 = mem64[sess + EvalSession.vars_ptr]
					a1 = mem64[sess + EvalSession.snap_ptr]
					if a1 ~= 0 then
						invoke mem.copy
					end
				end
				t0 = 0
				mem32[sess + EvalSession.snap_valid] = t0:32
			end
			r0 = abi0.REGI_OK
		end
		ret
	end

// session_mark_committed(arg0=*Revision)
// Walks all records in rev's 2-level radix trie and sets EditMesh.flags |= MESH_FLAG_COMMITTED
// on every mesh payload so session_restore will never reclaim committed revision meshes.
align 4
session_mark_committed:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, align 16
			let root @ abi.s0, i0 @ abi.s1
			if a0 ~= 0 then
				root = mem64[a0 + abi0.Revision.root_trie_ptr]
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
									t1 = mem64[t0 + store.RecordChunk.rec + abi0.Record.handle]
									t1 >>= 24
									t1 &= 0xFF
									if t1 == abi0.Kind.MESH then
										t0 = mem64[t0 + store.RecordChunk.rec + abi0.Record.payload_ptr]
										if t0 ~= 0 then
											t1 = mem32[t0 + abi0.EditMesh.flags]
											t1 |= abi0.MESH_FLAG_COMMITTED
											mem32[t0 + abi0.EditMesh.flags] = t1:32
										end
									end
								end
								a2 += 1
							end
						end
						i0 += 1
					end
				end
			end
		end
		ret
	end

// session_copy_vars(arg0=*EvalSession dst, arg1=*EvalSession src) -> ret0=REGI_OK | REGI_ERR_OOM
// Copies unit_scale, scalar vars, and macro definitions from src to dst so callers (e.g. mcp.asm)
// can run staged transactions in an isolated EvalSession cleanly.
align 4
session_copy_vars:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(ncap: u64, nsz: u64, np: u64, rc: i64), align 16
			let dst @ abi.s0, src @ abi.s1, smt @ abi.s2, dmt @ abi.s3, scnt @ abi.s4
			dst = a0
			src = a1
			t0 = abi0.REGI_OK
			mem64[stack + frame.rc] = t0

			if dst ~= src then
				// 1. Copy active unit scale
				t0 = mem64[src + EvalSession.unit_scale]
				mem64[dst + EvalSession.unit_scale] = t0

				// 2. Copy scalar variables (grow dst.vars_ptr if needed)
				scnt = mem32[src + EvalSession.var_count]
				t0 = mem64[dst + EvalSession.var_cap]
				while t0 <u scnt do
					a0 = dst
					invoke _eval_grow_vars
					if r0 ~= abi0.REGI_OK then
						mem64[stack + frame.rc] = r0
						break
					end
					t0 = mem64[dst + EvalSession.var_cap]
				end

				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					mem32[dst + EvalSession.var_count] = scnt:32
					if scnt >u 0 then
						a2 = scnt
						a2 <<= 5
						t1 = scnt
						t1 <<= 4
						a2 += t1
						a0 = mem64[dst + EvalSession.vars_ptr]
						a1 = mem64[src + EvalSession.vars_ptr]
						invoke mem.copy
					end

					// 3. Copy macros (lazy EvalMacroTable + entries + body arena)
					smt = mem64[src + EvalSession.macros_ptr]
					if smt == 0 then
						dmt = mem64[dst + EvalSession.macros_ptr]
						if dmt ~= 0 then
							t0 = 0
							mem64[dmt + EvalMacroTable.count] = t0
							mem64[dmt + EvalMacroTable.arena_used] = t0
						end
					else
						scnt = mem64[smt + EvalMacroTable.count]
						if scnt == 0 then
							dmt = mem64[dst + EvalSession.macros_ptr]
							if dmt ~= 0 then
								t0 = 0
								mem64[dmt + EvalMacroTable.count] = t0
								mem64[dmt + EvalMacroTable.arena_used] = t0
							end
						else
							dmt = mem64[dst + EvalSession.macros_ptr]
							if dmt == 0 then
								movi @a0, 4096
								invoke vm.alloc_rw
								if r0 == 0 then
									t0 = abi0.REGI_ERR_OOM
									mem64[stack + frame.rc] = t0
								else
									dmt = r0
									mem64[dst + EvalSession.macros_ptr] = dmt
								end
							end

							t0 = mem64[stack + frame.rc]
							if t0 == 0 then
								// Ensure dst entries capacity >= scnt
								t1 = mem64[dmt + EvalMacroTable.entries_cap]
								if t1 <u scnt then
									t0 = scnt
									if t0 <u EVAL_INIT_MACROS then
										t0 = EVAL_INIT_MACROS
									end
									mem64[stack + frame.ncap] = t0
									a0 = t0
									a1 = EvalMacro.SIZE
									a0 *= a1
									a0 += 4095
									movi @a1, 0xFFFFFFFFFFFFF000
									a0 &= a1
									mem64[stack + frame.nsz] = a0
									invoke vm.alloc_rw
									if r0 == 0 then
										t0 = abi0.REGI_ERR_OOM
										mem64[stack + frame.rc] = t0
									else
										mem64[stack + frame.np] = r0
										a0 = mem64[dmt + EvalMacroTable.entries_ptr]
										a1 = mem64[dmt + EvalMacroTable.entries_msz]
										if a0 ~= 0 then
											if a1 ~= 0 then
												invoke vm.free
											end
										end
										t0 = mem64[stack + frame.np]
										mem64[dmt + EvalMacroTable.entries_ptr] = t0
										t0 = mem64[stack + frame.ncap]
										mem64[dmt + EvalMacroTable.entries_cap] = t0
										t0 = mem64[stack + frame.nsz]
										mem64[dmt + EvalMacroTable.entries_msz] = t0
									end
								end
							end

							t0 = mem64[stack + frame.rc]
							if t0 == 0 then
								// Ensure dst arena capacity >= smt.arena_used (and non-null)
								t0 = mem64[smt + EvalMacroTable.arena_used]
								t1 = mem64[dmt + EvalMacroTable.arena_cap]
								a0 = mem64[dmt + EvalMacroTable.arena_ptr]
								a1 = 0
								if a0 == 0 then
									a1 = 1
								elseif t1 <u t0 then
									a1 = 1
								end
								if a1 ~= 0 then
									a0 = t0
									a0 += 4095
									movi @a1, 0xFFFFFFFFFFFFF000
									a0 &= a1
									if a0 == 0 then
										movi @a0, 4096
									end
									mem64[stack + frame.nsz] = a0
									invoke vm.alloc_rw
									if r0 == 0 then
										t0 = abi0.REGI_ERR_OOM
										mem64[stack + frame.rc] = t0
									else
										mem64[stack + frame.np] = r0
										a0 = mem64[dmt + EvalMacroTable.arena_ptr]
										a1 = mem64[dmt + EvalMacroTable.arena_cap]
										if a0 ~= 0 then
											if a1 ~= 0 then
												invoke vm.free
											end
										end
										t0 = mem64[stack + frame.np]
										mem64[dmt + EvalMacroTable.arena_ptr] = t0
										t0 = mem64[stack + frame.nsz]
										mem64[dmt + EvalMacroTable.arena_cap] = t0
									end
								end
							end

							t0 = mem64[stack + frame.rc]
							if t0 == 0 then
								a0 = mem64[dmt + EvalMacroTable.entries_ptr]
								a1 = mem64[smt + EvalMacroTable.entries_ptr]
								a2 = scnt
								t1 = EvalMacro.SIZE
								a2 *= t1
								invoke mem.copy

								a2 = mem64[smt + EvalMacroTable.arena_used]
								if a2 >u 0 then
									a0 = mem64[dmt + EvalMacroTable.arena_ptr]
									a1 = mem64[smt + EvalMacroTable.arena_ptr]
									invoke mem.copy
								end

								mem64[dmt + EvalMacroTable.count] = scnt
								t0 = mem64[smt + EvalMacroTable.arena_used]
								mem64[dmt + EvalMacroTable.arena_used] = t0
								t0 = 0
								mem64[dmt + EvalMacroTable.snap_count] = t0
							end
						end
					end

					// 4. Copy EvalSceneMeta if present in src (else clear dst)
					t0 = mem64[stack + frame.rc]
					if t0 == 0 then
						a0 = src
						invoke get_scene_meta
						if r0 ~= 0 then
							mem64[stack + frame.np] = r0
							a0 = dst
							invoke _eval_ensure_scene_meta
							if r0 == 0 then
								t0 = abi0.REGI_ERR_OOM
								mem64[stack + frame.rc] = t0
							else
								a0 := r0
								a1 = mem64[stack + frame.np]
								movi @a2, EvalSceneMeta.SIZE
								invoke mem.copy
							end
						else
							dmt = mem64[dst + EvalSession.macros_ptr]
							if dmt ~= 0 then
								a0 = mem64[dmt + MACRO_SCENE_META_OFF]
								if a0 ~= 0 then
									movi @a1, EVAL_SCENE_META_SZ
									invoke vm.free
									t0 = 0
									mem64[dmt + MACRO_SCENE_META_OFF] = t0
								end
							end
						end
					end
				end
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- Revision Mesh Collector ----

// eval_collect_meshes(arg0=*Revision, arg1=**EditMesh out_arr, arg2=max_cnt) -> ret0=count
align 4
collect_meshes:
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

// _inv_bbox_diag(arg0=*MeshInvariants) -> ret0=bbox_diag_f64
align 4
_inv_bbox_diag:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, align 16
			let inv @ abi.s0, acc @ abi.s1
			inv = a0
			a0 = mem64[inv + abi0.MeshInvariants.bbox_max_x]
			a1 = mem64[inv + abi0.MeshInvariants.bbox_min_x]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = a0
			acc = f64_mul(a0, a1)

			a0 = mem64[inv + abi0.MeshInvariants.bbox_max_y]
			a1 = mem64[inv + abi0.MeshInvariants.bbox_min_y]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = a0
			r0 = f64_mul(a0, a1)
			a1 := r0
			a0 = acc
			acc = f64_add(a0, a1)

			a0 = mem64[inv + abi0.MeshInvariants.bbox_max_z]
			a1 = mem64[inv + abi0.MeshInvariants.bbox_min_z]
			r0 = f64_sub(a0, a1)
			a0 := r0
			a1 = a0
			r0 = f64_mul(a0, a1)
			a1 := r0
			a0 = acc
			r0 = f64_add(a0, a1)
			a0 := r0
			t0 = 0
			a1 = t0
			r0 = f64_max(a0, a1)
			a0 := r0
			r0 = f64_sqrt(a0)
		end
		ret
	end

// eval_observe_rev(arg0=*Revision, arg1=*ByteBuf out_bb, arg2=is_lint_u64) -> ret0=REGI_OK / REGI_ERR_OOM
align 4
observe_revision:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(recs_s: u64[4], invs_s: u8[384], recs_p: u64, invs_p: u64, buf_sz: u64, nrecs: u64, issues: u64, i0: u64, i1: u64, p_idx: u64, q_idx: u64, oom: u64), align 16
			let rev @ abi.s0, outb @ abi.s1, is_lint @ abi.s2, rec @ abi.s3, leaf @ abi.s4
			rev = a0
			outb = a1
			is_lint = a2
			t0 = 0
			mem64[stack + frame.recs_p] = t0
			mem64[stack + frame.invs_p] = t0
			mem64[stack + frame.buf_sz] = t0
			mem64[stack + frame.nrecs] = t0
			mem64[stack + frame.issues] = t0
			mem64[stack + frame.oom] = t0

			// Pass 1: count ALL active records in the 64x64 radix trie (no 32-part cap!)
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
								a1 += 1
								mem64[stack + frame.nrecs] = a1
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

			// Use zero-syscall stack scratch for <=4 parts; dynamic mmap for >4 parts (no cap!)
			t0 = mem64[stack + frame.nrecs]
			if t0 >u 0 then
				if t0 <=u 4 then
					addr_stack @r0, frame.recs_s
					mem64[stack + frame.recs_p] = r0
					addr_stack @r0, frame.invs_s
					mem64[stack + frame.invs_p] = r0
					t0 = 0
					mem64[stack + frame.buf_sz] = t0
					r0 = 1
				else
					a0 = 104
					t0 *= a0
					t0 += 4095
					movi @t1, 0xFFFFFFFFFFFFF000
					t0 &= t1
					mem64[stack + frame.buf_sz] = t0
					a0 = t0
					invoke vm.alloc_rw
					if r0 ~= 0 then
						mem64[stack + frame.recs_p] = r0
						t0 = mem64[stack + frame.nrecs]
						t0 <<= 3
						t0 += r0
						mem64[stack + frame.invs_p] = t0
					end
				end
				if r0 == 0 then
					t0 = 1
					mem64[stack + frame.oom] = t0
				else

					// Pass 2: collect all active *RecordChunk pointers into dynamic recs_p
					t0 = 0
					mem64[stack + frame.p_idx] = t0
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
									a1 = mem64[stack + frame.p_idx]
									a2 = mem64[stack + frame.nrecs]
									if a1 <u a2 then
										a2 = a1
										a2 <<= 3
										a0 = mem64[stack + frame.recs_p]
										mem64[a0 + a2] = rec
										a1 += 1
										mem64[stack + frame.p_idx] = a1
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

			t0 = mem64[stack + frame.oom]
			if t0 ~= 0 then
				r0 = abi0.REGI_ERR_OOM
			else
				if is_lint == 0 then
					// Header: "rev=r<id> parts=<n>\n"
					a0 = outb
					addr @a1, s_obs_rev
					a2 = 5
					invoke bb.push_bytes
					a0 = outb
					a1 = mem64[rev + abi0.Revision.revision_id]
					invoke bb.push_u64_dec
					a0 = outb
					addr @a1, s_obs_parts
					a2 = 7
					invoke bb.push_bytes
					a0 = outb
					a1 = mem64[stack + frame.nrecs]
					invoke bb.push_u64_dec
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
					a0 = mem64[stack + frame.recs_p]
					rec = mem64[a0 + t1]
					// leaf = &invs[p_idx * 96]  (96 == 64 + 32)
					t1 = t0
					t1 <<= 6
					a0 = t0
					a0 <<= 5
					t1 += a0
					leaf = mem64[stack + frame.invs_p]
					leaf += t1
					a0 = mem64[rec + store.RecordChunk.rec + abi0.Record.payload_ptr]
					a1 = leaf
					invoke cad_ops.fast_compute_invariants

					if is_lint ~= 0 then
						a0 = leaf
						a1 = mem16[rec + store.RecordChunk.rec + abi0.Record.mesh_intent]
						invoke em.check_intent
						if r0 ~= 0 then
							t0 = mem64[stack + frame.issues]
							t0 += 1
							mem64[stack + frame.issues] = t0
							a0 = outb
							addr @a1, s_lint_bad
							a2 = 11
							invoke bb.push_bytes
							a0 = outb
							a1 = rec
							a1 += store.RecordChunk.name
							a2 = mem32[rec + store.RecordChunk.name_len]
							invoke bb.push_bytes
							a0 = outb
							a1 = 10
							invoke bb.push_u8
						end
					else
						// "<Name>: V=.. F=.. WT=ok|bad NM=.. B=.. g=.. vol=.. size=(dx,dy,dz)\n"
						a0 = outb
						a1 = rec
						a1 += store.RecordChunk.name
						a2 = mem32[rec + store.RecordChunk.name_len]
						invoke bb.push_bytes

						a0 = outb
						addr @a1, s_obs_colon
						a2 = 4
						invoke bb.push_bytes
						a1 = mem32[leaf + abi0.MeshInvariants.v_count]
						a0 = outb
						invoke bb.push_u64_dec

						a0 = outb
						addr @a1, s_obs_f
						a2 = 3
						invoke bb.push_bytes
						a1 = mem32[leaf + abi0.MeshInvariants.f_count]
						a0 = outb
						invoke bb.push_u64_dec

						t1 = mem32[leaf + abi0.MeshInvariants.watertight]
						a0 = outb
						if t1 ~= 0 then
							addr @a1, s_obs_wt_ok
							a2 = 6
						else
							addr @a1, s_obs_wt_bad
							a2 = 7
						end
						invoke bb.push_bytes

						a0 = outb
						addr @a1, s_obs_nm
						a2 = 4
						invoke bb.push_bytes
						a1 = mem32[leaf + abi0.MeshInvariants.nm_edges]
						a0 = outb
						invoke bb.push_u64_dec

						a0 = outb
						addr @a1, s_obs_b
						a2 = 3
						invoke bb.push_bytes
						a1 = mem32[leaf + abi0.MeshInvariants.b_edges]
						a0 = outb
						invoke bb.push_u64_dec

						a0 = outb
						addr @a1, s_obs_g
						a2 = 3
						invoke bb.push_bytes
						a1 = mem32[leaf + abi0.MeshInvariants.genus]
						movi @t0, 0x80000000
						if a1 >=u t0 then
							movi @t0, 0xFFFFFFFF00000000
							a1 |= t0
						end
						a0 = outb
						invoke bb.push_i64_dec

						a0 = outb
						addr @a1, s_obs_vol
						a2 = 5
						invoke bb.push_bytes
						a1 = mem64[leaf + abi0.MeshInvariants.volume]
						a0 = outb
						invoke iou.push_f64_short

						a0 = outb
						addr @a1, s_obs_size
						a2 = 7
						invoke bb.push_bytes
						a0 = mem64[leaf + abi0.MeshInvariants.bbox_max_x]
						a1 = mem64[leaf + abi0.MeshInvariants.bbox_min_x]
						invoke fm.sub
						a0 := r0
						invoke fm.canon_zero
						a1 := r0
						a0 = outb
						invoke iou.push_f64_short
						a0 = outb
						a1 = ','
						invoke bb.push_u8
						a0 = mem64[leaf + abi0.MeshInvariants.bbox_max_y]
						a1 = mem64[leaf + abi0.MeshInvariants.bbox_min_y]
						invoke fm.sub
						a0 := r0
						invoke fm.canon_zero
						a1 := r0
						a0 = outb
						invoke iou.push_f64_short
						a0 = outb
						a1 = ','
						invoke bb.push_u8
						a0 = mem64[leaf + abi0.MeshInvariants.bbox_max_z]
						a1 = mem64[leaf + abi0.MeshInvariants.bbox_min_z]
						invoke fm.sub
						a0 := r0
						invoke fm.canon_zero
						a1 := r0
						a0 = outb
						invoke iou.push_f64_short
						a0 = outb
						a1 = ')'
						invoke bb.push_u8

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
					a0 = mem64[stack + frame.recs_p]
					rec = mem64[a0 + t1]

					t0 = mem64[stack + frame.p_idx]
					t0 += 1
					mem64[stack + frame.q_idx] = t0
					t1 = mem64[stack + frame.nrecs]
					while t0 <u t1 do
						t1 = t0
						t1 <<= 3
						a0 = mem64[stack + frame.recs_p]
						leaf = mem64[a0 + t1]

						// Exact narrow-phase triangle-triangle + containment contact check
						a0 = mem64[rec + store.RecordChunk.rec + abi0.Record.payload_ptr]
						a1 = mem64[leaf + store.RecordChunk.rec + abi0.Record.payload_ptr]
						movi @a2, 0x3EB0C6F7A0B5ED8D    // 1e-6 m tolerance
						invoke em.check_contact_meshes
						if r0 ~= em.ContactKind.SEPARATED then
							t0 = r0
							t1 = r1
							if is_lint ~= 0 then
								if t0 == em.ContactKind.OVERLAPPING then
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
							invoke bb.push_bytes
							a0 = outb
							a1 = rec
							a1 += store.RecordChunk.name
							a2 = mem32[rec + store.RecordChunk.name_len]
							invoke bb.push_bytes
							a0 = outb
							addr @a1, s_obs_arrow
							a2 = 5
							invoke bb.push_bytes
							a0 = outb
							a1 = leaf
							a1 += store.RecordChunk.name
							a2 = mem32[leaf + store.RecordChunk.name_len]
							invoke bb.push_bytes

							t0 = mem64[stack + frame.i1]
							a0 = outb
							if t0 == em.ContactKind.TOUCHING then
								addr @a1, s_obs_touch
								a2 = 15
							else
								addr @a1, s_obs_over
								a2 = 18
							end
							invoke bb.push_bytes
							a0 = outb
							a1 = mem64[stack + frame.i0]
							invoke iou.push_f64_short
							a0 = outb
							a1 = 10
							invoke bb.push_u8
						else
							// Near-miss warning: separated parts within 2% of smaller bbox diagonal
							mem64[stack + frame.i0] = r1
							a0 = r1
							movi @a1, 0x3EB0C6F7A0B5ED8D    // 1e-6 m floor
							r0 = f64_cmp_lt(a1, a0)
							if r0 ~= 0 then
								// diag_a from invs[p_idx * 96]
								t0 = mem64[stack + frame.p_idx]
								t1 = t0
								t1 <<= 6
								t0 <<= 5
								t1 += t0
								a0 = mem64[stack + frame.invs_p]
								a0 += t1
								invoke _inv_bbox_diag
								mem64[stack + frame.i1] = r0

								// diag_b from invs[q_idx * 96]
								t0 = mem64[stack + frame.q_idx]
								t1 = t0
								t1 <<= 6
								t0 <<= 5
								t1 += t0
								a0 = mem64[stack + frame.invs_p]
								a0 += t1
								invoke _inv_bbox_diag

								// thresh = 0.02 * min(diag_a, diag_b); reject non-finite thresh (+Inf / NaN)
								a0 := r0
								a1 = mem64[stack + frame.i1]
								r0 = f64_min(a0, a1)
								a0 := r0
								movi @a1, 0x3F947AE147AE147B // 0.02
								r0 = f64_mul(a0, a1)
								movi @t1, 0x7FF0000000000000
								t0 = r0
								t0 &= t1
								if t0 ~= t1 then
									a1 := r0                 // thresh (guaranteed finite)
									a0 = mem64[stack + frame.i0] // gap
									r0 = f64_cmp_lt(a0, a1)
								else
									r0 = 0
								end
								if r0 ~= 0 then
									a0 = outb
									addr @a1, s_obs_near_pre
									a2 = 19
									invoke bb.push_bytes
									a0 = outb
									a1 = rec
									a1 += store.RecordChunk.name
									a2 = mem32[rec + store.RecordChunk.name_len]
									invoke bb.push_bytes
									a0 = outb
									addr @a1, s_obs_arrow
									a2 = 5
									invoke bb.push_bytes
									a0 = outb
									a1 = leaf
									a1 += store.RecordChunk.name
									a2 = mem32[leaf + store.RecordChunk.name_len]
									invoke bb.push_bytes
									a0 = outb
									addr @a1, s_obs_near_gap
									a2 = 6
									invoke bb.push_bytes
									a0 = outb
									a1 = mem64[stack + frame.i0]
									invoke iou.push_f64_short
									a0 = outb
									addr @a1, s_obs_near_hint
									addr @a2, s_obs_near_hint_end
									a2 -= a1
									invoke bb.push_bytes
								end
							end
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

				a1 = mem64[stack + frame.buf_sz]
				if a1 ~= 0 then
					a0 = mem64[stack + frame.recs_p]
					if a0 ~= 0 then
						invoke vm.free
					end
				end

				if is_lint ~= 0 then
					t0 = mem64[stack + frame.issues]
					if t0 == 0 then
						a0 = outb
						addr @a1, s_lint_ok
						addr @a2, s_lint_ok_end
						a2 -= a1
						invoke bb.push_bytes
					end
				end

				r0 = abi0.REGI_OK
			end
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
			match t1
				when ' ', 9, 13 then
					t0 += 1
				when 10 then
					t0 += 1
					t1 = mem32[cur + EvalCur.line]
					t1 += 1
					mem32[cur + EvalCur.line] = t1:32
				when '#' then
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
				when '/' then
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

// _eval_atom(arg0=*EvalSession, arg1=*EvalCur) -> (ret0=f64_bits, ret1=UNIT_* (>=0) or REGI_ERR_* (<0))
// Parses bare number (UNIT_NONE), length suffix (um/mm/cm/m/in/ft -> meters, UNIT_LEN),
// angle suffix (deg -> rad / rad -> rad, UNIT_ANGLE), 'pi' (UNIT_NONE), or `let` var (with its unit_kind).
align 4
_eval_atom:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(neg: u64, val: u64, uk: u64, idp: u64, idl: u64, bad_suf: u64, found: u64), align 16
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
				mem64[stack + frame.bad_suf] = t0
				mem64[stack + frame.uk] = t0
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
							// Scan decimal + scientific notation f64 via std/parse.asm scan_f64_bits
							a0 = src
							a0 += pos
							a1 = src
							a1 += len
							invoke prs.scan_f64_bits
							if r0 == 0 then
								r1 = abi0.REGI_ERR_PARSE
							else
								mem64[stack + frame.val] = r1
								pos = r0
								pos -= src
								mem64[cur + EvalCur.pos] = pos

								// Check optional immediate unit suffix (um|mm|cm|m|in|ft -> UNIT_LEN; deg|rad -> UNIT_ANGLE); bare -> UNIT_NONE!
								a0 = cur
								invoke _cur_scan_ident
								if r1 >u 0 then
									mem64[stack + frame.idp] = r0
									mem64[stack + frame.idl] = r1
									a0 := r0
									a1 := r1
									addr @a2, s_kw_mm
									a3 = 2
									invoke _span_eq_lit
									if r0 ~= 0 then
										a0 = mem64[stack + frame.val]
										movi @a1, UNIT_MM_F64
										invoke fm.mul
										mem64[stack + frame.val] = r0
										t0 = UNIT_LEN
										mem64[stack + frame.uk] = t0
									else
										a0 = mem64[stack + frame.idp]
										a1 = mem64[stack + frame.idl]
										addr @a2, s_kw_cm
										a3 = 2
										invoke _span_eq_lit
										if r0 ~= 0 then
											a0 = mem64[stack + frame.val]
											movi @a1, UNIT_CM_F64
											invoke fm.mul
											mem64[stack + frame.val] = r0
											t0 = UNIT_LEN
											mem64[stack + frame.uk] = t0
										else
											a0 = mem64[stack + frame.idp]
											a1 = mem64[stack + frame.idl]
											addr @a2, s_kw_in
											a3 = 2
											invoke _span_eq_lit
											if r0 ~= 0 then
												a0 = mem64[stack + frame.val]
												movi @a1, UNIT_IN_F64
												invoke fm.mul
												mem64[stack + frame.val] = r0
												t0 = UNIT_LEN
												mem64[stack + frame.uk] = t0
											else
												a0 = mem64[stack + frame.idp]
												a1 = mem64[stack + frame.idl]
												addr @a2, s_kw_um
												a3 = 2
												invoke _span_eq_lit
												if r0 ~= 0 then
													a0 = mem64[stack + frame.val]
													movi @a1, UNIT_UM_F64
													invoke fm.mul
													mem64[stack + frame.val] = r0
													t0 = UNIT_LEN
													mem64[stack + frame.uk] = t0
												else
													a0 = mem64[stack + frame.idp]
													a1 = mem64[stack + frame.idl]
													addr @a2, s_kw_ft
													a3 = 2
													invoke _span_eq_lit
													if r0 ~= 0 then
														a0 = mem64[stack + frame.val]
														movi @a1, UNIT_FT_F64
														invoke fm.mul
														mem64[stack + frame.val] = r0
														t0 = UNIT_LEN
														mem64[stack + frame.uk] = t0
													else
														a0 = mem64[stack + frame.idp]
														a1 = mem64[stack + frame.idl]
														addr @a2, s_kw_m
														a3 = 1
														invoke _span_eq_lit
														if r0 ~= 0 then
															t0 = UNIT_LEN
															mem64[stack + frame.uk] = t0
														else
															a0 = mem64[stack + frame.idp]
															a1 = mem64[stack + frame.idl]
															addr @a2, s_kw_deg
															a3 = 3
															invoke _span_eq_lit
															if r0 ~= 0 then
																a0 = mem64[stack + frame.val]
																movi @a1, fm.F64_DEG_TO_RAD
																invoke fm.mul
																mem64[stack + frame.val] = r0
																t0 = UNIT_ANGLE
																mem64[stack + frame.uk] = t0
															else
																a0 = mem64[stack + frame.idp]
																a1 = mem64[stack + frame.idl]
																addr @a2, s_kw_rad
																a3 = 3
																invoke _span_eq_lit
																if r0 ~= 0 then
																	t0 = UNIT_ANGLE
																	mem64[stack + frame.uk] = t0
																else
																	t0 = 1
																	mem64[stack + frame.bad_suf] = t0
																end
															end
														end
													end
												end
											end
										end
									end
								end

								t0 = mem64[stack + frame.bad_suf]
								if t0 ~= 0 then
									r0 = 0
									r1 = abi0.REGI_ERR_PARSE
								else
									a0 = mem64[stack + frame.val]
									t0 = mem64[stack + frame.neg]
									if t0 ~= 0 then
										invoke fm.neg
										a0 := r0
									end
									r0 := a0
									r1 = mem64[stack + frame.uk]
								end
							end
						else
							// Built-in constant 'pi' or identifier lookup in sess.vars_ptr
							a0 = cur
							invoke _cur_scan_ident
							if r1 == 0 then
								r0 = 0
								r1 = abi0.REGI_ERR_PARSE
							else
								mem64[stack + frame.idp] = r0
								mem64[stack + frame.idl] = r1
								a0 := r0
								a1 := r1
								addr @a2, s_kw_pi
								a3 = 2
								invoke _span_eq_lit
								if r0 ~= 0 then
									movi @t0, fm.F64_PI
									mem64[stack + frame.val] = t0
									t0 = UNIT_NONE
									mem64[stack + frame.uk] = t0
									t0 = 1
									mem64[stack + frame.found] = t0
								else
									pos = 0
									len = mem32[sess + EvalSession.var_count]
									t0 = 0
									mem64[stack + frame.found] = t0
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
												a1 = mem8[a0 + EvalVar.unit_kind]
												mem64[stack + frame.uk] = a1
												a0 = mem64[a0 + EvalVar.val_f64]
												mem64[stack + frame.val] = a0
												t0 = 1
												mem64[stack + frame.found] = t0
												break
											end
										end
										pos += 1
									end
								end
								t0 = mem64[stack + frame.found]
								if t0 == 0 then
									r0 = 0
									r1 = abi0.REGI_ERR_INVAL
								else
									a0 = mem64[stack + frame.val]
									t0 = mem64[stack + frame.neg]
									if t0 ~= 0 then
										invoke fm.neg
										a0 := r0
									end
									r0 := a0
									r1 = mem64[stack + frame.uk]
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

// _eval_binop(arg0=lhs_f64, arg1=rhs_f64, arg2=op_u8, arg3=u_lhs, arg4=u_rhs) -> (ret0=result_f64, ret1=u_res)
// Supports '+', '-', '*', '/', and '%' (floored modulo: a - b * floor(a / b)) with exact dimensional unit propagation.
align 4
_eval_binop:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let lhs @ abi.s0, rhs @ abi.s1, op @ abi.s2, ua @ abi.s3, ub @ abi.s4
			lhs = a0
			rhs = a1
			op = a2
			ua = a3
			ub = a4
			match op
				when '+' then
					invoke fm.add
				when '-' then
					invoke fm.sub
				when '*' then
					invoke fm.mul
				when '/' then
					invoke fm.div
				else
					// '%' floored modulo: a - b * floor(a / b)
					invoke fm.div
					a0 := r0
					invoke fm.floor
					a1 := r0
					a0 = rhs
					invoke fm.mul
					a1 := r0
					a0 = lhs
					invoke fm.sub
					a0 := r0
					invoke fm.canon_zero
			end

			// Propagate exact dimensional unit kind (UNIT_NONE=0, UNIT_LEN=1, UNIT_ANGLE=2)
			match op
				when '/' then
					if ua == ub then
						r1 = UNIT_NONE
					elseif ua == UNIT_LEN then
						if ub == UNIT_NONE then
							r1 = UNIT_LEN
						else
							r1 = UNIT_NONE
						end
					elseif ua == UNIT_ANGLE then
						if ub == UNIT_NONE then
							r1 = UNIT_ANGLE
						else
							r1 = UNIT_NONE
						end
					else
						r1 = UNIT_NONE
					end
				else
					if ua == UNIT_LEN then
						r1 = UNIT_LEN
					elseif ub == UNIT_LEN then
						r1 = UNIT_LEN
					elseif ua == UNIT_ANGLE then
						r1 = UNIT_ANGLE
					elseif ub == UNIT_ANGLE then
						r1 = UNIT_ANGLE
					else
						r1 = UNIT_NONE
					end
			end
		end
		ret
	end

// _lookup_math_fn(arg0=ptr, arg1=len) -> (ret0=FN_* or 0, ret1=arity 1..3)
align 4
_lookup_math_fn:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, abi.s0, abi.s1, align 16
			let p @ abi.s0, l @ abi.s1
			p = a0
			l = a1

			addr @a2, s_kw_sqrt
			a3 = 4
			invoke _span_eq_lit
			if r0 ~= 0 then
				r0 = FN_SQRT
				r1 = 1
			else
				a0 = p
				a1 = l
				addr @a2, s_kw_sin
				a3 = 3
				invoke _span_eq_lit
				if r0 ~= 0 then
					r0 = FN_SIN
					r1 = 1
				else
					a0 = p
					a1 = l
					addr @a2, s_kw_cos
					a3 = 3
					invoke _span_eq_lit
					if r0 ~= 0 then
						r0 = FN_COS
						r1 = 1
					else
						a0 = p
						a1 = l
						addr @a2, s_kw_tan
						a3 = 3
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = FN_TAN
							r1 = 1
						else
							a0 = p
							a1 = l
							addr @a2, s_kw_abs
							a3 = 3
							invoke _span_eq_lit
							if r0 ~= 0 then
								r0 = FN_ABS
								r1 = 1
							else
								a0 = p
								a1 = l
								addr @a2, s_kw_floor
								a3 = 5
								invoke _span_eq_lit
								if r0 ~= 0 then
									r0 = FN_FLOOR
									r1 = 1
								else
									a0 = p
									a1 = l
									addr @a2, s_kw_ceil
									a3 = 4
									invoke _span_eq_lit
									if r0 ~= 0 then
										r0 = FN_CEIL
										r1 = 1
									else
										a0 = p
										a1 = l
										addr @a2, s_kw_round
										a3 = 5
										invoke _span_eq_lit
										if r0 ~= 0 then
											r0 = FN_ROUND
											r1 = 1
										else
											a0 = p
											a1 = l
											addr @a2, s_kw_atan2
											a3 = 5
											invoke _span_eq_lit
											if r0 ~= 0 then
												r0 = FN_ATAN2
												r1 = 2
											else
												a0 = p
												a1 = l
												addr @a2, s_kw_min
												a3 = 3
												invoke _span_eq_lit
												if r0 ~= 0 then
													r0 = FN_MIN
													r1 = 2
												else
													a0 = p
													a1 = l
													addr @a2, s_kw_max
													a3 = 3
													invoke _span_eq_lit
													if r0 ~= 0 then
														r0 = FN_MAX
														r1 = 2
													else
														a0 = p
														a1 = l
														addr @a2, s_kw_pow
														a3 = 3
														invoke _span_eq_lit
														if r0 ~= 0 then
															r0 = FN_POW
															r1 = 2
														else
															a0 = p
															a1 = l
															addr @a2, s_kw_clamp
															a3 = 5
															invoke _span_eq_lit
															if r0 ~= 0 then
																r0 = FN_CLAMP
																r1 = 3
															else
																a0 = p
																a1 = l
																addr @a2, s_kw_lerp
																a3 = 4
																invoke _span_eq_lit
																if r0 ~= 0 then
																	r0 = FN_LERP
																	r1 = 3
																else
																	a0 = p
																	a1 = l
																	addr @a2, s_kw_ease
																	a3 = 4
																	invoke _span_eq_lit
																	if r0 ~= 0 then
																		r0 = FN_EASE
																		r1 = 1
																	else
																		r0 = 0
																		r1 = 0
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
		ret
	end

// _eval_math_fn(arg0=fn_op_u8, arg1=v0, arg2=v1, arg3=v2) -> ret0=result_f64
align 4
_eval_math_fn:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, align 16
			let op @ abi.s0, tv @ abi.s1
			op = a0
			t0 = op
			movi @t1, 0xBF
			t0 &= t1                            // strip FN_NEG_BIT
			a0 = a1
			a1 = a2
			a2 = a3
			match t0
				when FN_SQRT then
					invoke fm.sqrt
				when FN_SIN then
					invoke fm.sin
				when FN_COS then
					invoke fm.cos
				when FN_TAN then
					invoke fb.tan
				when FN_ABS then
					invoke fm.abs
				when FN_FLOOR then
					invoke fm.floor
				when FN_CEIL then
					invoke fb.ceil
				when FN_ROUND then
					invoke fb.round
				when FN_ATAN2 then
					invoke fm.atan2
				when FN_MIN then
					invoke fm.min
				when FN_MAX then
					invoke fm.max
				when FN_POW then
					invoke fb.pow
				when FN_LERP then
					invoke fb.lerp
				when FN_EASE then
					// clamp t to [0,1], then cubic smoothstep t*t*(3 - 2*t)
					a1 = 0
					movi @a2, 0x3FF0000000000000
					invoke fb.clamp
					tv = r0
					a0 = tv
					movi @a1, 0x4000000000000000    // 2.0
					invoke fm.mul
					a1 = r0
					movi @a0, 0x4008000000000000    // 3.0
					invoke fm.sub
					a1 = r0
					a0 = tv
					invoke fm.mul
					a1 = tv
					a0 := r0
					invoke fm.mul
				else
					invoke fb.clamp
			end
			t0 = op
			t0 &= FN_NEG_BIT
			if t0 ~= 0 then
				a0 := r0
				invoke fm.neg
			end
		end
		ret
	end

// _eval_expr(arg0=*EvalSession, arg1=*EvalCur) -> (ret0=f64_bits, ret1=UNIT_* (>=0) or REGI_ERR_* (<0))
// Non-recursive shunting-yard supporting +, -, *, /, %, unary -/+, (...), math functions (depth 16),
// and exact dimensional unit tracking via parallel unit_stk: u8[32].
align 4
_eval_expr:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(val_stk: u64[32], unit_stk: u8[32], op_stk: u8[32], open_stk: u8[16], arg_stk: u8[16], macro_stk: u64[16], mvals: u64[8], muks: u8[8], err_s: i64, cur_op: u64, saved_pos: u64, neg_fn: u64, res_uk: u64, mdepth: u64, base_pd: u64, base_ot: u64, base_vt: u64, skip_atom: u64, mac_p: u64, idp: u64, idl: u64), align 16
			let sess @ abi.s0, cur @ abi.s1, vtop @ abi.s2, otop @ abi.s3, pdepth @ abi.s4
			sess = a0
			cur = a1
			vtop = 0
			otop = 0
			pdepth = 0
			t0 = 0
			mem64[stack + frame.err_s] = t0
			mem64[stack + frame.mdepth] = t0
			mem64[stack + frame.base_pd] = t0
			mem64[stack + frame.base_ot] = t0
			mem64[stack + frame.base_vt] = t0
			mem64[stack + frame.skip_atom] = t0

			repeat
				// Phase 1: consume leading '(', '-(', '+(', 'fn(', '-fn(', '+fn(' up to depth 16, then scan one atom
				t0 = mem64[stack + frame.skip_atom]
				if t0 == 0 then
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
							addr_stack @a0, frame.open_stk
							mem8[a0 + pdepth] = a1
							addr_stack @a0, frame.arg_stk
							a1 = 0
							mem8[a0 + pdepth] = a1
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
								addr_stack @a0, frame.open_stk
								mem8[a0 + pdepth] = a1
								addr_stack @a0, frame.arg_stk
								a1 = 0
								mem8[a0 + pdepth] = a1
								pdepth += 1
							else
								// Check '-fn(' or '-macro('
								a0 = cur
								invoke _cur_scan_ident
								t0 = 0
								mem64[stack + frame.mac_p] = t0
								if r1 >u 0 then
									mem64[stack + frame.idp] = r0
									mem64[stack + frame.idl] = r1
									a0 := r0
									a1 := r1
									invoke _lookup_math_fn
									t0 = r0
									if t0 == 0 then
										a0 = sess
										a1 = mem64[stack + frame.idp]
										a2 = mem64[stack + frame.idl]
										invoke _eval_macro_lookup
										if r0 ~= 0 then
											mem64[stack + frame.mac_p] = r0
											t0 = FN_MACRO
										else
											t0 = 0
										end
									end
								end
								if t0 ~= 0 then
									mem64[stack + frame.neg_fn] = t0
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
										a1 = mem64[stack + frame.neg_fn]
										a1 |= FN_NEG_BIT
										addr_stack @a0, frame.op_stk
										mem8[a0 + otop] = a1
										otop += 1
										addr_stack @a0, frame.open_stk
										mem8[a0 + pdepth] = a1
										addr_stack @a0, frame.macro_stk
										t0 = pdepth
										t0 <<= 3
										a2 = mem64[stack + frame.mac_p]
										mem64[a0 + t0] = a2
										addr_stack @a0, frame.arg_stk
										a1 = 1
										mem8[a0 + pdepth] = a1
										pdepth += 1
										if a2 ~= 0 then
											// Check 0-arg macro call '-mac()'
											a0 = cur
											invoke _cur_skip_ws
											t0 = mem64[cur + EvalCur.pos]
											t1 = mem64[cur + EvalCur.len]
											if t0 <u t1 then
												a0 = mem64[cur + EvalCur.src]
												a1 = mem8[a0 + t0]
												if a1 == ')' then
													addr_stack @a0, frame.arg_stk
													t0 = pdepth
													t0 -= 1
													a1 = 0
													mem8[a0 + t0] = a1
													a1 = 1
													mem64[stack + frame.skip_atom] = a1
													break
												end
											end
										end
									else
										t0 = mem64[stack + frame.saved_pos]
										mem64[cur + EvalCur.pos] = t0
										break
									end
								else
									t0 = mem64[stack + frame.saved_pos]
									mem64[cur + EvalCur.pos] = t0
									break
								end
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
								addr_stack @a0, frame.open_stk
								mem8[a0 + pdepth] = a1
								addr_stack @a0, frame.arg_stk
								a1 = 0
								mem8[a0 + pdepth] = a1
								pdepth += 1
							else
								// Check '+fn(' or '+macro('
								a0 = cur
								invoke _cur_scan_ident
								t0 = 0
								mem64[stack + frame.mac_p] = t0
								if r1 >u 0 then
									mem64[stack + frame.idp] = r0
									mem64[stack + frame.idl] = r1
									a0 := r0
									a1 := r1
									invoke _lookup_math_fn
									t0 = r0
									if t0 == 0 then
										a0 = sess
										a1 = mem64[stack + frame.idp]
										a2 = mem64[stack + frame.idl]
										invoke _eval_macro_lookup
										if r0 ~= 0 then
											mem64[stack + frame.mac_p] = r0
											t0 = FN_MACRO
										else
											t0 = 0
										end
									end
								end
								if t0 ~= 0 then
									mem64[stack + frame.neg_fn] = t0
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
										a1 = mem64[stack + frame.neg_fn]
										addr_stack @a0, frame.op_stk
										mem8[a0 + otop] = a1
										otop += 1
										addr_stack @a0, frame.open_stk
										mem8[a0 + pdepth] = a1
										addr_stack @a0, frame.macro_stk
										t0 = pdepth
										t0 <<= 3
										a2 = mem64[stack + frame.mac_p]
										mem64[a0 + t0] = a2
										addr_stack @a0, frame.arg_stk
										a1 = 1
										mem8[a0 + pdepth] = a1
										pdepth += 1
										if a2 ~= 0 then
											a0 = cur
											invoke _cur_skip_ws
											t0 = mem64[cur + EvalCur.pos]
											t1 = mem64[cur + EvalCur.len]
											if t0 <u t1 then
												a0 = mem64[cur + EvalCur.src]
												a1 = mem8[a0 + t0]
												if a1 == ')' then
													addr_stack @a0, frame.arg_stk
													t0 = pdepth
													t0 -= 1
													a1 = 0
													mem8[a0 + t0] = a1
													a1 = 1
													mem64[stack + frame.skip_atom] = a1
													break
												end
											end
										end
									else
										t0 = mem64[stack + frame.saved_pos]
										mem64[cur + EvalCur.pos] = t0
										break
									end
								else
									t0 = mem64[stack + frame.saved_pos]
									mem64[cur + EvalCur.pos] = t0
									break
								end
							end
						else
							// Check 'fn(' or 'macro(' (without sign)
							mem64[stack + frame.saved_pos] = t0
							a0 = cur
							invoke _cur_scan_ident
							t0 = 0
							mem64[stack + frame.mac_p] = t0
							if r1 >u 0 then
								mem64[stack + frame.idp] = r0
								mem64[stack + frame.idl] = r1
								a0 := r0
								a1 := r1
								invoke _lookup_math_fn
								t0 = r0
								if t0 == 0 then
									a0 = sess
									a1 = mem64[stack + frame.idp]
									a2 = mem64[stack + frame.idl]
									invoke _eval_macro_lookup
									if r0 ~= 0 then
										mem64[stack + frame.mac_p] = r0
										t0 = FN_MACRO
									else
										t0 = 0
									end
								end
							end
							if t0 ~= 0 then
								mem64[stack + frame.neg_fn] = t0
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
									a1 = mem64[stack + frame.neg_fn]
									addr_stack @a0, frame.op_stk
									mem8[a0 + otop] = a1
									otop += 1
									addr_stack @a0, frame.open_stk
									mem8[a0 + pdepth] = a1
									addr_stack @a0, frame.macro_stk
									t0 = pdepth
									t0 <<= 3
									a2 = mem64[stack + frame.mac_p]
									mem64[a0 + t0] = a2
									addr_stack @a0, frame.arg_stk
									a1 = 1
									mem8[a0 + pdepth] = a1
									pdepth += 1
									if a2 ~= 0 then
										a0 = cur
										invoke _cur_skip_ws
										t0 = mem64[cur + EvalCur.pos]
										t1 = mem64[cur + EvalCur.len]
										if t0 <u t1 then
											a0 = mem64[cur + EvalCur.src]
											a1 = mem8[a0 + t0]
											if a1 == ')' then
												addr_stack @a0, frame.arg_stk
												t0 = pdepth
												t0 -= 1
												a1 = 0
												mem8[a0 + t0] = a1
												a1 = 1
												mem64[stack + frame.skip_atom] = a1
												break
											end
										end
									end
								else
									t0 = mem64[stack + frame.saved_pos]
									mem64[cur + EvalCur.pos] = t0
									break
								end
							else
								t0 = mem64[stack + frame.saved_pos]
								mem64[cur + EvalCur.pos] = t0
								break
							end
						end
					until cur == 0

					t0 = mem64[stack + frame.err_s]
					if t0 ~= 0 then
						break
					end

					t0 = mem64[stack + frame.skip_atom]
					if t0 == 0 then
						a0 = sess
						a1 = cur
						invoke _eval_atom
						if r1 <s 0 then
							mem64[stack + frame.err_s] = r1
							break
						end
						if vtop >=u 32 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.err_s] = t0
							break
						end
						addr_stack @a3, frame.val_stk
						t0 = vtop
						t0 <<= 3
						mem64[a3 + t0] = r0
						addr_stack @a3, frame.unit_stk
						mem8[a3 + vtop] = r1
						vtop += 1
					else
						t0 = 0
						mem64[stack + frame.skip_atom] = t0
					end
				else
					t0 = 0
					mem64[stack + frame.skip_atom] = t0
				end

				// Phase 2: consume closing ')', ',' inside math fn / macro, or binary op + - * / %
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
					match t1
						when ')' then
							a2 = mem64[stack + frame.base_pd]
							if pdepth == a2 then
								// Belongs to outer call like box((1+2), 3, 4) — stop without consuming!
								break
							end
							t0 += 1
							mem64[cur + EvalCur.pos] = t0
							pdepth -= 1

							a2 = mem64[stack + frame.base_ot]
							while otop >u a2 do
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
									invoke fm.neg
									addr_stack @a1, frame.val_stk
									t0 = vtop
									t0 -= 1
									t0 <<= 3
									mem64[a1 + t0] = r0
									break
								elseif t1 >=u 0x80 then
									a0 = t1
									movi @a1, 0xBF
									a0 &= a1
									if a0 == FN_MACRO then
										// Scalar def macro reduction! Push iterative macro frame into EvalMacroTable!
										addr_stack @a3, frame.macro_stk
										a2 = pdepth
										a2 <<= 3
										a3 = mem64[a3 + a2]
										mem64[stack + frame.mac_p] = a3
										a2 = mem32[a3 + EvalMacro.param_count]
										addr_stack @a4, frame.arg_stk
										a1 = mem8[a4 + pdepth]
										if a1 ~= a2 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.err_s] = t0
											break
										end
										if vtop <u a2 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.err_s] = t0
											break
										end
										t0 = mem64[stack + frame.mdepth]
										if t0 >=u EVAL_MAX_MDEPTH then
											t0 = abi0.REGI_ERR_CYCLE
											mem64[stack + frame.err_s] = t0
											break
										end
										// Save neg bit in neg_fn
										a4 = t1
										a4 &= FN_NEG_BIT
										mem64[stack + frame.neg_fn] = a4

										// Pop a2 args into mvals[0..a2-1] & muks[0..a2-1]
										vtop -= a2
										t0 = 0
										while t0 <u a2 do
											a1 = vtop
											a1 += t0
											a3 = a1
											a3 <<= 3
											addr_stack @a4, frame.val_stk
											a3 = mem64[a4 + a3]
											addr_stack @a4, frame.mvals
											a0 = t0
											a0 <<= 3
											mem64[a4 + a0] = a3
											addr_stack @a4, frame.unit_stk
											a3 = mem8[a4 + a1]
											addr_stack @a4, frame.muks
											mem8[a4 + t0] = a3
											t0 += 1
										end

										// Save outer cursor & base marks into EvalMacroTable + MACRO_EXPR_FRAMES_OFF + mdepth*336
										t0 = mem64[stack + frame.mdepth]
										a1 = EVAL_MACRO_FRAME_SZ
										t0 *= a1
										a0 = mem64[sess + EvalSession.macros_ptr]
										a0 += MACRO_EXPR_FRAMES_OFF
										a0 += t0
										mem64[stack + frame.res_uk] = a0        // frame ptr
										t1 = mem64[cur + EvalCur.src]
										mem64[a0 + 0] = t1
										t1 = mem64[cur + EvalCur.len]
										mem64[a0 + 8] = t1
										t1 = mem64[cur + EvalCur.pos]
										mem64[a0 + 16] = t1
										t1 = mem64[stack + frame.base_pd]
										mem64[a0 + 24] = t1
										t1 = mem64[stack + frame.base_ot]
										mem64[a0 + 32] = t1
										t1 = mem64[stack + frame.base_vt]
										mem64[a0 + 40] = t1
										t1 = mem64[stack + frame.neg_fn]
										mem64[a0 + 48] = t1
										t1 = mem64[stack + frame.mac_p]
										mem64[a0 + 56] = t1

										// Bind macro parameters into sess.vars
										a4 = a0
										a4 += 64
										a0 = sess
										a1 = mem64[stack + frame.mac_p]
										addr_stack @a2, frame.mvals
										addr_stack @a3, frame.muks
										invoke _eval_save_bind_params
										if r0 ~= abi0.REGI_OK then
											mem64[stack + frame.err_s] = r0
											break
										end

										// Switch cur to macro body & push mdepth
										t0 = mem64[stack + frame.mdepth]
										t0 += 1
										mem64[stack + frame.mdepth] = t0
										mem64[stack + frame.base_pd] = pdepth
										mem64[stack + frame.base_ot] = otop
										mem64[stack + frame.base_vt] = vtop

										a0 = mem64[sess + EvalSession.macros_ptr]
										a1 = mem64[a0 + EvalMacroTable.arena_ptr]
										a2 = mem64[stack + frame.mac_p]
										t0 = mem64[a2 + EvalMacro.body_off]
										a1 += t0
										mem64[cur + EvalCur.src] = a1
										t0 = mem64[a2 + EvalMacro.body_len]
										mem64[cur + EvalCur.len] = t0
										t0 = 0
										mem64[cur + EvalCur.pos] = t0

										t0 = 'M'
										mem64[stack + frame.cur_op] = t0
										break
									else
										// Math function reduction! Verify arity against arg_stk[pdepth]
										if a0 == FN_CLAMP then
											a2 = 3
										elseif a0 == FN_LERP then
											a2 = 3
										elseif a0 == FN_EASE then
											a2 = 1
										elseif a0 >=u FN_ATAN2 then
											a2 = 2
										else
											a2 = 1
										end
										addr_stack @a3, frame.arg_stk
										a1 = mem8[a3 + pdepth]
										if a1 ~= a2 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.err_s] = t0
											break
										end
										if vtop <u a2 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.err_s] = t0
											break
										end
										mem64[stack + frame.neg_fn] = a2
										a3 = UNIT_NONE
										t0 = vtop
										t0 -= a2
										addr_stack @a4, frame.unit_stk
										a4 += t0
										if a0 == FN_ABS then
											a3 = mem8[a4 + 0]
										elseif a0 == FN_MIN then
											a3 = mem8[a4 + 0]
											if a3 == UNIT_NONE then
												a3 = mem8[a4 + 1]
											end
										elseif a0 == FN_MAX then
											a3 = mem8[a4 + 0]
											if a3 == UNIT_NONE then
												a3 = mem8[a4 + 1]
											end
										elseif a0 == FN_CLAMP then
											a3 = mem8[a4 + 0]
											if a3 == UNIT_NONE then
												a3 = mem8[a4 + 1]
												if a3 == UNIT_NONE then
													a3 = mem8[a4 + 2]
												end
											end
										elseif a0 == FN_LERP then
											a3 = mem8[a4 + 0]
											if a3 == UNIT_NONE then
												a3 = mem8[a4 + 1]
											end
										elseif a0 == FN_EASE then
											a3 = UNIT_NONE
										end
										mem64[stack + frame.res_uk] = a3

										addr_stack @a3, frame.val_stk
										t0 = vtop
										t0 -= a2
										t0 <<= 3
										a3 += t0
										a0 = t1
										a1 = mem64[a3 + 0]
										if a2 == 1 then
											a2 = 0
											a3 = 0
										elseif a2 == 2 then
											a2 = mem64[a3 + 8]
											a3 = 0
										else
											a2 = mem64[a3 + 8]
											a3 = mem64[a3 + 16]
										end
										invoke _eval_math_fn
										a2 = mem64[stack + frame.neg_fn]
										vtop -= a2
										addr_stack @a3, frame.val_stk
										t0 = vtop
										t0 <<= 3
										mem64[a3 + t0] = r0
										addr_stack @a3, frame.unit_stk
										a1 = mem64[stack + frame.res_uk]
										mem8[a3 + vtop] = a1
										vtop += 1
										break
									end
								else
									if vtop <u 2 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.err_s] = t0
										break
									end
									addr_stack @a0, frame.unit_stk
									t0 = vtop
									t0 -= 2
									a0 += t0
									a3 = mem8[a0 + 0]
									a4 = mem8[a0 + 1]
									addr_stack @a2, frame.val_stk
									t0 <<= 3
									a2 += t0
									a0 = mem64[a2]
									a1 = mem64[a2 + 8]
									a2 = t1
									invoke _eval_binop
									vtop -= 1
									addr_stack @a3, frame.val_stk
									t0 = vtop
									t0 -= 1
									addr_stack @t1, frame.unit_stk
									mem8[t1 + t0] = r1
									t0 <<= 3
									mem64[a3 + t0] = r0
								end
								a2 = mem64[stack + frame.base_ot]
							end
							t0 = mem64[stack + frame.err_s]
							if t0 ~= 0 then
								break
							end
							t0 = mem64[stack + frame.cur_op]
							if t0 == 'M' then
								break
							end
						when ',' then
							// Consume ',' ONLY if innermost open paren is a math function or macro (>= 0x80)
							a2 = mem64[stack + frame.base_pd]
							if pdepth == a2 then
								break
							end
							addr_stack @a0, frame.open_stk
							a1 = pdepth
							a1 -= 1
							a2 = mem8[a0 + a1]
							if a2 <u 0x80 then
								break
							end
							t0 += 1
							mem64[cur + EvalCur.pos] = t0
							// Drain binary ops down to the function marker (keep marker on op_stk!)
							a2 = mem64[stack + frame.base_ot]
							while otop >u a2 do
								addr_stack @a0, frame.op_stk
								t0 = otop
								t0 -= 1
								t1 = mem8[a0 + t0]
								if t1 >=u 0x80 then
									break
								elseif t1 == '(' then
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
								addr_stack @a0, frame.unit_stk
								t0 = vtop
								t0 -= 2
								a0 += t0
								a3 = mem8[a0 + 0]
								a4 = mem8[a0 + 1]
								addr_stack @a2, frame.val_stk
								t0 <<= 3
								a2 += t0
								a0 = mem64[a2]
								a1 = mem64[a2 + 8]
								a2 = t1
								invoke _eval_binop
								vtop -= 1
								addr_stack @a3, frame.val_stk
								t0 = vtop
								t0 -= 1
								addr_stack @t1, frame.unit_stk
								mem8[t1 + t0] = r1
								t0 <<= 3
								mem64[a3 + t0] = r0
								a2 = mem64[stack + frame.base_ot]
							end
							t0 = mem64[stack + frame.err_s]
							if t0 ~= 0 then
								break
							end
							addr_stack @a0, frame.arg_stk
							a1 = pdepth
							a1 -= 1
							a2 = mem8[a0 + a1]
							a2 += 1
							mem8[a0 + a1] = a2
							t0 = ','
							mem64[stack + frame.cur_op] = t0
							break
						when '+', '-' then
							t0 += 1
							mem64[cur + EvalCur.pos] = t0
							mem64[stack + frame.cur_op] = t1
							a2 = mem64[stack + frame.base_ot]
							while otop >u a2 do
								addr_stack @a0, frame.op_stk
								t0 = otop
								t0 -= 1
								t1 = mem8[a0 + t0]
								if t1 == '(' then
									break
								elseif t1 == 'n' then
									break
								elseif t1 >=u 0x80 then
									break
								end
								otop -= 1
								if vtop <u 2 then
									t0 = abi0.REGI_ERR_PARSE
									mem64[stack + frame.err_s] = t0
									break
								end
								addr_stack @a0, frame.unit_stk
								t0 = vtop
								t0 -= 2
								a0 += t0
								a3 = mem8[a0 + 0]
								a4 = mem8[a0 + 1]
								addr_stack @a2, frame.val_stk
								t0 <<= 3
								a2 += t0
								a0 = mem64[a2]
								a1 = mem64[a2 + 8]
								a2 = t1
								invoke _eval_binop
								vtop -= 1
								addr_stack @a3, frame.val_stk
								t0 = vtop
								t0 -= 1
								addr_stack @t1, frame.unit_stk
								mem8[t1 + t0] = r1
								t0 <<= 3
								mem64[a3 + t0] = r0
								a2 = mem64[stack + frame.base_ot]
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
						when '*', '/', '%' then
							t0 += 1
							mem64[cur + EvalCur.pos] = t0
							mem64[stack + frame.cur_op] = t1
							a2 = mem64[stack + frame.base_ot]
							while otop >u a2 do
								addr_stack @a0, frame.op_stk
								t0 = otop
								t0 -= 1
								t1 = mem8[a0 + t0]
								match t1
									when '*', '/', '%' then
										otop -= 1
										if vtop <u 2 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.err_s] = t0
											break
										end
										addr_stack @a0, frame.unit_stk
										t0 = vtop
										t0 -= 2
										a0 += t0
										a3 = mem8[a0 + 0]
										a4 = mem8[a0 + 1]
										addr_stack @a2, frame.val_stk
										t0 <<= 3
										a2 += t0
										a0 = mem64[a2]
										a1 = mem64[a2 + 8]
										a2 = t1
										invoke _eval_binop
										vtop -= 1
										addr_stack @a3, frame.val_stk
										t0 = vtop
										t0 -= 1
										addr_stack @t1, frame.unit_stk
										mem8[t1 + t0] = r1
										t0 <<= 3
										mem64[a3 + t0] = r0
									else
										break
								end
								a2 = mem64[stack + frame.base_ot]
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
					// End of current expression (or current macro body)
					t1 = mem64[stack + frame.mdepth]
					if t1 == 0 then
						break
					end
					// Finish macro body: drain operators down to base_ot & pop macro frame!
					a2 = mem64[stack + frame.base_pd]
					if pdepth ~= a2 then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.err_s] = t0
						break
					end
					a2 = mem64[stack + frame.base_ot]
					while otop >u a2 do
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
						elseif t1 >=u 0x80 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.err_s] = t0
							break
						elseif vtop <u 2 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.err_s] = t0
							break
						end
						addr_stack @a0, frame.unit_stk
						t0 = vtop
						t0 -= 2
						a0 += t0
						a3 = mem8[a0 + 0]
						a4 = mem8[a0 + 1]
						addr_stack @a2, frame.val_stk
						t0 <<= 3
						a2 += t0
						a0 = mem64[a2]
						a1 = mem64[a2 + 8]
						a2 = t1
						invoke _eval_binop
						vtop -= 1
						addr_stack @a3, frame.val_stk
						t0 = vtop
						t0 -= 1
						addr_stack @t1, frame.unit_stk
						mem8[t1 + t0] = r1
						t0 <<= 3
						mem64[a3 + t0] = r0
						a2 = mem64[stack + frame.base_ot]
					end
					t0 = mem64[stack + frame.err_s]
					if t0 ~= 0 then
						break
					end
					a2 = mem64[stack + frame.base_vt]
					a2 += 1
					if vtop ~= a2 then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.err_s] = t0
						break
					end

					// Pop macro frame, restore vars & outer cursor, apply neg if set
					t0 = mem64[stack + frame.mdepth]
					t0 -= 1
					mem64[stack + frame.mdepth] = t0
					a1 = EVAL_MACRO_FRAME_SZ
					t0 *= a1
					a0 = mem64[sess + EvalSession.macros_ptr]
					a0 += MACRO_EXPR_FRAMES_OFF
					a0 += t0
					mem64[stack + frame.res_uk] = a0
					a1 = mem64[a0 + 56]             // mac_p
					a2 = a0
					a2 += 64                        // save_buf
					a0 = sess
					invoke _eval_restore_params

					a0 = mem64[stack + frame.res_uk]
					t1 = mem64[a0 + 48]             // saved_neg
					if t1 ~= 0 then
						addr_stack @a1, frame.val_stk
						t0 = vtop
						t0 -= 1
						t0 <<= 3
						a0 = mem64[a1 + t0]
						invoke fm.neg
						addr_stack @a1, frame.val_stk
						t0 = vtop
						t0 -= 1
						t0 <<= 3
						mem64[a1 + t0] = r0
					end

					a0 = mem64[stack + frame.res_uk]
					t1 = mem64[a0 + 0]
					mem64[cur + EvalCur.src] = t1
					t1 = mem64[a0 + 8]
					mem64[cur + EvalCur.len] = t1
					t1 = mem64[a0 + 16]
					mem64[cur + EvalCur.pos] = t1
					t1 = mem64[a0 + 24]
					mem64[stack + frame.base_pd] = t1
					t1 = mem64[a0 + 32]
					mem64[stack + frame.base_ot] = t1
					t1 = mem64[a0 + 40]
					mem64[stack + frame.base_vt] = t1

					t0 = 1
					mem64[stack + frame.skip_atom] = t0
				end
			until cur == 0

			// Unwind any open macro frames on error so sess.vars and cur are ALWAYS clean!
			t0 = mem64[stack + frame.mdepth]
			while t0 >u 0 do
				t0 -= 1
				mem64[stack + frame.mdepth] = t0
				a1 = EVAL_MACRO_FRAME_SZ
				t0 *= a1
				a0 = mem64[sess + EvalSession.macros_ptr]
				a0 += MACRO_EXPR_FRAMES_OFF
				a0 += t0
				mem64[stack + frame.res_uk] = a0
				a1 = mem64[a0 + 56]
				a2 = a0
				a2 += 64
				a0 = sess
				invoke _eval_restore_params
				a0 = mem64[stack + frame.res_uk]
				t1 = mem64[a0 + 0]
				mem64[cur + EvalCur.src] = t1
				t1 = mem64[a0 + 8]
				mem64[cur + EvalCur.len] = t1
				t1 = mem64[a0 + 16]
				mem64[cur + EvalCur.pos] = t1
				t0 = mem64[stack + frame.mdepth]
			end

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
						elseif t1 >=u 0x80 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.err_s] = t0
							break
						elseif vtop <u 2 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.err_s] = t0
							break
						end
						addr_stack @a0, frame.unit_stk
						t0 = vtop
						t0 -= 2
						a0 += t0
						a3 = mem8[a0 + 0]
						a4 = mem8[a0 + 1]
						addr_stack @a2, frame.val_stk
						t0 <<= 3
						a2 += t0
						a0 = mem64[a2]
						a1 = mem64[a2 + 8]
						a2 = t1
						invoke _eval_binop
						vtop -= 1
						addr_stack @a3, frame.val_stk
						t0 = vtop
						t0 -= 1
						addr_stack @t1, frame.unit_stk
						mem8[t1 + t0] = r1
						t0 <<= 3
						mem64[a3 + t0] = r0
					end
				end
			end

			t0 = mem64[stack + frame.err_s]
			if t0 == 0 then
				if vtop == 1 then
					addr_stack @a0, frame.val_stk
					r0 = mem64[a0]
					addr_stack @a1, frame.unit_stk
					r1 = mem8[a1]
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

// _eval_expr_dimless(arg0=*EvalSession, arg1=*EvalCur) -> (ret0=f64_bits, ret1=REGI_OK / error)
// Evaluates a dimensionless numeric expression (bare numbers are already unscaled).
align 4
_eval_expr_dimless:
	do
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, align 16
			invoke _eval_expr
			if r1 >=s 0 then
				r1 = abi0.REGI_OK
			end
		end
		ret
	end

// _eval_expr_len(arg0=*EvalSession, arg1=*EvalCur) -> (ret0=f64_meters, ret1=REGI_OK / error)
// Evaluates a length expression: scales UNIT_NONE by sess.unit_scale; leaves UNIT_LEN (meters) as-is.
align 4
_eval_expr_len:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, abi.s0, align 16
			let sess @ abi.s0
			sess = a0
			invoke _eval_expr
			if r1 >=s 0 then
				if r1 == UNIT_NONE then
					a0 := r0
					a1 = mem64[sess + EvalSession.unit_scale]
					invoke fm.mul
				end
				r1 = abi0.REGI_OK
			end
		end
		ret
	end

// _eval_expr_deg(arg0=*EvalSession, arg1=*EvalCur) -> (ret0=f64_degrees, ret1=REGI_OK / error)
// Evaluates an angle expression in degrees: converts UNIT_ANGLE (radians) by 180/pi; leaves UNIT_NONE as degrees.
align 4
_eval_expr_deg:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, align 16
			invoke _eval_expr
			if r1 >=s 0 then
				if r1 == UNIT_ANGLE then
					a0 := r0
					movi @a1, F64_RAD_TO_DEG
					invoke fm.mul
				end
				r1 = abi0.REGI_OK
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

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tmp_rev: u8[128], idx: u64), align 16
			let sess @ abi.s0, tx @ abi.s1, nptr @ abi.s2, nlen @ abi.s3, found @ abi.s4
			sess = a0
			tx = a1
			nptr = a2
			nlen = a3
			found = 0

			// 1. Check transaction-local meshes (_tmp, etc.)
			t0 = 0
			mem64[stack + frame.idx] = t0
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
						t0 = mem64[stack + frame.idx]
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
				t0 = mem64[stack + frame.idx]
				t0 += 1
				mem64[stack + frame.idx] = t0
				t1 = mem32[sess + EvalSession.local_count]
			end

			// 2. Check open StoreTx working trie
			if found == 0 then
				addr_stack @a0, frame.tmp_rev
				t0 = mem64[tx + store.StoreTx.work_root_trie]
				mem64[a0 + abi0.Revision.root_trie_ptr] = t0
				a1 = nptr
				a2 = nlen
				invoke store.find_by_name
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

			match kind
				when 0 then
					// torus(R=v0, r=v1)
					t0 = tv.FieldOpKind.PRIM_TORUS
					mem16[opp + tv.FieldOp.opcode] = t0
					a0 = mem64[stack + frame.v0]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 0] = r0:32
					a0 = mem64[stack + frame.v1]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 4] = r0:32
					t0 = 1
					mem32[dfp + tv.DistanceField.op_count] = t0:32
					a0 = mem64[stack + frame.v0]
					a1 = mem64[stack + frame.v1]
					invoke fm.add
					mem64[stack + frame.ext] = r0
				when 1 then
					// ellipsoid(rx=v0, ry=v1, rz=v2)
					t0 = tv.FieldOpKind.PRIM_ELLIPSOID
					mem16[opp + tv.FieldOp.opcode] = t0
					a0 = mem64[stack + frame.v0]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 0] = r0:32
					a0 = mem64[stack + frame.v1]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 4] = r0:32
					a0 = mem64[stack + frame.v2]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 8] = r0:32
					t0 = 1
					mem32[dfp + tv.DistanceField.op_count] = t0:32
					a0 = mem64[stack + frame.v0]
					a1 = mem64[stack + frame.v1]
					invoke fm.max
					a0 := r0
					a1 = mem64[stack + frame.v2]
					invoke fm.max
					mem64[stack + frame.ext] = r0
				when 2 then
					// helix(R=v0, pitch=v1, turns=v2, tube=0.22*R)
					t0 = tv.FieldOpKind.PRIM_HELIX
					mem16[opp + tv.FieldOp.opcode] = t0
					a0 = mem64[stack + frame.v0]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 0] = r0:32
					a0 = mem64[stack + frame.v1]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 4] = r0:32
					a0 = mem64[stack + frame.v2]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 8] = r0:32
					a0 = mem64[stack + frame.v0]
					movi @a1, 0x3FCC28F5C28F5C29    // 0.22
					invoke fm.mul
					a0 := r0
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 12] = r0:32
					t0 = 1
					mem32[dfp + tv.DistanceField.op_count] = t0:32
					a0 = mem64[stack + frame.v1]
					a1 = mem64[stack + frame.v2]
					invoke fm.mul
					a0 := r0
					a1 = mem64[stack + frame.v0]
					invoke fm.add
					a0 := r0
					a1 = mem64[stack + frame.v0]
					invoke fm.max
					mem64[stack + frame.ext] = r0
				when 3 then
					// sdf_blend(R=v0, r=v1, k=v2): Torus(R, r) smooth-unioned with Sphere(0.75*R)
					t0 = tv.FieldOpKind.PRIM_TORUS
					mem16[opp + 0 + tv.FieldOp.opcode] = t0
					a0 = mem64[stack + frame.v0]
					invoke fm.to_f32
					mem32[opp + 0 + tv.FieldOp.p + 0] = r0:32
					a0 = mem64[stack + frame.v1]
					invoke fm.to_f32
					mem32[opp + 0 + tv.FieldOp.p + 4] = r0:32

					t0 = tv.FieldOpKind.PRIM_SPHERE
					mem16[opp + 64 + tv.FieldOp.opcode] = t0
					a0 = mem64[stack + frame.v0]
					movi @a1, 0x3FE999999999999A    // 0.80
					invoke fm.mul
					a0 := r0
					invoke fm.to_f32
					mem32[opp + 64 + tv.FieldOp.p + 0] = r0:32

					t0 = tv.FieldOpKind.BOOL_UNION
					mem16[opp + 128 + tv.FieldOp.opcode] = t0
					t0 = tv.BlendKind.SMOOTH << 4
					mem16[opp + 128 + tv.FieldOp.flags] = t0
					a0 = mem64[stack + frame.v2]
					invoke fm.to_f32
					mem32[opp + 128 + tv.FieldOp.geo_blend_k] = r0:32

					t0 = 3
					mem32[dfp + tv.DistanceField.op_count] = t0:32
					a0 = mem64[stack + frame.v0]
					a1 = mem64[stack + frame.v1]
					invoke fm.add
					mem64[stack + frame.ext] = r0
				when 4, 5 then
					// kind == 4: qef_box(w, d, h) (QEF Dual Contouring); kind == 5: sdf.box(w, d, h) (Surface Nets)
					t0 = tv.FieldOpKind.PRIM_BOX
					mem16[opp + tv.FieldOp.opcode] = t0
					a0 = mem64[stack + frame.v0]
					movi @a1, 0x3FE0000000000000    // 0.5
					invoke fm.mul
					mem64[stack + frame.ext] = r0
					a0 := r0
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 0] = r0:32
					a0 = mem64[stack + frame.v1]
					movi @a1, 0x3FE0000000000000
					invoke fm.mul
					a0 := r0
					a1 = mem64[stack + frame.ext]
					invoke fm.max
					mem64[stack + frame.ext] = r0
					a0 = mem64[stack + frame.v1]
					movi @a1, 0x3FE0000000000000
					invoke fm.mul
					a0 := r0
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 4] = r0:32
					a0 = mem64[stack + frame.v2]
					movi @a1, 0x3FE0000000000000
					invoke fm.mul
					a0 := r0
					a1 = mem64[stack + frame.ext]
					invoke fm.max
					mem64[stack + frame.ext] = r0
					a0 = mem64[stack + frame.v2]
					movi @a1, 0x3FE0000000000000
					invoke fm.mul
					a0 := r0
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 8] = r0:32
					t0 = 1
					mem32[dfp + tv.DistanceField.op_count] = t0:32
				when 6 then
					// sdf.sphere(r=v0)
					t0 = tv.FieldOpKind.PRIM_SPHERE
					mem16[opp + tv.FieldOp.opcode] = t0
					a0 = mem64[stack + frame.v0]
					mem64[stack + frame.ext] = a0
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 0] = r0:32
					t0 = 1
					mem32[dfp + tv.DistanceField.op_count] = t0:32
				when 7 then
					// sdf.cyl(r=v0, h=v1)
					t0 = tv.FieldOpKind.PRIM_CYL
					mem16[opp + tv.FieldOp.opcode] = t0
					a0 = mem64[stack + frame.v0]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 0] = r0:32
					a0 = mem64[stack + frame.v1]
					movi @a1, 0x3FE0000000000000    // 0.5
					invoke fm.mul
					mem64[stack + frame.ext] = r0
					a0 := r0
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 4] = r0:32
					a0 = mem64[stack + frame.ext]
					a1 = mem64[stack + frame.v0]
					invoke fm.max
					mem64[stack + frame.ext] = r0
					t0 = 1
					mem32[dfp + tv.DistanceField.op_count] = t0:32
				when 8 then
					// sdf.cone(r0=v0, r1=v1, h=v2): PRIM_CONE expects p[0]=h, p[1]=r0, p[2]=r1
					t0 = tv.FieldOpKind.PRIM_CONE
					mem16[opp + tv.FieldOp.opcode] = t0
					a0 = mem64[stack + frame.v2]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 0] = r0:32
					a0 = mem64[stack + frame.v0]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 4] = r0:32
					a0 = mem64[stack + frame.v1]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 8] = r0:32
					a0 = mem64[stack + frame.v2]
					movi @a1, 0x3FE0000000000000
					invoke fm.mul
					a0 := r0
					a1 = mem64[stack + frame.v0]
					invoke fm.max
					a0 := r0
					a1 = mem64[stack + frame.v1]
					invoke fm.max
					mem64[stack + frame.ext] = r0
					t0 = 1
					mem32[dfp + tv.DistanceField.op_count] = t0:32
				else
					// kind == 9: sdf.capsule(r=v0, h=v1): A=(0,0,-h/2), B=(0,0,+h/2), r=p[6]
					t0 = tv.FieldOpKind.PRIM_CAPSULE
					mem16[opp + tv.FieldOp.opcode] = t0
					a0 = mem64[stack + frame.v1]
					movi @a1, 0x3FE0000000000000
					invoke fm.mul
					mem64[stack + frame.ext] = r0       // hh
					a0 := r0
					invoke fm.neg
					a0 := r0
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 8] = r0:32   // A.z = -hh
					a0 = mem64[stack + frame.ext]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 20] = r0:32  // B.z = +hh
					a0 = mem64[stack + frame.v0]
					invoke fm.to_f32
					mem32[opp + tv.FieldOp.p + 24] = r0:32  // r
					a0 = mem64[stack + frame.ext]
					a1 = mem64[stack + frame.v0]
					invoke fm.add
					mem64[stack + frame.ext] = r0
					t0 = 1
					mem32[dfp + tv.DistanceField.op_count] = t0:32
			end

			// Populate conservative bbox [-ext, +ext]^3 and adaptive pitch = ext / 9.0
			a0 = mem64[stack + frame.ext]
			invoke fm.to_f32
			mem32[dfp + tv.DistanceField.bbox_max + 0] = r0:32
			mem32[dfp + tv.DistanceField.bbox_max + 4] = r0:32
			mem32[dfp + tv.DistanceField.bbox_max + 8] = r0:32
			a0 = mem64[stack + frame.ext]
			invoke fm.neg
			a0 := r0
			invoke fm.to_f32
			mem32[dfp + tv.DistanceField.bbox_min + 0] = r0:32
			mem32[dfp + tv.DistanceField.bbox_min + 4] = r0:32
			mem32[dfp + tv.DistanceField.bbox_min + 8] = r0:32

			a0 = mem64[stack + frame.ext]
			movi @a1, 0x4022000000000000        // 9.0
			invoke fm.div
			mem64[stack + frame.pitch] = r0

			// For helix (kind == 2), use tight asymmetric bbox [-(R+rt), +(R+rt)]^2 x [-rt, pitch*turns+rt]
			// and ensure grid pitch resolves the tube radius cleanly (<= 0.55 * rt).
			if kind == 2 then
				a0 = mem64[stack + frame.v0]
				movi @a1, 0x3FCC28F5C28F5C29    // 0.22 -> rt = 0.22 * R
				invoke fm.mul
				mem64[stack + frame.ext] = r0   // reuse ext for rt

				// xy_max = R + rt
				a0 = mem64[stack + frame.v0]
				a1 = mem64[stack + frame.ext]
				invoke fm.add
				a0 := r0
				invoke fm.to_f32
				mem32[dfp + tv.DistanceField.bbox_max + 0] = r0:32
				mem32[dfp + tv.DistanceField.bbox_max + 4] = r0:32
				a0 = mem64[stack + frame.v0]
				a1 = mem64[stack + frame.ext]
				invoke fm.add
				a0 := r0
				invoke fm.neg
				a0 := r0
				invoke fm.to_f32
				mem32[dfp + tv.DistanceField.bbox_min + 0] = r0:32
				mem32[dfp + tv.DistanceField.bbox_min + 4] = r0:32

				// z_min = -rt, z_max = pitch*turns + rt
				a0 = mem64[stack + frame.ext]
				invoke fm.neg
				a0 := r0
				invoke fm.to_f32
				mem32[dfp + tv.DistanceField.bbox_min + 8] = r0:32
				a0 = mem64[stack + frame.v1]
				a1 = mem64[stack + frame.v2]
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.ext]
				invoke fm.add
				a0 := r0
				invoke fm.to_f32
				mem32[dfp + tv.DistanceField.bbox_max + 8] = r0:32

				// grid_pitch = min(pitch, 0.55 * rt)
				a0 = mem64[stack + frame.ext]
				movi @a1, 0x3FE199999999999A    // 0.55
				invoke fm.mul
				a0 := r0
				a1 = mem64[stack + frame.pitch]
				invoke fm.min
				mem64[stack + frame.pitch] = r0
			end

			// W^X tape verification gate!
			a0 = opp
			a1 = mem32[dfp + tv.DistanceField.op_count]
			a2 = 0
			a3 = 0
			invoke tv.verify_field
			if r1 ~= abi0.REGI_OK then
				r0 = r1
			else
				a0 = mp
				movi @a1, 8192
				movi @a2, 16384
				invoke em.init
				if r0 == 0 then
					a0 = dfp
					a1 = mp
					a2 = mem64[stack + frame.pitch]
					a3 = 1
					if kind == 4 then
						invoke tm.extract_qef
					else
						invoke sdf.to_mesh_surface_nets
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
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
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
				invoke _eval_expr_len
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
					invoke em.init
					if r0 ~= 0 then
						matched = r0
					else
						a0 = mp
						addr_stack @a1, frame.tmp_m
						a2 = mem64[stack + frame.v0]
						a3 = 1
						invoke tm.remesh_qef
						if r0 ~= 0 then
							matched = r0
							addr_stack @a0, frame.tmp_m
							invoke em.free
						else
							a0 = mp
							invoke em.free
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
					invoke _eval_expr_len
					if r1 ~= 0 then
						matched = r1
					else
						mem64[stack + frame.v0] = r0
						a1 = mem32[mp + abi0.EditMesh.vert_count]
						movi @t0, 4096
						if a1 <u t0 then
							a1 = t0
						end
						a2 = mem32[mp + abi0.EditMesh.tri_count]
						movi @t0, 8192
						if a2 <u t0 then
							a2 = t0
						end
						addr_stack @a0, frame.tmp_m
						invoke em.init
						if r0 ~= 0 then
							matched = r0
						else
							a0 = mp
							addr_stack @a1, frame.tmp_m
							a2 = mem64[stack + frame.v0]
							invoke rm.decimate_qem
							if r0 ~= 0 then
								matched = r0
								addr_stack @a0, frame.tmp_m
								invoke em.free
							else
								a0 = mp
								invoke em.free
								a0 = mp
								addr_stack @a1, frame.tmp_m
								a2 = abi0.EditMesh.SIZE
								invoke mem.copy
								matched = 0
							end
						end
					end
				else
					// 3. uv_unwrap() -> Watertight Per-Corner 6-Chart Box Unwrap (MESH_FLAG_CORNER_UV: zero seam tearing + WT=ok!)
					a0 = mem64[stack + frame.kw_p]
					a1 = mem64[stack + frame.kw_l]
					addr @a2, s_kw_uv_unwrap
					a3 = 9
					invoke _span_eq_lit
					if r0 ~= 0 then
						t0 = mem32[mp + abi0.EditMesh.vert_count]
						t1 = mem32[mp + abi0.EditMesh.tri_count]
						if t0 == 0 then
							matched = abi0.REGI_ERR_INVAL
						elseif t1 == 0 then
							matched = abi0.REGI_ERR_INVAL
						else
							// Allocate temporary UvCorner[3 * tc] buffer (56 B each)
							a0 = t1
							a1 = 3
							a0 *= a1
							mem64[stack + frame.v0] = a0        // ncorners = 3 * tc
							a1 = uv.UvCorner.SIZE
							a0 *= a1
							a0 += 4095
							movi @a1, 0xFFFFFFFFFFFFF000
							a0 &= a1
							mem64[stack + frame.buf_sz] = a0
							invoke vm.alloc_rw
							if r0 == 0 then
								matched = abi0.REGI_ERR_OOM
							else
								mem64[stack + frame.buf_p] = r0
								a1 := r0
								a0 = mp
								movi @a2, 0x3F947AE147AE147B    // 0.02 pad
								invoke uv.smart_box_unwrap
								a0 = mp
								a1 = mem64[stack + frame.buf_p]
								invoke uv.compute_mikktspace

								// Allocate single-mmap MeshExtra (288 B) + ncorners*4 uv_u + ncorners*4 uv_v
								a0 = mem64[stack + frame.v0]
								a0 <<= 3
								a0 += 288
								a0 += 4095
								movi @a1, 0xFFFFFFFFFFFFF000
								a0 &= a1
								mem64[stack + frame.ex_sz] = a0
								invoke vm.alloc_rw
								if r0 == 0 then
									matched = abi0.REGI_ERR_OOM
								else
									mem64[stack + frame.ex_p] = r0
									t0 = r0
									t0 += 288
									mem64[r0 + abi0.MeshExtra.uv_u] = t0
									t1 = mem64[stack + frame.v0]
									mem32[r0 + abi0.MeshExtra.vert_count] = t1:32
									t1 <<= 2
									t0 += t1
									mem64[r0 + abi0.MeshExtra.uv_v] = t0
									mem64[r0 + abi0.MeshExtra.skin_map_p] = r0
									t0 = mem64[stack + frame.ex_sz]
									mem64[r0 + abi0.MeshExtra.skin_map_size] = t0
									t0 = -1
									mem32[r0 + abi0.MeshExtra.attach_bone_idx] = t0:32

									// Copy all 3*tc per-corner (u, v) cleanly to f32 without splitting geometry vertices!
									t0 = 0
									mem64[stack + frame.uv_i] = t0
									t1 = mem64[stack + frame.v0]
									while t0 <u t1 do
										a2 = t0
										a1 = uv.UvCorner.SIZE
										a2 *= a1
										a1 = mem64[stack + frame.buf_p]
										a1 += a2
										a0 = mem64[a1 + uv.UvCorner.u]
										invoke fm.to_f32
										a2 = mem64[stack + frame.uv_i]
										a2 <<= 2
										a1 = mem64[stack + frame.ex_p]
										a1 = mem64[a1 + abi0.MeshExtra.uv_u]
										mem32[a1 + a2] = r0:32

										a2 = mem64[stack + frame.uv_i]
										a1 = uv.UvCorner.SIZE
										a2 *= a1
										a1 = mem64[stack + frame.buf_p]
										a1 += a2
										a0 = mem64[a1 + uv.UvCorner.v]
										invoke fm.to_f32
										a2 = mem64[stack + frame.uv_i]
										a2 <<= 2
										a1 = mem64[stack + frame.ex_p]
										a1 = mem64[a1 + abi0.MeshExtra.uv_v]
										mem32[a1 + a2] = r0:32

										t0 = mem64[stack + frame.uv_i]
										t0 += 1
										mem64[stack + frame.uv_i] = t0
										t1 = mem64[stack + frame.v0]
									end

									// Free previous unshared, unborrowed, uncommitted MeshExtra before overwriting name_off
									t0 = mem32[mp + abi0.EditMesh.flags]
									t1 = t0
									t1 &= abi0.MESH_FLAG_HAS_EXTRA
									if t1 ~= 0 then
										t1 = t0
										t1 &= (abi0.MESH_FLAG_BORROWED_EXTRA | abi0.MESH_FLAG_COMMITTED)
										if t1 == 0 then
											a3 = mem64[mp + abi0.EditMesh.name_off]
											if a3 ~= 0 then
												a0 = mem64[sess + EvalSession.alloc_ptr]
												if a0 ~= 0 then
													t1 = mem32[sess + EvalSession.alloc_count]
													t0 = 0
													while t0 <u t1 do
														a1 = t0
														a1 <<= 3
														a1 = mem64[a0 + a1]
														if a1 ~= 0 then
															if a1 ~= mp then
																a2 = mem32[a1 + abi0.EditMesh.flags]
																a2 &= abi0.MESH_FLAG_HAS_EXTRA
																if a2 ~= 0 then
																	a2 = mem64[a1 + abi0.EditMesh.name_off]
																	if a2 == a3 then
																		a3 = 0
																		break
																	end
																end
															end
														end
														t0 += 1
													end
												end
												if a3 ~= 0 then
													a0 = a3
													invoke _eval_free_extra
												end
											end
										end
									end

									a0 = mem64[stack + frame.ex_p]
									mem64[mp + abi0.EditMesh.name_off] = a0
									t0 = mem32[mp + abi0.EditMesh.flags]
									t0 |= abi0.MESH_FLAG_HAS_EXTRA
									t0 |= abi0.MESH_FLAG_CORNER_UV
									movi @t1, 0xFFFFFFF7        // clear MESH_FLAG_BORROWED_EXTRA
									t0 &= t1
									mem32[mp + abi0.EditMesh.flags] = t0:32
									matched = 0
								end
								a0 = mem64[stack + frame.buf_p]
								a1 = mem64[stack + frame.buf_sz]
								invoke vm.free
							end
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
							t0 = sc.Brush.DRAW
							mem64[stack + frame.brush] = t0
						else
							a0 = mem64[stack + frame.kw_p]
							a1 = mem64[stack + frame.kw_l]
							addr @a2, s_kw_smooth
							a3 = 6
							invoke _span_eq_lit
							if r0 ~= 0 then
								t0 = sc.Brush.SMOOTH
								mem64[stack + frame.brush] = t0
							else
								a0 = mem64[stack + frame.kw_p]
								a1 = mem64[stack + frame.kw_l]
								addr @a2, s_kw_flatten
								a3 = 7
								invoke _span_eq_lit
								if r0 ~= 0 then
									t0 = sc.Brush.FLATTEN
									mem64[stack + frame.brush] = t0
								else
									a0 = mem64[stack + frame.kw_p]
									a1 = mem64[stack + frame.kw_l]
									addr @a2, s_kw_pinch
									a3 = 5
									invoke _span_eq_lit
									if r0 ~= 0 then
										t0 = sc.Brush.PINCH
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
							invoke _eval_expr_len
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
								invoke _eval_expr_len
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
									invoke _eval_expr_len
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
										invoke _eval_expr_len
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
											invoke _eval_expr_dimless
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
												invoke sc.apply_dab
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
								invoke _eval_expr_len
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
									invoke _eval_expr_len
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
										invoke _eval_expr_len
										if r1 ~= 0 then
											matched = r1
										else
											mem64[stack + frame.v2] = r0
											a4 = r0
											a0 = mp
											a1 = 0
											a2 = mem64[stack + frame.v0]
											a3 = mem64[stack + frame.v1]
											a5 = sess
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
									invoke _eval_expr_deg
									if r1 ~= 0 then
										matched = r1
									else
										a2 = r0
										a0 = mp
										a1 = 1
										a3 = 0
										a4 = 0
										a5 = sess
										invoke _eval_m6_rig_op
										matched = r0
									end
								else
									// 6. PNG or TEX1 texture binding: | texture("file.texture")
									a0 = mem64[stack + frame.kw_p]
									a1 = mem64[stack + frame.kw_l]
									addr @a2, s_kw_texture
									a3 = 7
									invoke _span_eq_lit
									if r0 == 0 then
										a0 = mem64[stack + frame.kw_p]
										a1 = mem64[stack + frame.kw_l]
										addr @a2, s_kw_tex
										a3 = 3
										invoke _span_eq_lit
									end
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
													// Optional 2nd argument: material slot index (0..3), e.g. | texture("eyemouth.png", 1)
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
															invoke _eval_expr_dimless
															if r1 ~= 0 then
																matched = r1
															else
																a0 := r0
																invoke fm.to_i64_trunc
																mem64[stack + frame.v2] = r0
															end
														end
													end
													if matched == 1 then
														a0 = mem64[curp + EvalCur.src]
														t0 = mem64[stack + frame.v0]
														a0 += t0
														a1 = mem64[stack + frame.v1]
														addr @a2, texture_suffixes
														invoke match_suffix
														if r0 == 0 then
															matched = abi0.REGI_ERR_PARSE
														else
															movi @a0, sys.AT_FDCWD
															a1 = mem64[curp + EvalCur.src]
															t0 = mem64[stack + frame.v0]
															a1 += t0
															a2 = mem64[stack + frame.v1]
															a3 = mp
															a4 = mem64[stack + frame.v2]
															invoke iglb.load_png_texture_slot_jailed
															matched = r0
														end
													end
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
														invoke _eval_expr_dimless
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
															invoke aglb.apply_anim_jailed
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
															invoke aglb.bind_anim_retarget_jailed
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
													invoke _eval_expr_dimless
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
																invoke _eval_expr_len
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
			invoke fm.cmp_le
			if r0 ~= 0 then
				a0 = mp
				addr_stack @a1, frame.inv
				invoke cad_ops.fast_compute_invariants
				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
				invoke fm.abs
				rad = r0
				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
				invoke fm.abs
				a0 := r0
				a1 = rad
				invoke fm.max
				rad = r0
				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
				invoke fm.abs
				a0 := r0
				a1 = rad
				invoke fm.max
				rad = r0
				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
				invoke fm.abs
				a0 := r0
				a1 = rad
				invoke fm.max
				a0 := r0
				movi @a1, 0x3FF8000000000000    // 1.5
				invoke fm.mul
				a0 := r0
				movi @a1, fm.F64_ONE
				invoke fm.max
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
				invoke drw.fx_swirl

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
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96], rest_m: u8[96], bones: u8[528], h0: u8[24], h1: u8[24], h2: u8[24], tv: u8[24], axv: u8[24], v0: u64, v1: u64, v2: u64, sess_p: u64, use_meta: u64, sv_p: u64, sv_sz: u64), align 16
			let mp @ abi.s0, kind @ abi.s1, bnp @ abi.s2, bcnt @ abi.s3
			mp = a0
			kind = a1
			mem64[stack + frame.v0] = a2
			mem64[stack + frame.v1] = a3
			mem64[stack + frame.v2] = a4
			mem64[stack + frame.sess_p] = a5
			t0 = 0
			mem64[stack + frame.use_meta] = t0

			// If persistent rig.bone(...) bones (>= 2) exist in EvalSceneMeta, use them directly!
			bnp = 0
			bcnt = 2
			if a5 ~= 0 then
				a0 = a5
				invoke get_scene_meta
				if r0 ~= 0 then
					t0 = mem32[r0 + EvalSceneMeta.bone_count]
					if t0 >=u 2 then
						bnp = r0
						bnp += EvalSceneMeta.bones
						bcnt = t0
						t0 = 1
						mem64[stack + frame.use_meta] = t0
					end
				end
			end

			if bnp == 0 then
				a0 = mp
				addr_stack @a1, frame.inv
				invoke cad_ops.fast_compute_invariants

				// cx = (min_x + max_x)/2, cy = (min_y + max_y)/2, z0 = min_z, z1 = (min_z+max_z)/2, z2 = max_z
				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
				a1 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
				invoke fm.add
				a0 := r0
				movi @a1, 0x3FE0000000000000
				invoke fm.mul
				addr_stack @t0, frame.h0
				mem64[t0 + 0] = r0
				addr_stack @t0, frame.h1
				mem64[t0 + 0] = r0
				addr_stack @t0, frame.h2
				mem64[t0 + 0] = r0

				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
				a1 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
				invoke fm.add
				a0 := r0
				movi @a1, 0x3FE0000000000000
				invoke fm.mul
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
				invoke fm.add
				a0 := r0
				movi @a1, 0x3FE0000000000000
				invoke fm.mul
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
			end

			// Clone rest mesh & allocate SkinVertex array
			addr_stack @a0, frame.rest_m
			a1 = mp
			invoke em.clone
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
				invoke vm.alloc_rw
				if r0 == 0 then
					addr_stack @a0, frame.rest_m
					invoke em.free
					r0 = abi0.REGI_ERR_OOM
				else
					mem64[stack + frame.sv_p] = r0
					a3 = r0
					addr_stack @a0, frame.rest_m
					a1 = bnp
					a2 = bcnt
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
						a1 = bcnt
						a2 = bcnt
						a2 -= 1
						addr_stack @a3, frame.tv
						a4 = 60
						invoke rig.armature_eval_ik_dls
					else
						// skin_twist(deg) around Z on tip bone
						a0 = mem64[stack + frame.v0]
						movi @a1, 0x3F91DF46A2529D39    // pi/180
						invoke fm.mul
						a1 = r0
						addr_stack @a0, frame.axv
						t0 = 0
						mem64[a0 + 0] = t0
						mem64[a0 + 8] = t0
						movi @t0, rig.F64_ONE
						mem64[a0 + 16] = t0
						a2 = bcnt
						a2 -= 1
						t0 = rig.Bone.SIZE
						a2 *= t0
						a2 += bnp
						a2 += rig.Bone.pose_rot
						invoke rig.quat_from_axis_angle
						a0 = bnp
						a1 = bcnt
						invoke rig.armature_eval_fk
					end

					// Sync auto-created 2-bone pose into EvalSceneMeta if bone_count == 0 so .bvh exports reflect real rig!
					t0 = mem64[stack + frame.use_meta]
					if t0 == 0 then
						a0 = mem64[stack + frame.sess_p]
						if a0 ~= 0 then
							invoke _eval_ensure_scene_meta
							if r0 ~= 0 then
								t1 = mem32[r0 + EvalSceneMeta.bone_count]
								if t1 == 0 then
									t0 = 2
									mem32[r0 + EvalSceneMeta.bone_count] = t0:32
									a0 := r0
									a0 += EvalSceneMeta.bones
									a1 = bnp
									movi @a2, 528       // 2 * rig.Bone.SIZE
									invoke mem.copy
								end
							end
						end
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
					invoke vm.free
					addr_stack @a0, frame.rest_m
					invoke em.free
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

			match kind
				when 0 then
					// stroke_ribbon(len=v0, amp=v1, rad=v2): 9-pt variable-pressure 3D wave Drawing stroke!
					a0 = mp
					movi @a1, 512
					movi @a2, 1024
					invoke em.init
					if r0 == 0 then
						addr_stack @a0, frame.pts
						movi @a1, 576
						invoke mem.zero
						addr_stack @a0, frame.stk
						a1 = 48
						invoke mem.zero

						a0 = mem64[stack + frame.v0]
						movi @a1, 0x3FE0000000000000        // 0.5
						invoke fm.mul
						mem64[stack + frame.half] = r0
						a0 = mem64[stack + frame.v0]
						movi @a1, 0x4020000000000000        // 8.0
						invoke fm.div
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
							invoke fm.from_i64
							a0 := r0
							a1 = mem64[stack + frame.step]
							invoke fm.mul
							a0 := r0
							a1 = mem64[stack + frame.half]
							invoke fm.sub
							mem64[ptr + drw.DrawPoint.x] = r0

							// y = 0.25 * len * sin(i * 0.785398)
							a0 = i
							invoke fm.from_i64
							a0 := r0
							movi @a1, 0x3FE921FB54442D18    // pi/4
							invoke fm.mul
							a0 := r0
							invoke fm.sin
							a0 := r0
							a1 = mem64[stack + frame.v1]
							invoke fm.mul
							mem64[ptr + drw.DrawPoint.y] = r0

							// pressure radius = (0.45 + 0.55 * sin(i * pi / 8)) * rad
							a0 = i
							invoke fm.from_i64
							a0 := r0
							movi @a1, 0x3FD921FB54442D18    // pi/8
							invoke fm.mul
							a0 := r0
							invoke fm.sin
							a0 := r0
							movi @a1, 0x3FE199999999999A    // 0.55
							invoke fm.mul
							a0 := r0
							movi @a1, 0x3FDCCCCCCCCCCCCD    // 0.45
							invoke fm.add
							a0 := r0
							a1 = mem64[stack + frame.v2]
							invoke fm.mul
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
						invoke drw.fx_wave

						addr_stack @a0, frame.stk
						a1 = mp
						invoke drw.stroke_to_mesh
					end
				when 1 then
					// stroke_loop(R=v0, rad=v1, wave=v2): 12-pt closed genus-1 Drawing loop!
					a0 = mp
					movi @a1, 512
					movi @a2, 1024
					invoke em.init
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
							invoke fm.from_i64
							a0 := r0
							movi @a1, 0x3FE0C152382D7365    // 2*pi/12 = pi/6
							invoke fm.mul
							mem64[stack + frame.ang] = r0
							a0 := r0
							invoke fm.cos
							a0 := r0
							a1 = mem64[stack + frame.v0]
							invoke fm.mul
							mem64[ptr + drw.DrawPoint.x] = r0

							a0 = mem64[stack + frame.ang]
							invoke fm.sin
							a0 := r0
							a1 = mem64[stack + frame.v0]
							invoke fm.mul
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
						invoke drw.fx_wave

						addr_stack @a0, frame.stk
						a1 = mp
						invoke drw.stroke_to_mesh
					end
				when 3 then
					// stroke_fill(radius=v0, thick=v1): 12-pt closed filled Drawing slab via drw.drawing_fill_to_mesh!
					a0 = mem64[stack + frame.v0]
					movi @a1, fm.F64_EPS
					invoke fm.cmp_le
					if r0 ~= 0 then
						movi @t0, 0x3FE0000000000000        // default radius = 0.5
						mem64[stack + frame.v0] = t0
					end
					a0 = mem64[stack + frame.v1]
					movi @a1, fm.F64_EPS
					invoke fm.cmp_le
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
						invoke fm.from_i64
						a0 := r0
						movi @a1, 0x3FE0C152382D7365        // pi/6
						invoke fm.mul
						mem64[stack + frame.ang] = r0
						a0 := r0
						invoke fm.cos
						a0 := r0
						a1 = mem64[stack + frame.v0]
						invoke fm.mul
						mem64[ptr + drw.DrawPoint.x] = r0

						a0 = mem64[stack + frame.ang]
						invoke fm.sin
						a0 := r0
						a1 = mem64[stack + frame.v0]
						invoke fm.mul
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
					invoke drw.fill_to_mesh
				else
					// kind == 2: cloth_drape(size=v0, sph_r=v1, steps=v2): 6x6 XPBD cloth dropped over sphere -> watertight slab!
					movi @a0, 8192                          // 36*80=2880 B particles + 60*32=1920 B constraints
					invoke vm.alloc_rw
					if r0 == 0 then
						r0 = abi0.REGI_ERR_OOM
					else
						mem64[stack + frame.buf_p] = r0

						// Initialize 6x6 grid of particles at z = sph_r + 0.18
						a0 = mem64[stack + frame.v0]
						movi @a1, 0x3FE0000000000000        // 0.5
						invoke fm.mul
						mem64[stack + frame.half] = r0
						a0 = mem64[stack + frame.v0]
						movi @a1, 0x4014000000000000        // 5.0 intervals
						invoke fm.div
						mem64[stack + frame.step] = r0

						a0 = mem64[stack + frame.v1]
						movi @a1, 0x3FC70A3D70A3D70A        // +0.18 above sphere top
						invoke fm.add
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
								invoke fm.from_i64
								a0 := r0
								a1 = mem64[stack + frame.step]
								invoke fm.mul
								a0 := r0
								a1 = mem64[stack + frame.half]
								invoke fm.sub
								mem64[stack + frame.p0] = r0

								a0 = mem64[stack + frame.iy]
								invoke fm.from_i64
								a0 := r0
								a1 = mem64[stack + frame.step]
								invoke fm.mul
								a0 := r0
								a1 = mem64[stack + frame.half]
								invoke fm.sub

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
						invoke fm.neg
						addr_stack @a1, frame.cpar
						mem64[a1 + cloth.ClothParams.floor_z] = r0
						t0 = mem64[stack + frame.v1]
						mem64[a1 + cloth.ClothParams.sph_r] = t0
						t0 = 6
						mem32[a1 + cloth.ClothParams.substeps] = t0:32
						t0 = 1
						mem32[a1 + cloth.ClothParams.use_sphere] = t0:32

						a0 = mem64[stack + frame.v2]
						invoke fm.to_i64_trunc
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
						invoke em.init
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
								invoke fm.add
								a3 = r0
								a0 = mp
								a1 = mem64[ptr + cloth.Particle.px]
								a2 = mem64[ptr + cloth.Particle.py]
								invoke em.add_vertex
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
								invoke fm.sub
								a3 = r0
								a0 = mp
								a1 = mem64[ptr + cloth.Particle.px]
								a2 = mem64[ptr + cloth.Particle.py]
								invoke em.add_vertex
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
									invoke em.add_triangle
									a0 = mp
									a1 = mem64[stack + frame.p0]
									a2 = mem64[stack + frame.p2]
									a3 = mem64[stack + frame.p3]
									a4 = 1
									invoke em.add_triangle

									// Bottom (-Z CW: p0+36, p2+36, p1+36 and p0+36, p3+36, p2+36)
									a0 = mp
									a1 = mem64[stack + frame.p0]
									a1 += 36
									a2 = mem64[stack + frame.p2]
									a2 += 36
									a3 = mem64[stack + frame.p1]
									a3 += 36
									a4 = 1
									invoke em.add_triangle
									a0 = mp
									a1 = mem64[stack + frame.p0]
									a1 += 36
									a2 = mem64[stack + frame.p3]
									a2 += 36
									a3 = mem64[stack + frame.p2]
									a3 += 36
									a4 = 1
									invoke em.add_triangle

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
								invoke em.add_triangle
								a0 = mp
								a1 = i
								a2 = i
								a2 += 37
								a3 = i
								a3 += 1
								a4 = 1
								invoke em.add_triangle

								// North edge (iy=5 -> base 30+i; outward +Y: top_i1, bot_i1, bot_i, top_i)
								a0 = mp
								a1 = i
								a1 += 31
								a2 = i
								a2 += 67
								a3 = i
								a3 += 66
								a4 = 1
								invoke em.add_triangle
								a0 = mp
								a1 = i
								a1 += 31
								a2 = i
								a2 += 66
								a3 = i
								a3 += 30
								a4 = 1
								invoke em.add_triangle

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
								invoke em.add_triangle
								a0 = mp
								a1 = ptr
								a1 += 6
								a2 = ptr
								a2 += 36
								a3 = ptr
								a4 = 1
								invoke em.add_triangle

								// East edge (ix=5, y: 6*i+5 -> 6*(i+1)+5; outward +X: top_c, bot_c, bot_n, top_n)
								ptr += 5
								a0 = mp
								a1 = ptr
								a2 = ptr
								a2 += 36
								a3 = ptr
								a3 += 42
								a4 = 1
								invoke em.add_triangle
								a0 = mp
								a1 = ptr
								a2 = ptr
								a2 += 42
								a3 = ptr
								a3 += 6
								a4 = 1
								invoke em.add_triangle

								i += 1
							end
							r0 = abi0.REGI_OK
						end

						mem64[stack + frame.p0] = r0
						a0 = mem64[stack + frame.buf_p]
						movi @a1, 8192
						invoke vm.free
						r0 = mem64[stack + frame.p0]
					end
			end
		end
		ret
	end

// ---- Primitive Classification & Named-Argument Slot Resolution ----

// _classify_prim(arg0=kw_p, arg1=kw_l) -> ret0=prim_id (0..13) or -1 if unknown
// 0=box, 1=cyl, 2=cone, 3=sphere, 4=plane, 5=torus, 6=ellipsoid, 7=helix,
// 8=sdf_blend, 9=qef_box, 10=stroke_ribbon, 11=stroke_loop, 12=cloth_drape, 13=stroke_fill
align 4
_classify_prim:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, align 16
			let p @ abi.s0, l @ abi.s1
			p = a0
			l = a1

			addr @a2, s_kw_box
			a3 = 3
			invoke _span_eq_lit
			if r0 ~= 0 then
				r0 = 0
			else
				a0 = p
				a1 = l
				addr @a2, s_kw_cyl
				a3 = 3
				invoke _span_eq_lit
				if r0 ~= 0 then
					r0 = 1
				else
					a0 = p
					a1 = l
					addr @a2, s_kw_cone
					a3 = 4
					invoke _span_eq_lit
					if r0 ~= 0 then
						r0 = 2
					else
						a0 = p
						a1 = l
						addr @a2, s_kw_sphere
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 3
						else
							a0 = p
							a1 = l
							addr @a2, s_kw_plane
							a3 = 5
							invoke _span_eq_lit
							if r0 ~= 0 then
								r0 = 4
							else
								a0 = p
								a1 = l
								addr @a2, s_kw_torus
								a3 = 5
								invoke _span_eq_lit
								if r0 == 0 then
									a0 = p
									a1 = l
									addr @a2, s_kw_sdf_torus
									a3 = 9
									invoke _span_eq_lit
								end
								if r0 ~= 0 then
									r0 = 5
								else
									a0 = p
									a1 = l
									addr @a2, s_kw_ellipsoid
									a3 = 9
									invoke _span_eq_lit
									if r0 == 0 then
										a0 = p
										a1 = l
										addr @a2, s_kw_sdf_ellipsoid
										a3 = 13
										invoke _span_eq_lit
									end
									if r0 ~= 0 then
										r0 = 6
									else
										a0 = p
										a1 = l
										addr @a2, s_kw_helix
										a3 = 5
										invoke _span_eq_lit
										if r0 == 0 then
											a0 = p
											a1 = l
											addr @a2, s_kw_sdf_helix
											a3 = 9
											invoke _span_eq_lit
										end
										if r0 ~= 0 then
											r0 = 7
										else
											a0 = p
											a1 = l
											addr @a2, s_kw_sdf_blend
											a3 = 9
											invoke _span_eq_lit
											if r0 == 0 then
												a0 = p
												a1 = l
												addr @a2, s_kw_sdf_blend_dot
												a3 = 9
												invoke _span_eq_lit
											end
											if r0 ~= 0 then
												r0 = 8
											else
												a0 = p
												a1 = l
												addr @a2, s_kw_qef_box
												a3 = 7
												invoke _span_eq_lit
												if r0 ~= 0 then
													r0 = 9
												else
													a0 = p
													a1 = l
													addr @a2, s_kw_stroke_ribbon
													a3 = 13
													invoke _span_eq_lit
													if r0 == 0 then
														a0 = p
														a1 = l
														addr @a2, s_kw_drawing_ribbon
														a3 = 14
														invoke _span_eq_lit
													end
													if r0 ~= 0 then
														r0 = 10
													else
														a0 = p
														a1 = l
														addr @a2, s_kw_stroke_loop
														a3 = 11
														invoke _span_eq_lit
														if r0 == 0 then
															a0 = p
															a1 = l
															addr @a2, s_kw_drawing_loop
															a3 = 12
															invoke _span_eq_lit
														end
														if r0 ~= 0 then
															r0 = 11
														else
															a0 = p
															a1 = l
															addr @a2, s_kw_cloth_drape
															a3 = 11
															invoke _span_eq_lit
															if r0 ~= 0 then
																r0 = 12
															else
																a0 = p
																a1 = l
																addr @a2, s_kw_stroke_fill
																a3 = 11
																invoke _span_eq_lit
																if r0 == 0 then
																	a0 = p
																	a1 = l
																	addr @a2, s_kw_drawing_fill
																	a3 = 12
																	invoke _span_eq_lit
																end
																if r0 ~= 0 then
																	r0 = 13
																else
																	a0 = p
																	a1 = l
																	addr @a2, s_kw_pipe
																	a3 = 4
																	invoke _span_eq_lit
																	if r0 ~= 0 then
																		r0 = 14
																	else
																		a0 = p
																		a1 = l
																		addr @a2, s_kw_gear
																		a3 = 4
																		invoke _span_eq_lit
																		if r0 ~= 0 then
																			r0 = 15
																		else
																			a0 = p
																			a1 = l
																			addr @a2, s_kw_loft
																			a3 = 4
																			invoke _span_eq_lit
																			if r0 ~= 0 then
																				r0 = 16
																			else
																				a0 = p
																				a1 = l
																				addr @a2, s_kw_revolve
																				a3 = 7
																				invoke _span_eq_lit
																				if r0 ~= 0 then
																					r0 = 17
																				else
																					a0 = p
																					a1 = l
																					addr @a2, s_kw_extrude2d
																					a3 = 9
																					invoke _span_eq_lit
																					if r0 ~= 0 then
																						r0 = 18
																					else
																						a0 = p
																						a1 = l
																						addr @a2, s_kw_sdf_box
																						a3 = 7
																						invoke _span_eq_lit
																						if r0 ~= 0 then
																							r0 = 19
																						else
																							a0 = p
																							a1 = l
																							addr @a2, s_kw_sdf_sphere
																							a3 = 10
																							invoke _span_eq_lit
																							if r0 ~= 0 then
																								r0 = 20
																							else
																								a0 = p
																								a1 = l
																								addr @a2, s_kw_sdf_cyl
																								a3 = 7
																								invoke _span_eq_lit
																								if r0 ~= 0 then
																									r0 = 21
																								else
																									a0 = p
																									a1 = l
																									addr @a2, s_kw_sdf_cone
																									a3 = 8
																									invoke _span_eq_lit
																									if r0 ~= 0 then
																										r0 = 22
																									else
																										a0 = p
																										a1 = l
																										addr @a2, s_kw_sdf_capsule
																										a3 = 11
																										invoke _span_eq_lit
																										if r0 ~= 0 then
																											r0 = 23
																										else
																											a0 = p
																											a1 = l
																											addr @a2, s_kw_stroke_pts
																											a3 = 10
																											invoke _span_eq_lit
																											if r0 ~= 0 then
																												r0 = 24
																											else
																												a0 = p
																												a1 = l
																												addr @a2, s_kw_fluid_sim
																												a3 = 9
																												invoke _span_eq_lit
																												if r0 ~= 0 then
																													r0 = 25
																												else
																													a0 = p
																													a1 = l
																													addr @a2, s_kw_terrain
																													a3 = 7
																													invoke _span_eq_lit
																													if r0 ~= 0 then
																														r0 = 26
																													else
																														a0 = p
																														a1 = l
																														addr @a2, s_kw_icosphere
																														a3 = 9
																														invoke _span_eq_lit
																														if r0 ~= 0 then
																															r0 = 27
																														else
																															a0 = p
																															a1 = l
																															addr @a2, s_kw_arc_tube
																															a3 = 8
																															invoke _span_eq_lit
																															if r0 ~= 0 then
																																r0 = 28
																															else
																																r0 = -1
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

// _resolve_cad_kwarg(arg0=prim_id, arg1=key_p, arg2=key_l) -> ret0=slot or -1
align 4
_resolve_cad_kwarg:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let pid @ abi.s0, kp @ abi.s1, kl @ abi.s2
			pid = a0
			kp = a1
			kl = a2
			r0 = -1
			match pid
				when 26 then
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_sx
						a3 = 2
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_sy
						a3 = 2
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 1
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_height
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 2
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_res
						a3 = 3
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 3
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_scale
						a3 = 5
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 4
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_seed
						a3 = 4
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 5
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_octaves
						a3 = 7
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 6
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_falloff
						a3 = 7
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 7
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_flat_x
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 8
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_flat_y
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 9
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_flat_r
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 10
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_ridged
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 11
						else
							r0 = -1
						end
					end
				when 27 then
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_r
						a3 = 1
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_radius
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_subdiv
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 1
						else
							r0 = -1
						end
					end
				when 28 then
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_r
						a3 = 1
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_radius
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_bend
						a3 = 4
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 1
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_deg
						a3 = 3
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 2
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_seg
						a3 = 3
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 3
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_segments
						a3 = 8
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 3
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_arc_seg
						a3 = 7
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 4
						else
							r0 = -1
						end
					end
				when 29 then
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_count
						a3 = 5
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_deg
						a3 = 3
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 1
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_axis
						a3 = 4
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 2
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_r
						a3 = 1
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 3
						else
							r0 = -1
						end
					end
					if r0 <s 0 then
						a0 = kp
						a1 = kl
						addr @a2, s_kw_radius
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 3
						else
							r0 = -1
						end
					end
			end
		end
		ret
	end

// _cad_bevel_sel(arg0=ptr, arg1=len) -> ret0=selector (0..7) or -1
align 4
_cad_bevel_sel:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, align 16
			let selp @ abi.s0, sell @ abi.s1
			selp = a0
			sell = a1
			r0 = -1
			if r0 <s 0 then
				a0 = selp
				a1 = sell
				addr @a2, s_kw_all
				a3 = 3
				invoke _span_eq_lit
				if r0 ~= 0 then
					r0 = 0
				else
					r0 = -1
				end
			end
			if r0 <s 0 then
				a0 = selp
				a1 = sell
				addr @a2, s_kw_top
				a3 = 3
				invoke _span_eq_lit
				if r0 ~= 0 then
					r0 = 2
				else
					r0 = -1
				end
			end
			if r0 <s 0 then
				a0 = selp
				a1 = sell
				addr @a2, s_kw_bottom
				a3 = 6
				invoke _span_eq_lit
				if r0 ~= 0 then
					r0 = 3
				else
					r0 = -1
				end
			end
			if r0 <s 0 then
				a0 = selp
				a1 = sell
				addr @a2, s_kw_side
				a3 = 4
				invoke _span_eq_lit
				if r0 ~= 0 then
					r0 = 1
				else
					r0 = -1
				end
			end
			if r0 <s 0 then
				a0 = selp
				a1 = sell
				addr @a2, s_kw_sharp
				a3 = 5
				invoke _span_eq_lit
				if r0 ~= 0 then
					r0 = 6
				else
					r0 = -1
				end
			end
		end
		ret
	end

// _resolve_prim_kwarg(arg0=prim_id, arg1=key_p, arg2=key_l) -> ret0=slot (0..2, 3=seg, -1=unrecognized)
align 4
_resolve_prim_kwarg:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let pid @ abi.s0, kp @ abi.s1, kl @ abi.s2
			pid = a0
			kp = a1
			kl = a2
			r0 = -1

			match pid
				when 0, 9, 19 then
					// box(w,d,h) / qef_box(w,d,h) / sdf.box(w,d,h): w/x -> 0, d/y -> 1, h/z -> 2
					if kl == 1 then
						t0 = mem8[kp]
						match t0
							when 'w', 'x' then
								r0 = 0
							when 'd', 'y' then
								r0 = 1
							when 'h', 'z' then
								r0 = 2
						end
					end
				when 4 then
					// plane(w,d): w/x -> 0, d/y -> 1
					if kl == 1 then
						t0 = mem8[kp]
						match t0
							when 'w', 'x' then
								r0 = 0
							when 'd', 'y' then
								r0 = 1
						end
					end
				when 1, 2, 21, 23 then
					// cyl / cone / sdf.cyl / sdf.capsule: r/radius/r0 -> 0, h/z -> 1, seg/segments -> 3
					if kl == 1 then
						t0 = mem8[kp]
						match t0
							when 'r' then
								r0 = 0
							when 'h', 'z' then
								r0 = 1
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_radius
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							a0 = kp
							a1 = kl
							addr @a2, s_kw_r0
							a3 = 2
							invoke _span_eq_lit
							if r0 ~= 0 then
								r0 = 0
							else
								a0 = kp
								a1 = kl
								addr @a2, s_kw_seg
								a3 = 3
								invoke _span_eq_lit
								if r0 == 0 then
									a0 = kp
									a1 = kl
									addr @a2, s_kw_segments
									a3 = 8
									invoke _span_eq_lit
								end
								if r0 ~= 0 then
									r0 = 3
								else
									r0 = -1
								end
							end
						end
					end
				when 3, 20 then
					// sphere / sdf.sphere: r/radius -> 0, seg/segments -> 3
					if kl == 1 then
						t0 = mem8[kp]
						if t0 == 'r' then
							r0 = 0
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_radius
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							a0 = kp
							a1 = kl
							addr @a2, s_kw_seg
							a3 = 3
							invoke _span_eq_lit
							if r0 == 0 then
								a0 = kp
								a1 = kl
								addr @a2, s_kw_segments
								a3 = 8
								invoke _span_eq_lit
							end
							if r0 ~= 0 then
								r0 = 3
							else
								r0 = -1
							end
						end
					end
				when 5 then
					// torus(R,r): R -> 0, r/radius -> 1
					if kl == 1 then
						t0 = mem8[kp]
						if t0 == 'R' then
							r0 = 0
						elseif t0 == 'r' then
							r0 = 1
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_radius
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 1
						else
							r0 = -1
						end
					end
				when 6 then
					// ellipsoid(rx,ry,rz): rx/x/w -> 0, ry/y/d -> 1, rz/z/h -> 2
					if kl == 1 then
						t0 = mem8[kp]
						match t0
							when 'x', 'w' then
								r0 = 0
							when 'y', 'd' then
								r0 = 1
							when 'z', 'h' then
								r0 = 2
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_rx
						a3 = 2
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							a0 = kp
							a1 = kl
							addr @a2, s_kw_ry
							a3 = 2
							invoke _span_eq_lit
							if r0 ~= 0 then
								r0 = 1
							else
								a0 = kp
								a1 = kl
								addr @a2, s_kw_rz
								a3 = 2
								invoke _span_eq_lit
								if r0 ~= 0 then
									r0 = 2
								else
									r0 = -1
								end
							end
						end
					end
				when 7 then
					// helix(radius,pitch,turns): r/R/radius -> 0, pitch/h -> 1, turns -> 2
					if kl == 1 then
						t0 = mem8[kp]
						match t0
							when 'r', 'R' then
								r0 = 0
							when 'h' then
								r0 = 1
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_radius
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							a0 = kp
							a1 = kl
							addr @a2, s_kw_pitch
							a3 = 5
							invoke _span_eq_lit
							if r0 ~= 0 then
								r0 = 1
							else
								a0 = kp
								a1 = kl
								addr @a2, s_kw_turns
								a3 = 5
								invoke _span_eq_lit
								if r0 ~= 0 then
									r0 = 2
								else
									r0 = -1
								end
							end
						end
					end
				when 8 then
					// sdf_blend(R,r,k): R -> 0, r -> 1, k/width -> 2
					if kl == 1 then
						t0 = mem8[kp]
						match t0
							when 'R' then
								r0 = 0
							when 'r' then
								r0 = 1
							when 'k' then
								r0 = 2
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_width
						a3 = 5
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 2
						else
							r0 = -1
						end
					end
				when 12 then
					// cloth_drape(size,sph_r,steps): size/w -> 0, r/radius/sph_r -> 1, steps -> 2
					if kl == 1 then
						t0 = mem8[kp]
						match t0
							when 'w' then
								r0 = 0
							when 'r' then
								r0 = 1
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_size
						a3 = 4
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							a0 = kp
							a1 = kl
							addr @a2, s_kw_radius
							a3 = 6
							invoke _span_eq_lit
							if r0 == 0 then
								a0 = kp
								a1 = kl
								addr @a2, s_kw_sph_r
								a3 = 5
								invoke _span_eq_lit
							end
							if r0 ~= 0 then
								r0 = 1
							else
								a0 = kp
								a1 = kl
								addr @a2, s_kw_steps
								a3 = 5
								invoke _span_eq_lit
								if r0 ~= 0 then
									r0 = 2
								else
									r0 = -1
								end
							end
						end
					end
				when 10 then
					// stroke_ribbon(len,amp,rad)
					a0 = kp
					a1 = kl
					addr @a2, s_kw_len
					a3 = 3
					invoke _span_eq_lit
					if r0 ~= 0 then
						r0 = 0
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_amp
						a3 = 3
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 1
						else
							a0 = kp
							a1 = kl
							addr @a2, s_kw_rad
							a3 = 3
							invoke _span_eq_lit
							if r0 ~= 0 then
								r0 = 2
							else
								r0 = -1
							end
						end
					end
				when 11 then
					// stroke_loop(R,rad,wave)
					if kl == 1 then
						t0 = mem8[kp]
						if t0 == 'R' then
							r0 = 0
						elseif t0 == 'r' then
							r0 = 1
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_rad
						a3 = 3
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 1
						else
							a0 = kp
							a1 = kl
							addr @a2, s_kw_wave
							a3 = 4
							invoke _span_eq_lit
							if r0 ~= 0 then
								r0 = 2
							else
								r0 = -1
							end
						end
					end
				when 13 then
					// stroke_fill(radius,thick)
					if kl == 1 then
						t0 = mem8[kp]
						if t0 == 'r' then
							r0 = 0
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_radius
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							a0 = kp
							a1 = kl
							addr @a2, s_kw_thick
							a3 = 5
							invoke _span_eq_lit
							if r0 ~= 0 then
								r0 = 1
							else
								r0 = -1
							end
						end
					end
				when 14 then
					// pipe(r_out, r_in, h[, seg:]): r_out/ro/outer -> 0, r_in/ri/inner -> 1, h/z -> 2, seg/segments -> 3
					if kl == 1 then
						t0 = mem8[kp]
						if t0 == 'h' then
							r0 = 2
						elseif t0 == 'z' then
							r0 = 2
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_r_out
						a3 = 5
						invoke _span_eq_lit
						if r0 == 0 then
							a0 = kp
							a1 = kl
							addr @a2, s_kw_ro
							a3 = 2
							invoke _span_eq_lit
						end
						if r0 == 0 then
							a0 = kp
							a1 = kl
							addr @a2, s_kw_outer
							a3 = 5
							invoke _span_eq_lit
						end
						if r0 ~= 0 then
							r0 = 0
						else
							a0 = kp
							a1 = kl
							addr @a2, s_kw_r_in
							a3 = 4
							invoke _span_eq_lit
							if r0 == 0 then
								a0 = kp
								a1 = kl
								addr @a2, s_kw_ri
								a3 = 2
								invoke _span_eq_lit
							end
							if r0 == 0 then
								a0 = kp
								a1 = kl
								addr @a2, s_kw_inner
								a3 = 5
								invoke _span_eq_lit
							end
							if r0 ~= 0 then
								r0 = 1
							else
								a0 = kp
								a1 = kl
								addr @a2, s_kw_seg
								a3 = 3
								invoke _span_eq_lit
								if r0 == 0 then
									a0 = kp
									a1 = kl
									addr @a2, s_kw_segments
									a3 = 8
									invoke _span_eq_lit
								end
								if r0 ~= 0 then
									r0 = 3
								else
									r0 = -1
								end
							end
						end
					end
				when 15 then
					// gear(teeth, module, h[, bore:]): teeth/z/n -> 0, module/m -> 1, h/height -> 2, bore/bore_r -> 4
					if kl == 1 then
						t0 = mem8[kp]
						match t0
							when 'z', 'n' then
								r0 = 0
							when 'm' then
								r0 = 1
							when 'h' then
								r0 = 2
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_teeth
						a3 = 5
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							a0 = kp
							a1 = kl
							addr @a2, s_kw_module
							a3 = 6
							invoke _span_eq_lit
							if r0 ~= 0 then
								r0 = 1
							else
								a0 = kp
								a1 = kl
								addr @a2, s_kw_height
								a3 = 6
								invoke _span_eq_lit
								if r0 ~= 0 then
									r0 = 2
								else
									a0 = kp
									a1 = kl
									addr @a2, s_kw_bore
									a3 = 4
									invoke _span_eq_lit
									if r0 == 0 then
										a0 = kp
										a1 = kl
										addr @a2, s_kw_bore_r
										a3 = 6
										invoke _span_eq_lit
									end
									if r0 ~= 0 then
										r0 = 4
									else
										r0 = -1
									end
								end
							end
						end
					end
				when 16, 22 then
					// loft(r0, r1, h[, seg:]) / sdf.cone(r0, r1, h): r0 -> 0, r1 -> 1, h/z -> 2, seg/segments -> 3
					if kl == 1 then
						t0 = mem8[kp]
						if t0 == 'h' then
							r0 = 2
						elseif t0 == 'z' then
							r0 = 2
						end
					else
						a0 = kp
						a1 = kl
						addr @a2, s_kw_r0
						a3 = 2
						invoke _span_eq_lit
						if r0 ~= 0 then
							r0 = 0
						else
							a0 = kp
							a1 = kl
							addr @a2, s_kw_r1
							a3 = 2
							invoke _span_eq_lit
							if r0 ~= 0 then
								r0 = 1
							else
								a0 = kp
								a1 = kl
								addr @a2, s_kw_seg
								a3 = 3
								invoke _span_eq_lit
								if r0 == 0 then
									a0 = kp
									a1 = kl
									addr @a2, s_kw_segments
									a3 = 8
									invoke _span_eq_lit
								end
								if r0 ~= 0 then
									r0 = 3
								else
									r0 = -1
								end
							end
						end
					end
			end
		end
		ret
	end

// ---- PBR Material Preset Table & mat(...) Operator ----

// _lookup_mat_preset(arg0=ptr, arg1=len) -> (ret0=rgba_or_0, ret1=mat_mr)
// mat_mr encoding: [15:0]=metallic_u16, [31:16]=roughness_u16
align 4
_lookup_mat_preset:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, abi.s0, abi.s1, align 16
			let p @ abi.s0, l @ abi.s1
			p = a0
			l = a1

			addr @a2, s_col_terracotta
			a3 = 10
			invoke _span_eq_lit
			if r0 ~= 0 then
				movi @r0, 0xFF5A78DC
				movi @r1, 0xB8520000            // dielectric, rough=0.72
			else
				a0 = p
				a1 = l
				addr @a2, s_col_steel
				a3 = 5
				invoke _span_eq_lit
				if r0 ~= 0 then
					movi @r0, 0xFFAAA098
					movi @r1, 0x47AEEB85        // metal=0.92, rough=0.28
				else
					a0 = p
					a1 = l
					addr @a2, s_col_brass
					a3 = 5
					invoke _span_eq_lit
					if r0 ~= 0 then
						movi @r0, 0xFF50B8D8
						movi @r1, 0x3852F0A3    // metal=0.94, rough=0.22
					else
						a0 = p
						a1 = l
						addr @a2, s_col_copper
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							movi @r0, 0xFF4478D8
							movi @r1, 0x3D71F333 // metal=0.95, rough=0.24
						else
							a0 = p
							a1 = l
							addr @a2, s_col_gold
							a3 = 4
							invoke _span_eq_lit
							if r0 ~= 0 then
								movi @r0, 0xFF38C4EC
								movi @r1, 0x2E14FAE1 // metal=0.98, rough=0.18
							else
								a0 = p
								a1 = l
								addr @a2, s_col_aluminum
								a3 = 8
								invoke _span_eq_lit
								if r0 == 0 then
									a0 = p
									a1 = l
									addr @a2, s_col_aluminium
									a3 = 9
									invoke _span_eq_lit
								end
								if r0 ~= 0 then
									movi @r0, 0xFFD8D4D0
									movi @r1, 0x4000F333 // metal=0.95, rough=0.25
								else
									a0 = p
									a1 = l
									addr @a2, s_col_chrome
									a3 = 6
									invoke _span_eq_lit
									if r0 ~= 0 then
										movi @r0, 0xFFE8E4E0
										movi @r1, 0x147BFFFF // metal=1.0, rough=0.08
									else
										a0 = p
										a1 = l
										addr @a2, s_col_titanium
										a3 = 8
										invoke _span_eq_lit
										if r0 ~= 0 then
											movi @r0, 0xFF9E948C
											movi @r1, 0x4CCCE666 // metal=0.90, rough=0.30
										else
											a0 = p
											a1 = l
											addr @a2, s_col_clay
											a3 = 4
											invoke _span_eq_lit
											if r0 ~= 0 then
												movi @r0, 0xFFA8B8C8
												movi @r1, 0xC0000000 // dielectric, rough=0.75
											else
												a0 = p
												a1 = l
												addr @a2, s_col_slate
												a3 = 5
												invoke _span_eq_lit
												if r0 ~= 0 then
													movi @r0, 0xFF726458
													movi @r1, 0xAE140000 // dielectric, rough=0.68
												else
													a0 = p
													a1 = l
													addr @a2, s_col_oak
													a3 = 3
													invoke _span_eq_lit
													if r0 == 0 then
														a0 = p
														a1 = l
														addr @a2, s_col_wood
														a3 = 4
														invoke _span_eq_lit
													end
													if r0 ~= 0 then
														movi @r0, 0xFF4878A8
														movi @r1, 0xA6660000 // dielectric, rough=0.65
													else
														a0 = p
														a1 = l
														addr @a2, s_col_plastic
														a3 = 7
														invoke _span_eq_lit
														if r0 ~= 0 then
															movi @r0, 0xFFD0C8C0
															movi @r1, 0x599A0000 // dielectric, rough=0.35
														else
															a0 = p
															a1 = l
															addr @a2, s_col_rubber
															a3 = 6
															invoke _span_eq_lit
															if r0 ~= 0 then
																movi @r0, 0xFF2C2C2C
																movi @r1, 0xE1480000 // dielectric, rough=0.88
															else
																a0 = p
																a1 = l
																addr @a2, s_col_ceramic
																a3 = 7
																invoke _span_eq_lit
																if r0 ~= 0 then
																	movi @r0, 0xFFEAECE8
																	movi @r1, 0x2E140000 // dielectric, rough=0.18
																else
																	a0 = p
																	a1 = l
																	addr @a2, s_col_red
																	a3 = 3
																	invoke _span_eq_lit
																	if r0 ~= 0 then
																		movi @r0, 0xFF4040D8
																		movi @r1, 0x73330000
																	else
																		a0 = p
																		a1 = l
																		addr @a2, s_col_green
																		a3 = 5
																		invoke _span_eq_lit
																		if r0 ~= 0 then
																			movi @r0, 0xFF58B058
																			movi @r1, 0x73330000
																		else
																			a0 = p
																			a1 = l
																			addr @a2, s_col_blue
																			a3 = 4
																			invoke _span_eq_lit
																			if r0 ~= 0 then
																				movi @r0, 0xFFD88848
																				movi @r1, 0x73330000
																			else
																				a0 = p
																				a1 = l
																				addr @a2, s_col_white
																				a3 = 5
																				invoke _span_eq_lit
																				if r0 ~= 0 then
																					movi @r0, 0xFFFFFFFF
																					movi @r1, 0x80000000
																				else
																					a0 = p
																					a1 = l
																					addr @a2, s_col_black
																					a3 = 5
																					invoke _span_eq_lit
																					if r0 ~= 0 then
																						movi @r0, 0xFF181818
																						movi @r1, 0x80000000
																					else
																						a0 = p
																						a1 = l
																						addr @a2, s_col_gray
																						a3 = 4
																						invoke _span_eq_lit
																						if r0 ~= 0 then
																							movi @r0, 0xFF808080
																							movi @r1, 0x80000000
																						else
																							r0 = 0
																							movi @r1, em.DEFAULT_MAT_MR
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
		ret
	end

// _eval_mat_op(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> ret0=REGI_OK|err
// Supports presets, "#RRGGBB", and named PBR kwargs: color:(r,g,b)|"#RRGGBB"|preset, metallic:, roughness:, alpha:.
// Stops right before closing ')' (consumed by caller).
align 4
_eval_mat_op:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(idp: u64, idl: u64, err: i64, cnt: u64, rgb_i: u64, rgb_v: u64[4], quoted: u64), align 16
			let sess @ abi.s0, curp @ abi.s1, mp @ abi.s2, rgba @ abi.s3, mr @ abi.s4
			sess = a0
			curp = a1
			mp = a2
			movi @rgba, em.DEFAULT_MAT_RGBA
			movi @mr, em.DEFAULT_MAT_MR
			t0 = 0
			mem64[stack + frame.err] = t0
			mem64[stack + frame.cnt] = t0

			repeat
				a0 = curp
				invoke _cur_skip_ws
				t0 = mem64[curp + EvalCur.pos]
				t1 = mem64[curp + EvalCur.len]
				if t0 >=u t1 then
					t0 = abi0.REGI_ERR_PARSE
					mem64[stack + frame.err] = t0
					break
				end
				a0 = mem64[curp + EvalCur.src]
				a1 = mem8[a0 + t0]
				if a1 == ')' then
					break
				end
				if a1 == ',' then
					t0 += 1
					mem64[curp + EvalCur.pos] = t0
					a0 = curp
					invoke _cur_skip_ws
					t0 = mem64[curp + EvalCur.pos]
					t1 = mem64[curp + EvalCur.len]
					if t0 >=u t1 then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.err] = t0
						break
					end
					a0 = mem64[curp + EvalCur.src]
					a1 = mem8[a0 + t0]
					if a1 == ')' then
						break
					end
				end

				t0 = 0
				mem64[stack + frame.quoted] = t0
				if a1 == '"' then
					t0 = 1
					mem64[stack + frame.quoted] = t0
					t0 = mem64[curp + EvalCur.pos]
					t0 += 1
					mem64[curp + EvalCur.pos] = t0
					t1 = mem64[curp + EvalCur.len]
					if t0 >=u t1 then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.err] = t0
						break
					end
					a0 = mem64[curp + EvalCur.src]
					a1 = mem8[a0 + t0]
				end

				if a1 == '#' then
					// Parse "#RRGGBB" hex literal
					t0 = mem64[curp + EvalCur.pos]
					t1 = mem64[curp + EvalCur.len]
					a2 = t0
					a2 += 7
					if a2 >u t1 then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.err] = t0
						break
					end
					a0 = mem64[curp + EvalCur.src]
					a0 += t0
					a0 += 1
					a1 = 0
					a2 = 0
					a3 = 0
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
						mem64[stack + frame.err] = t0
						break
					end
					t0 += 7
					mem64[curp + EvalCur.pos] = t0
					// Convert 0x00RRGGBB -> 0xFFBBGGRR
					t0 = a2
					t0 >>= 16
					t0 &= 0xFF
					t1 = a2
					t1 &= 0xFF00
					t0 |= t1
					t1 = a2
					t1 &= 0xFF
					t1 <<= 16
					t0 |= t1
					movi @t1, 0xFF000000
					t0 |= t1
					rgba = t0
					// Consume closing quote if opened
					t0 = mem64[stack + frame.quoted]
					if t0 ~= 0 then
						t0 = mem64[curp + EvalCur.pos]
						t1 = mem64[curp + EvalCur.len]
						if t0 >=u t1 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.err] = t0
							break
						end
						a0 = mem64[curp + EvalCur.src]
						a1 = mem8[a0 + t0]
						if a1 ~= '"' then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.err] = t0
							break
						end
						t0 += 1
						mem64[curp + EvalCur.pos] = t0
					end
				else
					// Scan identifier: either named kwarg 'key:' or preset name
					a0 = curp
					invoke _cur_scan_ident
					if r1 == 0 then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.err] = t0
						break
					end
					mem64[stack + frame.idp] = r0
					mem64[stack + frame.idl] = r1

					t0 = mem64[stack + frame.quoted]
					if t0 ~= 0 then
						// Quoted preset name like mat("steel")
						a0 := r0
						a1 := r1
						invoke _lookup_mat_preset
						if r0 ~= 0 then
							rgba = r0
							mr = r1
						end
						t0 = mem64[curp + EvalCur.pos]
						t1 = mem64[curp + EvalCur.len]
						if t0 >=u t1 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.err] = t0
							break
						end
						a0 = mem64[curp + EvalCur.src]
						a1 = mem8[a0 + t0]
						if a1 ~= '"' then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.err] = t0
							break
						end
						t0 += 1
						mem64[curp + EvalCur.pos] = t0
					else
						// Check for ':' (named PBR kwarg)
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

							// Dispatch metallic: | roughness: | alpha: | color:
							a0 = mem64[stack + frame.idp]
							a1 = mem64[stack + frame.idl]
							addr @a2, s_kw_metallic
							a3 = 8
							invoke _span_eq_lit
							if r0 ~= 0 then
								a0 = sess
								a1 = curp
								invoke _eval_expr_dimless
								if r1 ~= 0 then
									mem64[stack + frame.err] = r1
									break
								end
								a0 := r0
								movi @a1, fm.F64_ZERO
								movi @a2, fm.F64_ONE
								invoke fb.clamp
								a0 := r0
								movi @a1, F64_65535
								invoke fm.mul
								a0 := r0
								invoke fb.round
								a0 := r0
								invoke fm.to_i64_trunc
								r0 &= 0xFFFF
								movi @t0, 0xFFFF0000
								mr &= t0
								mr |= r0
							else
								a0 = mem64[stack + frame.idp]
								a1 = mem64[stack + frame.idl]
								addr @a2, s_kw_roughness
								a3 = 9
								invoke _span_eq_lit
								if r0 ~= 0 then
									a0 = sess
									a1 = curp
									invoke _eval_expr_dimless
									if r1 ~= 0 then
										mem64[stack + frame.err] = r1
										break
									end
									a0 := r0
									movi @a1, fm.F64_ZERO
									movi @a2, fm.F64_ONE
									invoke fb.clamp
									a0 := r0
									movi @a1, F64_65535
									invoke fm.mul
									a0 := r0
									invoke fb.round
									a0 := r0
									invoke fm.to_i64_trunc
									r0 &= 0xFFFF
									r0 <<= 16
									mr &= 0xFFFF
									mr |= r0
								else
									a0 = mem64[stack + frame.idp]
									a1 = mem64[stack + frame.idl]
									addr @a2, s_kw_alpha
									a3 = 5
									invoke _span_eq_lit
									if r0 ~= 0 then
										a0 = sess
										a1 = curp
										invoke _eval_expr_dimless
										if r1 ~= 0 then
											mem64[stack + frame.err] = r1
											break
										end
										a0 := r0
										movi @a1, fm.F64_ZERO
										movi @a2, fm.F64_ONE
										invoke fb.clamp
										a0 := r0
										movi @a1, F64_255
										invoke fm.mul
										a0 := r0
										invoke fb.round
										a0 := r0
										invoke fm.to_i64_trunc
										r0 &= 0xFF
										r0 <<= 24
										movi @t0, 0x00FFFFFF
										rgba &= t0
										rgba |= r0
									else
										a0 = mem64[stack + frame.idp]
										a1 = mem64[stack + frame.idl]
										addr @a2, s_kw_color
										a3 = 5
										invoke _span_eq_lit
										if r0 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.err] = t0
											break
										end
										a0 = curp
										invoke _cur_skip_ws
										t0 = mem64[curp + EvalCur.pos]
										t1 = mem64[curp + EvalCur.len]
										if t0 >=u t1 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.err] = t0
											break
										end
										a0 = mem64[curp + EvalCur.src]
										a1 = mem8[a0 + t0]
										if a1 == '(' then
											// color:(r, g, b[, a]) with dimensionless [0..1] floats
											t0 += 1
											mem64[curp + EvalCur.pos] = t0
											t0 = 0
											mem64[stack + frame.rgb_i] = t0
											addr_stack @a0, frame.rgb_v
											mem64[a0 + 0] = t0
											mem64[a0 + 8] = t0
											mem64[a0 + 16] = t0
											t0 = 255
											mem64[a0 + 24] = t0
											repeat
												a0 = curp
												invoke _cur_skip_ws
												t0 = mem64[curp + EvalCur.pos]
												t1 = mem64[curp + EvalCur.len]
												if t0 >=u t1 then
													t0 = abi0.REGI_ERR_PARSE
													mem64[stack + frame.err] = t0
													break
												end
												a0 = mem64[curp + EvalCur.src]
												a1 = mem8[a0 + t0]
												if a1 == ')' then
													t0 += 1
													mem64[curp + EvalCur.pos] = t0
													break
												end
												if a1 == ',' then
													t0 += 1
													mem64[curp + EvalCur.pos] = t0
												end
												a0 = sess
												a1 = curp
												invoke _eval_expr_dimless
												if r1 ~= 0 then
													mem64[stack + frame.err] = r1
													break
												end
												a0 := r0
												movi @a1, fm.F64_ZERO
												movi @a2, fm.F64_ONE
												invoke fb.clamp
												a0 := r0
												movi @a1, F64_255
												invoke fm.mul
												a0 := r0
												invoke fb.round
												a0 := r0
												invoke fm.to_i64_trunc
												r0 &= 0xFF
												t0 = mem64[stack + frame.rgb_i]
												if t0 <u 4 then
													t1 = t0
													t1 <<= 3
													addr_stack @a1, frame.rgb_v
													mem64[a1 + t1] = r0
												end
												t0 += 1
												mem64[stack + frame.rgb_i] = t0
											until t0 >u 4
											t0 = mem64[stack + frame.err]
											if t0 ~= 0 then
												break
											end
											addr_stack @a0, frame.rgb_v
											t0 = mem64[a0 + 0]          // R
											t1 = mem64[a0 + 8]          // G
											t1 <<= 8
											t0 |= t1
											t1 = mem64[a0 + 16]         // B
											t1 <<= 16
											t0 |= t1
											t1 = mem64[a0 + 24]         // A
											t1 <<= 24
											t0 |= t1
											rgba = t0
										elseif a1 == '"' then
											// color:"#RRGGBB"
											t0 += 1
											mem64[curp + EvalCur.pos] = t0
											a2 = t0
											a2 += 8
											if a2 >u t1 then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.err] = t0
												break
											end
											a0 = mem64[curp + EvalCur.src]
											a1 = mem8[a0 + t0]
											if a1 ~= '#' then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.err] = t0
												break
											end
											a0 += t0
											a0 += 1
											a1 = 0
											a2 = 0
											a3 = 0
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
												mem64[stack + frame.err] = t0
												break
											end
											t0 += 7
											a0 = mem64[curp + EvalCur.src]
											a1 = mem8[a0 + t0]
											if a1 ~= '"' then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.err] = t0
												break
											end
											t0 += 1
											mem64[curp + EvalCur.pos] = t0
											t0 = a2
											t0 >>= 16
											t0 &= 0xFF
											t1 = a2
											t1 &= 0xFF00
											t0 |= t1
											t1 = a2
											t1 &= 0xFF
											t1 <<= 16
											t0 |= t1
											movi @t1, 0xFF000000
											t0 |= t1
											rgba = t0
										else
											// color:<preset>
											a0 = curp
											invoke _cur_scan_ident
											if r1 == 0 then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.err] = t0
												break
											end
											a0 := r0
											a1 := r1
											invoke _lookup_mat_preset
											if r0 ~= 0 then
												rgba = r0
											end
										end
									end
								end
							end
						else
							// Positional preset name (sets both rgba and realistic PBR mat_mr)
							a0 = mem64[stack + frame.idp]
							a1 = mem64[stack + frame.idl]
							invoke _lookup_mat_preset
							if r0 ~= 0 then
								rgba = r0
								mr = r1
							end
						end
					end
				end

				t0 = mem64[stack + frame.cnt]
				t0 += 1
				mem64[stack + frame.cnt] = t0
			until t0 >=u 16

			r0 = mem64[stack + frame.err]
			if r0 == 0 then
				mem32[mp + abi0.EditMesh.mat_rgba] = rgba:32
				mem32[mp + abi0.EditMesh.mat_mr] = mr:32
			end
		end
		ret
	end

// ---- Wave 5C Helper: Parse 2D Point List [(a0, b0), (a1, b1), ...] into dynamically grown f64[2*n] buffer ----
// _eval_parse_pts2d(arg0=*EvalSession, arg1=*EvalCur, arg2=*u64 out_ptr, arg3=*u64 out_n, arg4=*u64 out_msz) -> (ret0=status, ret1=ekind)
align 4
_eval_parse_pts2d:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(out_p: u64, out_n: u64, out_sz: u64, cap: u64, msz: u64, v0: u64, old_buf: u64, status: i64, ekind: u64), align 16
			let sess @ abi.s0, curp @ abi.s1, buf @ abi.s2, cnt @ abi.s3, tmp @ abi.s4
			sess = a0
			curp = a1
			mem64[stack + frame.out_p] = a2
			mem64[stack + frame.out_n] = a3
			mem64[stack + frame.out_sz] = a4
			buf = 0
			cnt = 0
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0
			mem64[stack + frame.msz] = t0

			a0 = curp
			invoke _cur_skip_ws
			t0 = mem64[curp + EvalCur.pos]
			t1 = mem64[curp + EvalCur.len]
			a1 = 0
			if t0 <u t1 then
				a0 = mem64[curp + EvalCur.src]
				a1 = mem8[a0 + t0]
			end
			if a1 ~= '[' then
				t0 = abi0.REGI_ERR_PARSE
				mem64[stack + frame.status] = t0
			else
				t0 += 1
				mem64[curp + EvalCur.pos] = t0
				movi @a0, 4096
				mem64[stack + frame.msz] = a0
				movi @t0, 256
				mem64[stack + frame.cap] = t0
				invoke vm.alloc_rw
				if r0 == 0 then
					t0 = abi0.REGI_ERR_OOM
					mem64[stack + frame.status] = t0
					t0 = 2
					mem64[stack + frame.ekind] = t0
				else
					buf = r0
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
						a1 = mem8[a0 + t0]
						if a1 == ']' then
							t0 += 1
							mem64[curp + EvalCur.pos] = t0
							break
						end
						if a1 == ',' then
							t0 += 1
							mem64[curp + EvalCur.pos] = t0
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
							if a1 == ']' then
								t0 += 1
								mem64[curp + EvalCur.pos] = t0
								break
							end
						end
						if a1 ~= '(' then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.status] = t0
							break
						end
						t0 += 1
						mem64[curp + EvalCur.pos] = t0

						a0 = sess
						a1 = curp
						invoke _eval_expr_len
						if r1 ~= 0 then
							mem64[stack + frame.status] = r1
							t0 = abi0.REGI_ERR_INVAL
							if r1 == t0 then
								t0 = 1
								mem64[stack + frame.ekind] = t0
							end
							break
						end
						mem64[stack + frame.v0] = r0

						a0 = curp
						invoke _cur_skip_ws
						t0 = mem64[curp + EvalCur.pos]
						t1 = mem64[curp + EvalCur.len]
						a1 = 0
						if t0 <u t1 then
							a0 = mem64[curp + EvalCur.src]
							a1 = mem8[a0 + t0]
						end
						if a1 ~= ',' then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.status] = t0
							break
						end
						t0 += 1
						mem64[curp + EvalCur.pos] = t0

						a0 = sess
						a1 = curp
						invoke _eval_expr_len
						if r1 ~= 0 then
							mem64[stack + frame.status] = r1
							t0 = abi0.REGI_ERR_INVAL
							if r1 == t0 then
								t0 = 1
								mem64[stack + frame.ekind] = t0
							end
							break
						end
						tmp = r0

						a0 = curp
						invoke _cur_skip_ws
						t0 = mem64[curp + EvalCur.pos]
						t1 = mem64[curp + EvalCur.len]
						a1 = 0
						if t0 <u t1 then
							a0 = mem64[curp + EvalCur.src]
							a1 = mem8[a0 + t0]
						end
						if a1 ~= ')' then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.status] = t0
							break
						end
						t0 += 1
						mem64[curp + EvalCur.pos] = t0

						// Grow buffer 2x if needed
						t0 = mem64[stack + frame.cap]
						if cnt >=u t0 then
							a0 = mem64[stack + frame.msz]
							a0 <<= 1
							invoke vm.alloc_rw
							if r0 == 0 then
								t0 = abi0.REGI_ERR_OOM
								mem64[stack + frame.status] = t0
								t0 = 2
								mem64[stack + frame.ekind] = t0
								break
							end
							a1 = buf
							mem64[stack + frame.old_buf] = a1   // save old buf across mem.copy
							a2 = mem64[stack + frame.msz]
							buf = r0
							a0 := r0
							invoke mem.copy
							a0 = mem64[stack + frame.old_buf]
							a1 = mem64[stack + frame.msz]
							invoke vm.free
							t0 = mem64[stack + frame.msz]
							t0 <<= 1
							mem64[stack + frame.msz] = t0
							t0 = mem64[stack + frame.cap]
							t0 <<= 1
							mem64[stack + frame.cap] = t0
						end

						t0 = cnt
						t0 <<= 4
						t0 += buf
						a0 = mem64[stack + frame.v0]
						mem64[t0 + 0] = a0
						mem64[t0 + 8] = tmp
						cnt += 1
					until curp == 0
				end
			end

			t0 = mem64[stack + frame.status]
			if t0 ~= 0 then
				if buf ~= 0 then
					a0 = buf
					a1 = mem64[stack + frame.msz]
					invoke vm.free
					buf = 0
				end
				cnt = 0
			end
			a0 = mem64[stack + frame.out_p]
			mem64[a0] = buf
			a0 = mem64[stack + frame.out_n]
			mem64[a0] = cnt
			a0 = mem64[stack + frame.out_sz]
			t0 = mem64[stack + frame.msz]
			mem64[a0] = t0

			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// ---- Wave 7A Helper: O(log T) BVH2 Unsigned Closest-Triangle Distance (for sdf_onion |dA| - thick) ----
// _eval_bvh_unsigned_dist(arg0=*msdf.MeshBvh, arg1=*Vec3 P) -> ret0=unsigned_dist_f64
align 4
_eval_bvh_unsigned_dist:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tstack: u32[64], va: u8[24], vb: u8[24], vc: u8[24], tbary: u8[24], best_d2: u64, d2_tmp: u64, sp: u64, lc: u64, rc: u64, dl: u64, dr: u64, k: u64, lim: u64), align 16
			let bvh @ abi.s0, pp @ abi.s1, mp @ abi.s2, nodes @ abi.s3
			bvh = a0
			pp = a1
			mp = mem64[bvh + msdf.MeshBvh.mesh_ptr]
			nodes = mem64[bvh + msdf.MeshBvh.nodes_ptr]
			movi @t1, msdf.F64_INF
			mem64[stack + frame.best_d2] = t1

			t0 = mem32[bvh + msdf.MeshBvh.tri_count]
			if t0 >u 0 then
				addr_stack @a0, frame.tstack
				t0 = 0
				mem32[a0 + 0] = t0:32
				t0 = 1
				mem64[stack + frame.sp] = t0

				while t0 >u 0 do
					t0 -= 1
					mem64[stack + frame.sp] = t0
					t0 <<= 2
					addr_stack @a0, frame.tstack
					a0 = mem32[a0 + t0]
					a0 <<= 6
					a0 += nodes
					mem64[stack + frame.lc] = a0

					a1 = pp
					invoke msdf._aabb_pt_dist2
					a0 := r0
					a1 = mem64[stack + frame.best_d2]
					invoke fm.cmp_lt
					if r0 ~= 0 then
						a2 = mem64[stack + frame.lc]
						t0 = mem32[a2 + msdf.Bvh2Node.count]
						if t0 >u 0 then
							t1 = mem32[a2 + msdf.Bvh2Node.left_or_first]
							mem64[stack + frame.k] = t1
							t1 += t0
							mem64[stack + frame.lim] = t1
							t0 = mem64[stack + frame.k]
							while t0 <u t1 do
								a0 = mem64[bvh + msdf.MeshBvh.tri_ids_ptr]
								t0 <<= 2
								a1 = mem32[a0 + t0]
								a0 = mp
								addr_stack @a2, frame.va
								addr_stack @a3, frame.vb
								addr_stack @a4, frame.vc
								invoke msdf._load_tri_verts

								a0 = pp
								addr_stack @a1, frame.va
								addr_stack @a2, frame.vb
								addr_stack @a3, frame.vc
								addr_stack @a4, frame.tbary
								invoke msdf.closest_point_tri
								mem64[stack + frame.d2_tmp] = r0
								a0 := r0
								a1 = mem64[stack + frame.best_d2]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									t0 = mem64[stack + frame.d2_tmp]
									mem64[stack + frame.best_d2] = t0
								end

								t0 = mem64[stack + frame.k]
								t0 += 1
								mem64[stack + frame.k] = t0
								t1 = mem64[stack + frame.lim]
							end
						else
							t0 = mem32[a2 + msdf.Bvh2Node.left_or_first]
							t1 = mem32[a2 + msdf.Bvh2Node.right_child]
							mem64[stack + frame.lc] = t0
							mem64[stack + frame.rc] = t1

							a0 = t0
							a0 <<= 6
							a0 += nodes
							a1 = pp
							invoke msdf._aabb_pt_dist2
							mem64[stack + frame.dl] = r0

							a0 = mem64[stack + frame.rc]
							a0 <<= 6
							a0 += nodes
							a1 = pp
							invoke msdf._aabb_pt_dist2
							mem64[stack + frame.dr] = r0

							a0 = mem64[stack + frame.dl]
							a1 = mem64[stack + frame.dr]
							invoke fm.cmp_le
							if r0 ~= 0 then
								a0 = mem64[stack + frame.dr]
								a1 = mem64[stack + frame.best_d2]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									t0 = mem64[stack + frame.sp]
									if t0 <u msdf.BVH_STACK_MAX then
										a0 = t0
										a0 <<= 2
										addr_stack @a1, frame.tstack
										t1 = mem64[stack + frame.rc]
										mem32[a1 + a0] = t1:32
										t0 += 1
										mem64[stack + frame.sp] = t0
									end
								end
								a0 = mem64[stack + frame.dl]
								a1 = mem64[stack + frame.best_d2]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									t0 = mem64[stack + frame.sp]
									if t0 <u msdf.BVH_STACK_MAX then
										a0 = t0
										a0 <<= 2
										addr_stack @a1, frame.tstack
										t1 = mem64[stack + frame.lc]
										mem32[a1 + a0] = t1:32
										t0 += 1
										mem64[stack + frame.sp] = t0
									end
								end
							else
								a0 = mem64[stack + frame.dl]
								a1 = mem64[stack + frame.best_d2]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									t0 = mem64[stack + frame.sp]
									if t0 <u msdf.BVH_STACK_MAX then
										a0 = t0
										a0 <<= 2
										addr_stack @a1, frame.tstack
										t1 = mem64[stack + frame.lc]
										mem32[a1 + a0] = t1:32
										t0 += 1
										mem64[stack + frame.sp] = t0
									end
								end
								a0 = mem64[stack + frame.dr]
								a1 = mem64[stack + frame.best_d2]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									t0 = mem64[stack + frame.sp]
									if t0 <u msdf.BVH_STACK_MAX then
										a0 = t0
										a0 <<= 2
										addr_stack @a1, frame.tstack
										t1 = mem64[stack + frame.rc]
										mem32[a1 + a0] = t1:32
										t0 += 1
										mem64[stack + frame.sp] = t0
									end
								end
							end
						end
					end

					t0 = mem64[stack + frame.sp]
				end

				a0 = mem64[stack + frame.best_d2]
				invoke fm.sqrt
			else
				r0 = mem64[stack + frame.best_d2]
			end
		end
		ret
	end

// ---- Wave 5C Helper: Composable Mesh-SDF Smooth Blend & Onion (sdf_union / sdf_cut / sdf_onion) ----
// _eval_sdf_mesh_op(arg0=*EditMesh mp, arg1=*EditMesh tool_or_0, arg2=kind 0=union|1=cut|2=onion, arg3=k_or_thick, arg4=pitch_or_0, arg5=*EvalSession) -> ret0=REGI_OK|err
align 4
_eval_sdf_mesh_op:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv_a: u8[96], inv_b: u8[96], tmp_m: u8[96], bvh_a: u8[64], bvh_b: u8[64], pt: u64[3], dims: u64[3], bmin: u64[3], bmax: u64[3], k_f: u64, pitch: u64, neg_pitch: u64, band: u64, neg_band: u64, b_thresh: u64, neg_b_thresh: u64, sa: u64, sb: u64, vals_p: u64, vids_p: u64, grid_sz: u64, n_cells: u64, sess_p: u64, has_bvh_a: u64, has_bvh_b: u64, ix: u64, iy: u64, iz: u64, plane_s: u64, da: u64, db: u64, cx: u64, cy: u64, cz: u64, ecnt: u64, v_c0: u64, v_c1: u64, m_rgba: u64, m_mr: u64, rc: i64), align 16
			let mp @ abi.s0, tool @ abi.s1, kind @ abi.s2, stride_y @ abi.s3, idx @ abi.s4
			mp = a0
			tool = a1
			kind = a2
			mem64[stack + frame.k_f] = a3
			mem64[stack + frame.pitch] = a4
			mem64[stack + frame.sess_p] = a5
			t0 = abi0.REGI_OK
			mem64[stack + frame.rc] = t0
			t0 = 0
			mem64[stack + frame.vals_p] = t0
			mem64[stack + frame.grid_sz] = t0
			mem64[stack + frame.has_bvh_a] = t0
			mem64[stack + frame.has_bvh_b] = t0

			// 1. Compute combined AABB
			a0 = mp
			addr_stack @a1, frame.inv_a
			invoke em.compute_aabb
			addr_stack @a0, frame.inv_a
			addr_stack @a1, frame.bmin
			t0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
			mem64[a1 + 0] = t0
			t0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
			mem64[a1 + 8] = t0
			t0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
			mem64[a1 + 16] = t0
			addr_stack @a1, frame.bmax
			t0 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
			mem64[a1 + 0] = t0
			t0 = mem64[a0 + abi0.MeshInvariants.bbox_max_y]
			mem64[a1 + 8] = t0
			t0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
			mem64[a1 + 16] = t0

			if kind == 0 then
				if tool ~= 0 then
					a0 = tool
					addr_stack @a1, frame.inv_b
					invoke em.compute_aabb
					addr_stack @a2, frame.inv_b
					addr_stack @a3, frame.bmin
					a0 = mem64[a3 + 0]
					a1 = mem64[a2 + abi0.MeshInvariants.bbox_min_x]
					invoke fm.min
					addr_stack @a3, frame.bmin
					mem64[a3 + 0] = r0
					addr_stack @a2, frame.inv_b
					a0 = mem64[a3 + 8]
					a1 = mem64[a2 + abi0.MeshInvariants.bbox_min_y]
					invoke fm.min
					addr_stack @a3, frame.bmin
					mem64[a3 + 8] = r0
					addr_stack @a2, frame.inv_b
					a0 = mem64[a3 + 16]
					a1 = mem64[a2 + abi0.MeshInvariants.bbox_min_z]
					invoke fm.min
					addr_stack @a3, frame.bmin
					mem64[a3 + 16] = r0

					addr_stack @a2, frame.inv_b
					addr_stack @a3, frame.bmax
					a0 = mem64[a3 + 0]
					a1 = mem64[a2 + abi0.MeshInvariants.bbox_max_x]
					invoke fm.max
					addr_stack @a3, frame.bmax
					mem64[a3 + 0] = r0
					addr_stack @a2, frame.inv_b
					a0 = mem64[a3 + 8]
					a1 = mem64[a2 + abi0.MeshInvariants.bbox_max_y]
					invoke fm.max
					addr_stack @a3, frame.bmax
					mem64[a3 + 8] = r0
					addr_stack @a2, frame.inv_b
					a0 = mem64[a3 + 16]
					a1 = mem64[a2 + abi0.MeshInvariants.bbox_max_z]
					invoke fm.max
					addr_stack @a3, frame.bmax
					mem64[a3 + 16] = r0
				end
			end

			// 2. Compute max_span and adaptive pitch (default max_span / 10.0)
			addr_stack @a2, frame.bmax
			addr_stack @a3, frame.bmin
			a0 = mem64[a2 + 0]
			a1 = mem64[a3 + 0]
			invoke fm.sub
			mem64[stack + frame.da] = r0
			addr_stack @a2, frame.bmax
			addr_stack @a3, frame.bmin
			a0 = mem64[a2 + 8]
			a1 = mem64[a3 + 8]
			invoke fm.sub
			a0 := r0
			a1 = mem64[stack + frame.da]
			invoke fm.max
			mem64[stack + frame.da] = r0
			addr_stack @a2, frame.bmax
			addr_stack @a3, frame.bmin
			a0 = mem64[a2 + 16]
			a1 = mem64[a3 + 16]
			invoke fm.sub
			a0 := r0
			a1 = mem64[stack + frame.da]
			invoke fm.max
			mem64[stack + frame.da] = r0            // max_span

			a0 = mem64[stack + frame.pitch]
			a1 = 0
			invoke fm.cmp_le
			if r0 ~= 0 then
				a0 = mem64[stack + frame.da]
				movi @a1, 0x4024000000000000        // 10.0
				invoke fm.div
				mem64[stack + frame.pitch] = r0
			end

			// Refine pitch for sdf_onion(thick) so thin walls (2*thick) are always cleanly resolved
			if kind == 2 then
				a0 = mem64[stack + frame.k_f]
				a1 = 0
				invoke fm.cmp_gt
				if r0 ~= 0 then
					a0 = mem64[stack + frame.k_f]
					movi @a1, 0x3FE199999999999A    // 0.55
					invoke fm.mul
					a0 := r0
					a1 = mem64[stack + frame.pitch]
					invoke fm.min
					mem64[stack + frame.pitch] = r0
				end
			end

			// Pad bbox by |k| + 2.5 * pitch on all sides
			a0 = mem64[stack + frame.k_f]
			invoke fm.abs
			mem64[stack + frame.db] = r0
			a0 = mem64[stack + frame.pitch]
			movi @a1, 0x4004000000000000            // 2.5
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.db]
			invoke fm.add
			mem64[stack + frame.db] = r0            // pad

			// Apply pad and compute grid dims [nx, ny, nz] clamped to [4, 48]
			idx = 0
			while idx <u 3 do
				t0 = idx
				t0 <<= 3
				addr_stack @a2, frame.bmin
				a0 = mem64[a2 + t0]
				a1 = mem64[stack + frame.db]
				invoke fm.sub
				addr_stack @a2, frame.bmin
				t0 = idx
				t0 <<= 3
				mem64[a2 + t0] = r0

				addr_stack @a2, frame.bmax
				a0 = mem64[a2 + t0]
				a1 = mem64[stack + frame.db]
				invoke fm.add
				addr_stack @a2, frame.bmax
				t0 = idx
				t0 <<= 3
				mem64[a2 + t0] = r0

				addr_stack @a3, frame.bmin
				a0 := r0
				a1 = mem64[a3 + t0]
				invoke fm.sub
				a0 := r0
				a1 = mem64[stack + frame.pitch]
				invoke fm.div
				a0 := r0
				invoke fm.to_i64_trunc
				r0 += 2
				if r0 <s 4 then
					r0 = 4
				elseif r0 >s 48 then
					r0 = 48
				end
				addr_stack @a2, frame.dims
				t0 = idx
				t0 <<= 3
				mem64[a2 + t0] = r0
				idx += 1
			end

			// If any axis hit cap 48, ensure pitch covers full padded span
			addr_stack @a2, frame.bmax
			addr_stack @a3, frame.bmin
			a0 = mem64[a2 + 0]
			a1 = mem64[a3 + 0]
			invoke fm.sub
			mem64[stack + frame.da] = r0
			addr_stack @a2, frame.bmax
			addr_stack @a3, frame.bmin
			a0 = mem64[a2 + 8]
			a1 = mem64[a3 + 8]
			invoke fm.sub
			a0 := r0
			a1 = mem64[stack + frame.da]
			invoke fm.max
			mem64[stack + frame.da] = r0
			addr_stack @a2, frame.bmax
			addr_stack @a3, frame.bmin
			a0 = mem64[a2 + 16]
			a1 = mem64[a3 + 16]
			invoke fm.sub
			a0 := r0
			a1 = mem64[stack + frame.da]
			invoke fm.max
			a0 := r0
			movi @a1, 0x4047800000000000            // 47.0
			invoke fm.div
			a0 := r0
			a1 = mem64[stack + frame.pitch]
			invoke fm.max
			mem64[stack + frame.pitch] = r0

			// 3. Allocate grid vals (N*8) + vids (N*4)
			addr_stack @a2, frame.dims
			stride_y = mem64[a2 + 0]
			t0 = mem64[a2 + 8]
			t0 *= stride_y
			mem64[stack + frame.plane_s] = t0
			t1 = mem64[a2 + 16]
			t0 *= t1                                // N
			mem64[stack + frame.n_cells] = t0
			a0 = t0
			a0 <<= 3
			a1 = t0
			a1 <<= 2
			a0 += a1
			a0 += 4095
			movi @a1, 0xFFFFFFFFFFFFF000
			a0 &= a1
			mem64[stack + frame.grid_sz] = a0
			invoke vm.alloc_rw
			if r0 == 0 then
				t0 = abi0.REGI_ERR_OOM
				mem64[stack + frame.rc] = t0
			else
				mem64[stack + frame.vals_p] = r0
				t0 = mem64[stack + frame.plane_s]
				addr_stack @a2, frame.dims
				t1 = mem64[a2 + 16]
				t0 *= t1
				t0 <<= 3
				t0 += r0
				mem64[stack + frame.vids_p] = t0

				// 4. Build MeshBvh ONCE per input mesh, then sample composed SDF on every grid corner (ix, iy, iz)
				a0 = mp
				addr_stack @a1, frame.bvh_a
				invoke msdf.bvh_build
				if r0 ~= abi0.REGI_OK then
					mem64[stack + frame.rc] = r0
				else
					t0 = 1
					mem64[stack + frame.has_bvh_a] = t0
					if kind ~= 2 then
						a0 = tool
						addr_stack @a1, frame.bvh_b
						invoke msdf.bvh_build
						if r0 ~= abi0.REGI_OK then
							mem64[stack + frame.rc] = r0
						else
							t0 = 1
							mem64[stack + frame.has_bvh_b] = t0
						end
					end
				end

				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					// Precompute 1-Lipschitz scanline skip bounds:
					//   b_thresh = |k| + pitch; band = |k| + 2 * pitch
					a0 = mem64[stack + frame.pitch]
					invoke fm.neg
					mem64[stack + frame.neg_pitch] = r0

					a0 = mem64[stack + frame.k_f]
					invoke fm.abs
					a0 := r0
					a1 = mem64[stack + frame.pitch]
					invoke fm.add
					mem64[stack + frame.b_thresh] = r0
					a0 := r0
					invoke fm.neg
					mem64[stack + frame.neg_b_thresh] = r0

					a0 = mem64[stack + frame.b_thresh]
					a1 = mem64[stack + frame.pitch]
					invoke fm.add
					mem64[stack + frame.band] = r0
					a0 := r0
					invoke fm.neg
					mem64[stack + frame.neg_band] = r0

					t0 = 0
					mem64[stack + frame.iz] = t0
					addr_stack @a2, frame.dims
					t1 = mem64[a2 + 16]
					while t0 <u t1 do
						a0 = t0
						invoke fm.from_i64
						a0 := r0
						a1 = mem64[stack + frame.pitch]
						invoke fm.mul
						addr_stack @a2, frame.bmin
						a0 := r0
						a1 = mem64[a2 + 16]
						invoke fm.add
						addr_stack @a2, frame.pt
						mem64[a2 + 16] = r0

						t0 = 0
						mem64[stack + frame.iy] = t0
						addr_stack @a2, frame.dims
						t1 = mem64[a2 + 8]
						while t0 <u t1 do
							a0 = t0
							invoke fm.from_i64
							a0 := r0
							a1 = mem64[stack + frame.pitch]
							invoke fm.mul
							addr_stack @a2, frame.bmin
							a0 := r0
							a1 = mem64[a2 + 8]
							invoke fm.add
							addr_stack @a2, frame.pt
							mem64[a2 + 8] = r0

							t0 = 0
							mem64[stack + frame.ix] = t0
							mem64[stack + frame.sa] = t0
							mem64[stack + frame.sb] = t0
							addr_stack @a2, frame.dims
							t1 = mem64[a2 + 0]
							while t0 <u t1 do
								a0 = t0
								invoke fm.from_i64
								a0 := r0
								a1 = mem64[stack + frame.pitch]
								invoke fm.mul
								addr_stack @a2, frame.bmin
								a0 := r0
								a1 = mem64[a2 + 0]
								invoke fm.add
								addr_stack @a2, frame.pt
								mem64[a2 + 0] = r0

								// 1-Lipschitz scanline bound for dA (exact everywhere within |dA| <= band)
								a0 = mem64[stack + frame.sa]
								a1 = mem64[stack + frame.band]
								invoke fm.cmp_gt
								if r0 ~= 0 then
									a0 = mem64[stack + frame.sa]
									a1 = mem64[stack + frame.pitch]
									invoke fm.sub
									mem64[stack + frame.sa] = r0
									mem64[stack + frame.da] = r0
								else
									a0 = mem64[stack + frame.sa]
									a1 = mem64[stack + frame.neg_band]
									invoke fm.cmp_lt
									if r0 ~= 0 then
										a0 = mem64[stack + frame.sa]
										a1 = mem64[stack + frame.pitch]
										invoke fm.add
										mem64[stack + frame.sa] = r0
										mem64[stack + frame.da] = r0
									elseif kind == 2 then
										// sdf_onion(|dA| - thick): unsigned BVH2 distance only (O(log T), skips O(T) GWN!)
										addr_stack @a0, frame.bvh_a
										addr_stack @a1, frame.pt
										invoke _eval_bvh_unsigned_dist
										mem64[stack + frame.sa] = r0
										mem64[stack + frame.da] = r0
									else
										addr_stack @a0, frame.bvh_a
										addr_stack @a1, frame.pt
										a2 = 0
										invoke msdf.bvh_eval
										mem64[stack + frame.sa] = r0
										mem64[stack + frame.da] = r0
									end
								end

								if kind == 2 then
									// sdf_onion(thick): |dA| - thick (da is already >= 0!)
									a0 = mem64[stack + frame.da]
									a1 = mem64[stack + frame.k_f]
									invoke fm.sub
								else
									// Advance 1-Lipschitz bound sb by 1 pitch toward 0
									a0 = mem64[stack + frame.sb]
									a1 = mem64[stack + frame.pitch]
									invoke fm.cmp_gt
									if r0 ~= 0 then
										a0 = mem64[stack + frame.sb]
										a1 = mem64[stack + frame.pitch]
										invoke fm.sub
										mem64[stack + frame.sb] = r0
									else
										a0 = mem64[stack + frame.sb]
										a1 = mem64[stack + frame.neg_pitch]
										invoke fm.cmp_lt
										if r0 ~= 0 then
											a0 = mem64[stack + frame.sb]
											a1 = mem64[stack + frame.pitch]
											invoke fm.add
											mem64[stack + frame.sb] = r0
										else
											t0 = 0
											mem64[stack + frame.sb] = t0
										end
									end

									// Exact early skips: CUT with dA >= 0 is always >= dA >= 0; UNION with dA < -band is always < -b_thresh < 0
									t0 = 0
									if kind == 1 then
										a0 = 0
										a1 = mem64[stack + frame.da]
										invoke fm.cmp_le
										t0 = r0
									else
										a0 = mem64[stack + frame.da]
										a1 = mem64[stack + frame.neg_band]
										invoke fm.cmp_lt
										t0 = r0
									end

									if t0 ~= 0 then
										r0 = mem64[stack + frame.da]
									else
										// Check if 1-Lipschitz bound sb already proves |dB| > |k| + pitch
										a0 = mem64[stack + frame.sb]
										a1 = mem64[stack + frame.b_thresh]
										invoke fm.cmp_gt
										if r0 ~= 0 then
											t0 = mem64[stack + frame.sb]
											mem64[stack + frame.db] = t0
										else
											a0 = mem64[stack + frame.sb]
											a1 = mem64[stack + frame.neg_b_thresh]
											invoke fm.cmp_lt
											if r0 ~= 0 then
												t0 = mem64[stack + frame.sb]
												mem64[stack + frame.db] = t0
											else
												addr_stack @a0, frame.bvh_b
												addr_stack @a1, frame.pt
												a2 = 0
												invoke msdf.bvh_eval
												mem64[stack + frame.sb] = r0
												mem64[stack + frame.db] = r0
											end
										end

										if kind == 0 then
											// sdf_union(A, B, k): smin(dA, dB, k)
											a0 = tv.BlendKind.SMOOTH
											a1 = mem64[stack + frame.da]
											a2 = mem64[stack + frame.db]
											a3 = mem64[stack + frame.k_f]
											a4 = 0
											a5 = 0
											invoke sdf._sdf_eval_blend
										else
											// sdf_cut(A, B, k): -smin(-dA, dB, k)
											a0 = mem64[stack + frame.da]
											invoke fm.neg
											a1 = r0
											a0 = tv.BlendKind.SMOOTH
											a2 = mem64[stack + frame.db]
											a3 = mem64[stack + frame.k_f]
											a4 = 0
											a5 = 0
											invoke sdf._sdf_eval_blend
											a0 := r0
											invoke fm.neg
										end
									end
								end

								a1 = r0
								idx = mem64[stack + frame.iz]
								t0 = mem64[stack + frame.plane_s]
								idx *= t0
								t0 = mem64[stack + frame.iy]
								t0 *= stride_y
								idx += t0
								t0 = mem64[stack + frame.ix]
								idx += t0
								idx <<= 3
								a0 = mem64[stack + frame.vals_p]
								mem64[a0 + idx] = a1

								t0 = mem64[stack + frame.ix]
								t0 += 1
								mem64[stack + frame.ix] = t0
								addr_stack @a2, frame.dims
								t1 = mem64[a2 + 0]
							end
							t0 = mem64[stack + frame.iy]
							t0 += 1
							mem64[stack + frame.iy] = t0
							addr_stack @a2, frame.dims
							t1 = mem64[a2 + 8]
						end
						t0 = mem64[stack + frame.iz]
						t0 += 1
						mem64[stack + frame.iz] = t0
						addr_stack @a2, frame.dims
						t1 = mem64[a2 + 16]
					end
				end

				// Free BVHs immediately after sampling loop
				t0 = mem64[stack + frame.has_bvh_b]
				if t0 ~= 0 then
					addr_stack @a0, frame.bvh_b
					invoke msdf.bvh_free
				end
				t0 = mem64[stack + frame.has_bvh_a]
				if t0 ~= 0 then
					addr_stack @a0, frame.bvh_a
					invoke msdf.bvh_free
				end

				// 4b. Enforce Q3 manifold sign topology before dual meshing (eliminates non-manifold pinches!)
				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					a0 = mem64[stack + frame.vals_p]
					addr_stack @a1, frame.dims
					invoke sdf.enforce_manifold_q3

					// 5. Surface Nets: emit 1 dual vertex per sign-changing cell (centroid of cell center), then build_dual_quads!
					t0 = mem32[mp + abi0.EditMesh.mat_rgba]
					mem64[stack + frame.m_rgba] = t0
					t0 = mem32[mp + abi0.EditMesh.mat_mr]
					mem64[stack + frame.m_mr] = t0

					a1 = mem64[stack + frame.n_cells]
					a1 >>= 1
					movi @t0, 8192
					if a1 <u t0 then
						a1 = t0
					end
					a2 = a1
					t0 = 3
					a2 *= t0
					addr_stack @a0, frame.tmp_m
					invoke em.init
					if r0 ~= 0 then
						mem64[stack + frame.rc] = r0
					else
					t0 = 0
					mem64[stack + frame.iz] = t0
					addr_stack @a2, frame.dims
					t1 = mem64[a2 + 16]
					t1 -= 1
					while t0 <u t1 do
						t0 = 0
						mem64[stack + frame.iy] = t0
						addr_stack @a2, frame.dims
						t1 = mem64[a2 + 8]
						t1 -= 1
						while t0 <u t1 do
							t0 = 0
							mem64[stack + frame.ix] = t0
							addr_stack @a2, frame.dims
							t1 = mem64[a2 + 0]
							t1 -= 1
							while t0 <u t1 do
								idx = mem64[stack + frame.iz]
								a0 = mem64[stack + frame.plane_s]
								idx *= a0
								a0 = mem64[stack + frame.iy]
								a0 *= stride_y
								idx += a0
								idx += t0

								// Check 8 corners of cell for sign change
								a0 = mem64[stack + frame.vals_p]
								a1 = idx
								a1 <<= 3
								t0 = mem64[a0 + a1]
								t0 >>= 63           // first corner sign
								a2 = t0             // mask of signs: track if any corner differs
								a3 = 0              // diff flag

								// Corner (1,0,0)
								a1 = idx
								a1 += 1
								a1 <<= 3
								t1 = mem64[a0 + a1]
								t1 >>= 63
								if t1 ~= a2 then
									a3 = 1
								end
								// Corner (0,1,0)
								a1 = idx
								a1 += stride_y
								a1 <<= 3
								t1 = mem64[a0 + a1]
								t1 >>= 63
								if t1 ~= a2 then
									a3 = 1
								end
								// Corner (1,1,0)
								a1 = idx
								a1 += stride_y
								a1 += 1
								a1 <<= 3
								t1 = mem64[a0 + a1]
								t1 >>= 63
								if t1 ~= a2 then
									a3 = 1
								end
								// Corner (0,0,1)
								t0 = mem64[stack + frame.plane_s]
								a1 = idx
								a1 += t0
								a1 <<= 3
								t1 = mem64[a0 + a1]
								t1 >>= 63
								if t1 ~= a2 then
									a3 = 1
								end
								// Corner (1,0,1)
								a1 = idx
								a1 += t0
								a1 += 1
								a1 <<= 3
								t1 = mem64[a0 + a1]
								t1 >>= 63
								if t1 ~= a2 then
									a3 = 1
								end
								// Corner (0,1,1)
								a1 = idx
								a1 += t0
								a1 += stride_y
								a1 <<= 3
								t1 = mem64[a0 + a1]
								t1 >>= 63
								if t1 ~= a2 then
									a3 = 1
								end
								// Corner (1,1,1)
								a1 = idx
								a1 += t0
								a1 += stride_y
								a1 += 1
								a1 <<= 3
								t1 = mem64[a0 + a1]
								t1 >>= 63
								if t1 ~= a2 then
									a3 = 1
								end

								if a3 ~= 0 then
									// Place dual vertex at cell center (ix+0.5, iy+0.5, iz+0.5)*pitch + bmin
									a0 = mem64[stack + frame.ix]
									invoke fm.from_i64
									a0 := r0
									movi @a1, fm.F64_HALF
									invoke fm.add
									a0 := r0
									a1 = mem64[stack + frame.pitch]
									invoke fm.mul
									addr_stack @a2, frame.bmin
									a0 := r0
									a1 = mem64[a2 + 0]
									invoke fm.add
									mem64[stack + frame.cx] = r0

									a0 = mem64[stack + frame.iy]
									invoke fm.from_i64
									a0 := r0
									movi @a1, fm.F64_HALF
									invoke fm.add
									a0 := r0
									a1 = mem64[stack + frame.pitch]
									invoke fm.mul
									addr_stack @a2, frame.bmin
									a0 := r0
									a1 = mem64[a2 + 8]
									invoke fm.add
									mem64[stack + frame.cy] = r0

									a0 = mem64[stack + frame.iz]
									invoke fm.from_i64
									a0 := r0
									movi @a1, fm.F64_HALF
									invoke fm.add
									a0 := r0
									a1 = mem64[stack + frame.pitch]
									invoke fm.mul
									addr_stack @a2, frame.bmin
									a0 := r0
									a1 = mem64[a2 + 16]
									invoke fm.add
									a3 = r0

									addr_stack @a0, frame.tmp_m
									a1 = mem64[stack + frame.cx]
									a2 = mem64[stack + frame.cy]
									invoke em.add_vertex
									a1 = r0
									a0 = mem64[stack + frame.vids_p]
									t0 = idx
									t0 <<= 2
									mem32[a0 + t0] = a1:32
								end

								t0 = mem64[stack + frame.ix]
								t0 += 1
								mem64[stack + frame.ix] = t0
								addr_stack @a2, frame.dims
								t1 = mem64[a2 + 0]
								t1 -= 1
							end
							t0 = mem64[stack + frame.iy]
							t0 += 1
							mem64[stack + frame.iy] = t0
							addr_stack @a2, frame.dims
							t1 = mem64[a2 + 8]
							t1 -= 1
						end
						t0 = mem64[stack + frame.iz]
						t0 += 1
						mem64[stack + frame.iz] = t0
						addr_stack @a2, frame.dims
						t1 = mem64[a2 + 16]
						t1 -= 1
					end

					a0 = mem64[stack + frame.vals_p]
					a1 = mem64[stack + frame.vids_p]
					addr_stack @a2, frame.dims
					addr_stack @a3, frame.tmp_m
					a4 = abi0.FaceTag.SIDE
					invoke sdf.build_dual_quads

					// Verify non-empty output
					addr_stack @a0, frame.tmp_m
					t0 = mem32[a0 + abi0.EditMesh.tri_count]
					if t0 == 0 then
						addr_stack @a0, frame.tmp_m
						invoke em.free
						t0 = abi0.REGI_ERR_INVAL
						mem64[stack + frame.rc] = t0
					else
						// Free previous owned, unshared, uncommitted MeshExtra before overwriting mp
						t0 = mem32[mp + abi0.EditMesh.flags]
						t1 = t0
						t1 &= abi0.MESH_FLAG_HAS_EXTRA
						if t1 ~= 0 then
							t1 = t0
							t1 &= (abi0.MESH_FLAG_BORROWED_EXTRA | abi0.MESH_FLAG_COMMITTED)
							if t1 == 0 then
								a3 = mem64[mp + abi0.EditMesh.name_off]
								if a3 ~= 0 then
									a0 = mem64[stack + frame.sess_p]
									if a0 ~= 0 then
										t1 = mem32[a0 + EvalSession.alloc_count]
										a0 = mem64[a0 + EvalSession.alloc_ptr]
										if a0 ~= 0 then
											t0 = 0
											while t0 <u t1 do
												a1 = t0
												a1 <<= 3
												a1 = mem64[a0 + a1]
												if a1 ~= 0 then
													if a1 ~= mp then
														a2 = mem32[a1 + abi0.EditMesh.flags]
														a2 &= abi0.MESH_FLAG_HAS_EXTRA
														if a2 ~= 0 then
															a2 = mem64[a1 + abi0.EditMesh.name_off]
															if a2 == a3 then
																a3 = 0
																break
															end
														end
													end
												end
												t0 += 1
											end
										end
									end
									if a3 ~= 0 then
										a0 = a3
										invoke _eval_free_extra
									end
								end
							end
						end

						a0 = mp
						invoke em.free
						a0 = mp
						addr_stack @a1, frame.tmp_m
						a2 = abi0.EditMesh.SIZE
						invoke mem.copy
						t0 = mem64[stack + frame.m_rgba]
						mem32[mp + abi0.EditMesh.mat_rgba] = t0:32
						t0 = mem64[stack + frame.m_mr]
						mem32[mp + abi0.EditMesh.mat_mr] = t0:32
					end
				end
				end

				a0 = mem64[stack + frame.vals_p]
				a1 = mem64[stack + frame.grid_sz]
				invoke vm.free
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- Wave 5C Level-0 Helper: Parse Mesh Primitive Constructor, load(), or Existing Mesh Clone ----
// _eval_prim_or_ident(arg0=*EvalSession, arg1=*StoreTx, arg2=*EvalCur, arg3=*EditMesh mp, arg4=*u64 intent_p) -> (ret0=status, ret1=ekind)
align 4
_eval_prim_or_ident:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(kw_p: u64, kw_l: u64, arg_v0: u64, arg_v1: u64, arg_v2: u64, arg_v3: u64, arg_cnt: u64, arg_seg: u64, key_p: u64, key_l: u64, tmp_a: u64, tmp_b: u64, prim_id: i64, io_len: u64, io_msz: u64, io_p: u64, status: i64, ekind: u64), align 16
			let sess @ abi.s0, tx @ abi.s1, curp @ abi.s2, mp @ abi.s3, intentp @ abi.s4
			sess = a0
			tx = a1
			curp = a2
			mp = a3
			intentp = a4
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0

			a0 = curp
			invoke _cur_skip_ws
			a0 = curp
			invoke _cur_scan_ident
			if r1 == 0 then
				t0 = abi0.REGI_ERR_PARSE
				mem64[stack + frame.status] = t0
			else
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
						else
							a0 = mem64[curp + EvalCur.src]
							a1 = mem8[a0 + t0]
							if a1 ~= '"' then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
							else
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
								else
									a2 = t0
									a1 = mem64[stack + frame.tmp_a]
									a2 -= a1
									t0 += 1
									mem64[curp + EvalCur.pos] = t0
									mem64[stack + frame.tmp_b] = a2
									a0 = curp
									invoke _cur_skip_ws
									t0 = mem64[curp + EvalCur.pos]
									t1 = mem64[curp + EvalCur.len]
									a1 = 0
									if t0 <u t1 then
										a0 = mem64[curp + EvalCur.src]
										a1 = mem8[a0 + t0]
									end
									if a1 ~= ')' then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
									else
										t0 += 1
										mem64[curp + EvalCur.pos] = t0
										a1 = mem64[curp + EvalCur.src]
										t0 = mem64[stack + frame.tmp_a]
										a1 += t0
										a2 = mem64[stack + frame.tmp_b]
										a0 = a1
										a1 = a2
										addr @a2, load_suffixes
										invoke match_suffix
										t0 = r0
										a1 = mem64[curp + EvalCur.src]
										t1 = mem64[stack + frame.tmp_a]
										a1 += t1
										a2 = mem64[stack + frame.tmp_b]
										if t0 == 0 then
											movi @a0, sys.AT_FDCWD
											a3 = mp
											invoke iglb.load_file_jailed
											if r0 ~= 0 then
												mem64[stack + frame.status] = r0
												t0 = 2
												mem64[stack + frame.ekind] = t0
											else
												t0 = mem32[mp + abi0.EditMesh.flags]
												movi @t1, 0xFFFFFFF7        // clear MESH_FLAG_BORROWED_EXTRA
												t0 &= t1
												mem32[mp + abi0.EditMesh.flags] = t0:32
											end
										else
											mem64[stack + frame.arg_v0] = t0
											movi @a0, sys.AT_FDCWD
											movi @a3, MESH_INPUT_BYTES
											addr_stack @a4, frame.io_len
											addr_stack @a5, frame.io_msz
											invoke iou.read_file_jailed
											if r0 == 0 then
												t0 = abi0.REGI_ERR_IO
												mem64[stack + frame.status] = t0
												t0 = 2
												mem64[stack + frame.ekind] = t0
											else
												mem64[stack + frame.io_p] = r0
												a0 := r0
												a1 = mem64[stack + frame.io_len]
												a2 = mp
												t0 = mem64[stack + frame.arg_v0]
												if t0 == 1 then
													invoke imesh.import_obj
												elseif t0 == 2 then
													invoke imesh.import_stl
												elseif t0 == 3 then
													invoke cmod.import_model
												else
													movi @a3, MESH_INPUT_BYTES
													invoke cpack.import_pack_model
												end
												mem64[stack + frame.arg_v1] = r0
												a0 = mem64[stack + frame.io_p]
												a1 = mem64[stack + frame.io_msz]
												invoke vm.free
												r0 = mem64[stack + frame.arg_v1]
												if r0 ~= abi0.REGI_OK then
													mem64[stack + frame.status] = r0
													t0 = 2
													mem64[stack + frame.ekind] = t0
												end
											end
										end
										t0 = mem64[stack + frame.status]
										if t0 == 0 then
											t0 = abi0.MeshIntent.GENERAL
											mem64[intentp] = t0
										end
									end
								end
							end
						end
					else
						a0 = mem64[stack + frame.kw_p]
						a1 = mem64[stack + frame.kw_l]
						invoke _classify_prim
						if r0 <s 0 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.status] = t0
						else
							mem64[stack + frame.prim_id] = r0
							if r0 == 24 then
								// stroke_pts(x0,y0,z0,r0, x1,y1,z1,r1, ... [, closed:1, sides:8])
								a0 = sess
								a1 = curp
								a2 = mp
								invoke _eval_make_stroke_pts
								mem64[stack + frame.status] = r0
								mem64[stack + frame.ekind] = r1
							elseif r0 == 25 then
								// fluid_sim(dim [, steps [, iso]])
								a0 = sess
								a1 = curp
								a2 = mp
								invoke _eval_make_fluid_sim
								mem64[stack + frame.status] = r0
								mem64[stack + frame.ekind] = r1
							elseif r0 == 26 then
								// terrain(sx, sy, height [, res:32, scale:1, seed:42, octaves:4, falloff:0])
								a0 = sess
								a1 = curp
								a2 = mp
								invoke _eval_make_terrain_prim
								mem64[stack + frame.status] = r0
								mem64[stack + frame.ekind] = r1
							elseif r0 == 27 then
								// icosphere(r [, subdiv:2])
								a0 = sess
								a1 = curp
								a2 = mp
								invoke _eval_make_ico_prim
								mem64[stack + frame.status] = r0
								mem64[stack + frame.ekind] = r1
							elseif r0 == 28 then
								// arc_tube(r [, bend:R, deg:90, seg:12, arc_seg:16])
								a0 = sess
								a1 = curp
								a2 = mp
								invoke _eval_make_arc_tube_prim
								mem64[stack + frame.status] = r0
								mem64[stack + frame.ekind] = r1
							elseif r0 == 17 then
								// revolve([(r0,z0), (r1,z1), ...][, seg:N])
								a0 = sess
								a1 = curp
								addr_stack @a2, frame.io_p
								addr_stack @a3, frame.io_len
								addr_stack @a4, frame.io_msz
								invoke _eval_parse_pts2d
								if r0 ~= 0 then
									mem64[stack + frame.status] = r0
									mem64[stack + frame.ekind] = r1
								else
									t0 = 24
									mem64[stack + frame.arg_seg] = t0
									a0 = curp
									invoke _cur_skip_ws
									t0 = mem64[curp + EvalCur.pos]
									t1 = mem64[curp + EvalCur.len]
									a1 = 0
									if t0 <u t1 then
										a0 = mem64[curp + EvalCur.src]
										a1 = mem8[a0 + t0]
									end
									if a1 == ',' then
										t0 += 1
										mem64[curp + EvalCur.pos] = t0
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
												t0 = mem64[stack + frame.tmp_a]
												mem64[curp + EvalCur.pos] = t0
											end
										end
										a0 = sess
										a1 = curp
										invoke _eval_expr_dimless
										if r1 ~= 0 then
											mem64[stack + frame.status] = r1
										else
											a0 := r0
											invoke fm.to_i64_trunc
											if r0 <s 3 then
												r0 = 3
											elseif r0 >s 128 then
												r0 = 128
											end
											mem64[stack + frame.arg_seg] = r0
										end
									end
									t0 = mem64[stack + frame.status]
									if t0 == 0 then
										a0 = curp
										invoke _cur_skip_ws
										t0 = mem64[curp + EvalCur.pos]
										t1 = mem64[curp + EvalCur.len]
										a1 = 0
										if t0 <u t1 then
											a0 = mem64[curp + EvalCur.src]
											a1 = mem8[a0 + t0]
										end
										if a1 ~= ')' then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										else
											t0 += 1
											mem64[curp + EvalCur.pos] = t0
											a0 = mp
											a1 = mem64[stack + frame.io_p]
											a2 = mem64[stack + frame.io_len]
											a3 = mem64[stack + frame.arg_seg]
											invoke em.make_revolve
											if r0 ~= abi0.REGI_OK then
												mem64[stack + frame.status] = r0
												t0 = 2
												mem64[stack + frame.ekind] = t0
											end
										end
									end
									a0 = mem64[stack + frame.io_p]
									if a0 ~= 0 then
										a1 = mem64[stack + frame.io_msz]
										invoke vm.free
									end
								end
							elseif r0 == 18 then
								// extrude2d([(x0,y0), (x1,y1), ...], h)
								a0 = sess
								a1 = curp
								addr_stack @a2, frame.io_p
								addr_stack @a3, frame.io_len
								addr_stack @a4, frame.io_msz
								invoke _eval_parse_pts2d
								if r0 ~= 0 then
									mem64[stack + frame.status] = r0
									mem64[stack + frame.ekind] = r1
								else
									a0 = curp
									invoke _cur_skip_ws
									t0 = mem64[curp + EvalCur.pos]
									t1 = mem64[curp + EvalCur.len]
									a1 = 0
									if t0 <u t1 then
										a0 = mem64[curp + EvalCur.src]
										a1 = mem8[a0 + t0]
									end
									if a1 ~= ',' then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
									else
										t0 += 1
										mem64[curp + EvalCur.pos] = t0
										// Allow optional h: prefix
										a0 = curp
										invoke _cur_skip_ws
										t0 = mem64[curp + EvalCur.pos]
										mem64[stack + frame.tmp_a] = t0
										a0 = curp
										invoke _cur_scan_ident
										if r1 >u 0 then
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
												t0 = mem64[stack + frame.tmp_a]
												mem64[curp + EvalCur.pos] = t0
											end
										end
										a0 = sess
										a1 = curp
										invoke _eval_expr_len
										if r1 ~= 0 then
											mem64[stack + frame.status] = r1
											t0 = abi0.REGI_ERR_INVAL
											if r1 == t0 then
												t0 = 1
												mem64[stack + frame.ekind] = t0
											end
										else
											mem64[stack + frame.arg_v0] = r0
											a0 = curp
											invoke _cur_skip_ws
											t0 = mem64[curp + EvalCur.pos]
											t1 = mem64[curp + EvalCur.len]
											a1 = 0
											if t0 <u t1 then
												a0 = mem64[curp + EvalCur.src]
												a1 = mem8[a0 + t0]
											end
											if a1 ~= ')' then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.status] = t0
											else
												t0 += 1
												mem64[curp + EvalCur.pos] = t0
												a0 = mp
												a1 = mem64[stack + frame.io_p]
												a2 = mem64[stack + frame.io_len]
												a3 = mem64[stack + frame.arg_v0]
												invoke em.make_extrude2d
												if r0 ~= abi0.REGI_OK then
													mem64[stack + frame.status] = r0
													t0 = 2
													mem64[stack + frame.ekind] = t0
												end
											end
										end
									end
									a0 = mem64[stack + frame.io_p]
									if a0 ~= 0 then
										a1 = mem64[stack + frame.io_msz]
										invoke vm.free
									end
								end
							else
								// Standard positional + named kwarg primitive parser
								t0 = 0
								mem64[stack + frame.arg_cnt] = t0
								mem64[stack + frame.arg_v0] = t0
								mem64[stack + frame.arg_v1] = t0
								mem64[stack + frame.arg_v2] = t0
								mem64[stack + frame.arg_v3] = t0
								mem64[stack + frame.arg_seg] = t0
								mem64[stack + frame.tmp_b] = t0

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
											t0 = mem64[stack + frame.tmp_a]
											mem64[curp + EvalCur.pos] = t0
											t0 = 0
											mem64[stack + frame.key_p] = t0
											mem64[stack + frame.key_l] = t0
										end
									end

									t0 = mem64[stack + frame.key_l]
									if t0 >u 0 then
										a0 = mem64[stack + frame.prim_id]
										a1 = mem64[stack + frame.key_p]
										a2 = t0
										invoke _resolve_prim_kwarg
										if r0 <s 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
											break
										end
										mem64[stack + frame.tmp_a] = r0
									else
										t0 = mem64[stack + frame.arg_cnt]
										// For gear(teeth, module, h, bore_r), 4th positional maps to slot 4 (bore)!
										a1 = t0
										if a1 == 3 then
											t1 = mem64[stack + frame.prim_id]
											if t1 == 15 then
												a1 = 4
											end
										end
										mem64[stack + frame.tmp_a] = a1
										t0 += 1
										mem64[stack + frame.arg_cnt] = t0
									end

									t0 = mem64[stack + frame.tmp_a]
									if t0 == 3 then
										// seg: / segments: (dimensionless integer)
										a0 = sess
										a1 = curp
										invoke _eval_expr_dimless
										if r1 ~= 0 then
											mem64[stack + frame.status] = r1
											t0 = abi0.REGI_ERR_INVAL
											if r1 == t0 then
												t0 = 1
												mem64[stack + frame.ekind] = t0
											end
											break
										end
										a0 := r0
										invoke fm.to_i64_trunc
										t1 = mem64[stack + frame.prim_id]
										if t1 >=s 14 then
											if r0 <s 3 then
												r0 = 3
											elseif r0 >s 128 then
												r0 = 128
											end
										else
											if r0 <s 6 then
												r0 = 6
											elseif r0 >s 64 then
												r0 = 64
											end
										end
										mem64[stack + frame.arg_seg] = r0
									else
										// Dimensionless slots: helix(turns=2), cloth_drape(steps=2), gear(teeth=0)!
										a2 = 0
										t1 = mem64[stack + frame.prim_id]
										if t0 == 2 then
											if t1 == 7 then
												a2 = 1
											elseif t1 == 12 then
												a2 = 1
											end
										elseif t0 == 0 then
											if t1 == 15 then
												a2 = 1
											end
										end
										a0 = sess
										a1 = curp
										if a2 ~= 0 then
											invoke _eval_expr_dimless
										else
											invoke _eval_expr_len
										end
										if r1 ~= 0 then
											mem64[stack + frame.status] = r1
											t0 = abi0.REGI_ERR_INVAL
											if r1 == t0 then
												t0 = 1
												mem64[stack + frame.ekind] = t0
											end
											break
										end
										t0 = mem64[stack + frame.tmp_a]
										match t0
											when 0 then
												mem64[stack + frame.arg_v0] = r0
											when 1 then
												mem64[stack + frame.arg_v1] = r0
											when 2 then
												mem64[stack + frame.arg_v2] = r0
											when 4 then
												mem64[stack + frame.arg_v3] = r0
										end
									end
									t0 = mem64[stack + frame.tmp_b]
									t0 += 1
									mem64[stack + frame.tmp_b] = t0
								until t0 >u 8

								t0 = mem64[stack + frame.status]
								if t0 == 0 then
									t0 = mem64[stack + frame.prim_id]
									match t0
										when 0 then
											a0 = mp
											a1 = mem64[stack + frame.arg_v0]
											a2 = mem64[stack + frame.arg_v1]
											a3 = mem64[stack + frame.arg_v2]
											invoke em.make_box
										when 1 then
											a0 = mp
											a1 = mem64[stack + frame.arg_v0]
											a2 = mem64[stack + frame.arg_v1]
											a3 = mem64[stack + frame.arg_seg]
											if a3 == 0 then
												a3 = 24
											end
											invoke em.make_cylinder
										when 2 then
											a0 = mp
											a1 = mem64[stack + frame.arg_v0]
											a2 = mem64[stack + frame.arg_v1]
											a3 = mem64[stack + frame.arg_seg]
											if a3 == 0 then
												a3 = 24
											end
											invoke em.make_cone
										when 3 then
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
											invoke em.make_sphere
										when 4 then
											a0 = mp
											a1 = mem64[stack + frame.arg_v0]
											a2 = mem64[stack + frame.arg_v1]
											invoke em.make_plane
										when 5 then
											a0 = mp
											a1 = 0
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = 0
											invoke _eval_make_sdf_prim
										when 6 then
											a0 = mp
											a1 = 1
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = mem64[stack + frame.arg_v2]
											invoke _eval_make_sdf_prim
										when 7 then
											a0 = mp
											a1 = 2
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = mem64[stack + frame.arg_v2]
											invoke _eval_make_sdf_prim
										when 8 then
											a0 = mp
											a1 = 3
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = mem64[stack + frame.arg_v2]
											invoke _eval_make_sdf_prim
										when 9 then
											a0 = mp
											a1 = 4
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = mem64[stack + frame.arg_v2]
											invoke _eval_make_sdf_prim
										when 10 then
											a0 = mp
											a1 = 0
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = mem64[stack + frame.arg_v2]
											invoke _eval_make_m7_prim
										when 11 then
											a0 = mp
											a1 = 1
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = mem64[stack + frame.arg_v2]
											invoke _eval_make_m7_prim
										when 12 then
											a0 = mp
											a1 = 2
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = mem64[stack + frame.arg_v2]
											invoke _eval_make_m7_prim
										when 13 then
											a0 = mp
											a1 = 3
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = 0
											invoke _eval_make_m7_prim
										when 14 then
											a0 = mp
											a1 = mem64[stack + frame.arg_v0]
											a2 = mem64[stack + frame.arg_v1]
											a3 = mem64[stack + frame.arg_v2]
											a4 = mem64[stack + frame.arg_seg]
											if a4 == 0 then
												a4 = 24
											end
											invoke em.make_pipe
										when 15 then
											a0 = mem64[stack + frame.arg_v0]
											invoke fm.to_i64_trunc
											if r0 <s 0 then
												r0 = 0
											end
											a1 = r0
											a0 = mp
											a2 = mem64[stack + frame.arg_v1]
											a3 = mem64[stack + frame.arg_v2]
											a4 = mem64[stack + frame.arg_v3]
											invoke em.make_gear
										when 16 then
											a0 = mp
											a1 = mem64[stack + frame.arg_v0]
											a2 = mem64[stack + frame.arg_v1]
											a3 = mem64[stack + frame.arg_v2]
											a4 = mem64[stack + frame.arg_seg]
											if a4 == 0 then
												a4 = 24
											end
											invoke em.make_loft
										when 19 then
											a0 = mp
											a1 = 5
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = mem64[stack + frame.arg_v2]
											invoke _eval_make_sdf_prim
										when 20 then
											a0 = mp
											a1 = 6
											a2 = mem64[stack + frame.arg_v0]
											a3 = 0
											a4 = 0
											invoke _eval_make_sdf_prim
										when 21 then
											a0 = mp
											a1 = 7
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = 0
											invoke _eval_make_sdf_prim
										when 22 then
											a0 = mp
											a1 = 8
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = mem64[stack + frame.arg_v2]
											invoke _eval_make_sdf_prim
										else
											// 23: sdf.capsule(r, h)
											a0 = mp
											a1 = 9
											a2 = mem64[stack + frame.arg_v0]
											a3 = mem64[stack + frame.arg_v1]
											a4 = 0
											invoke _eval_make_sdf_prim
									end
									if r0 ~= abi0.REGI_OK then
										mem64[stack + frame.status] = r0
										t0 = 2
										mem64[stack + frame.ekind] = t0
									end
								end
							end
						end
					end
				else
					// Clone existing named or _local mesh
					a0 = sess
					a1 = tx
					a2 = mem64[stack + frame.kw_p]
					a3 = mem64[stack + frame.kw_l]
					invoke _eval_find_mesh
					if r0 == 0 then
						t0 = abi0.REGI_ERR_INVAL
						mem64[stack + frame.status] = t0
						t0 = 1
						mem64[stack + frame.ekind] = t0
					else
						a1 = r0
						a0 = mp
						invoke em.clone
						if r0 ~= abi0.REGI_OK then
							mem64[stack + frame.status] = r0
							t0 = 2
							mem64[stack + frame.ekind] = t0
						else
							// Freshly cloned mesh is NOT committed yet; mark borrowed MeshExtra if HAS_EXTRA!
							t0 = mem32[mp + abi0.EditMesh.flags]
							movi @t1, 0xFFFFFFFB        // clear MESH_FLAG_COMMITTED
							t0 &= t1
							t1 = t0
							t1 &= abi0.MESH_FLAG_HAS_EXTRA
							if t1 ~= 0 then
								t0 |= abi0.MESH_FLAG_BORROWED_EXTRA
							end
							mem32[mp + abi0.EditMesh.flags] = t0:32
						end
					end
				end
			end

			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// ---- Wave 5C Level-1 Helper: Dispatch Any Non-CSG Pipe Operation (after '(' consumed, before ')') ----
// _eval_pipe_op_non_csg(arg0=*EvalSession, arg1=*StoreTx, arg2=*EvalCur, arg3=*EditMesh mp, arg4=*u64 intent_p, arg5=*u64 kw_span{p,l}) -> (ret0=status, ret1=ekind)
align 4
_eval_pipe_op_non_csg:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(kwsp: u64, kwp: u64, kwl: u64, st: i64, ek: u64), align 16
			let sess @ abi.s0, tx @ abi.s1, curp @ abi.s2, mp @ abi.s3, intentp @ abi.s4
			sess = a0
			tx = a1
			curp = a2
			mp = a3
			intentp = a4
			mem64[stack + frame.kwsp] = a5
			t0 = mem64[a5 + 0]
			mem64[stack + frame.kwp] = t0
			t0 = mem64[a5 + 8]
			mem64[stack + frame.kwl] = t0
			t0 = 0
			mem64[stack + frame.st] = t0
			mem64[stack + frame.ek] = t0

			// 0. solidify(thickness)
			a0 = mem64[stack + frame.kwp]
			a1 = mem64[stack + frame.kwl]
			addr @a2, s_kw_solidify
			a3 = 8
			invoke _span_eq_lit
			if r0 ~= 0 then
				a0 = sess
				a1 = curp
				a2 = mp
				invoke _eval_op_solidify
				mem64[stack + frame.st] = r0
				mem64[stack + frame.ek] = r1
			else
				// 0b. radial(count [, deg:360, axis:z])
				a0 = mem64[stack + frame.kwp]
				a1 = mem64[stack + frame.kwl]
				addr @a2, s_kw_radial
				a3 = 6
				invoke _span_eq_lit
				if r0 ~= 0 then
					a0 = sess
					a1 = curp
					a2 = mp
					invoke _eval_op_radial
					mem64[stack + frame.st] = r0
					mem64[stack + frame.ek] = r1
				else
					a0 = sess
					a1 = tx
					a2 = curp
					a3 = mp
					a4 = intentp
					a5 = mem64[stack + frame.kwsp]
					invoke _eval_pipe_op_non_csg_base
					mem64[stack + frame.st] = r0
					mem64[stack + frame.ek] = r1
				end
			end
			r0 = mem64[stack + frame.st]
			r1 = mem64[stack + frame.ek]
		end
		ret
	end

// _eval_pipe_op_non_csg_base: full legacy non-CSG modifier chain (bevel/shell/mirror/...)
align 4
_eval_pipe_op_non_csg_base:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tmp_mesh: u8[96], kw_p: u64, kw_l: u64, arg_v0: u64, arg_v1: u64, arg_v2: u64, arg_cnt: u64, tmp_a: u64, tmp_b: u64, status: i64, ekind: u64, bev_desc: u8[16], sel_p: u64, sel_l: u64), align 16
			let sess @ abi.s0, tx @ abi.s1, curp @ abi.s2, mp @ abi.s3, intentp @ abi.s4
			sess = a0
			tx = a1
			curp = a2
			mp = a3
			intentp = a4
			t0 = mem64[a5 + 0]
			mem64[stack + frame.kw_p] = t0
			t0 = mem64[a5 + 8]
			mem64[stack + frame.kw_l] = t0
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0

			// 1. bevel(w)
			a0 = mem64[stack + frame.kw_p]
			a1 = mem64[stack + frame.kw_l]
			addr @a2, s_kw_bevel
			a3 = 5
			invoke _span_eq_lit
			if r0 ~= 0 then
				// Detect optional semantic selector: bevel(top|bottom|side|sharp|all, w [, seg:N])
				t0 = mem64[curp + EvalCur.pos]
				mem64[stack + frame.tmp_a] = t0
				a0 = curp
				invoke _cur_skip_ws
				t0 = 0
				mem64[stack + frame.sel_l] = t0
				t0 = mem64[curp + EvalCur.pos]
				t1 = mem64[curp + EvalCur.len]
				a1 = 0
				if t0 <u t1 then
					a0 = mem64[curp + EvalCur.src]
					a1 = mem8[a0 + t0]
				end
				if a1 == '"' then
					a0 = curp
					invoke _cur_scan_str
					mem64[stack + frame.sel_p] = r0
					mem64[stack + frame.sel_l] = r1
				elseif a1 ~= 0 then
					a0 = curp
					invoke _cur_scan_ident
					mem64[stack + frame.sel_p] = r0
					mem64[stack + frame.sel_l] = r1
				end
				t0 = 0
				mem64[stack + frame.arg_v0] = t0
				t0 = mem64[stack + frame.sel_l]
				if t0 >u 0 then
					a0 = mem64[stack + frame.sel_p]
					a1 = t0
					invoke _cad_bevel_sel
					if r0 >=s 0 then
						mem64[stack + frame.arg_v1] = r0
						a0 = curp
						invoke _cur_skip_ws
						t0 = mem64[curp + EvalCur.pos]
						t1 = mem64[curp + EvalCur.len]
						a1 = 0
						if t0 <u t1 then
							a0 = mem64[curp + EvalCur.src]
							a1 = mem8[a0 + t0]
						end
						if a1 == ',' then
							t0 = 1
							mem64[stack + frame.arg_v0] = t0
						end
					end
				end
				t0 = mem64[stack + frame.arg_v0]
				if t0 ~= 0 then
					// Semantic selected bevel via cad_ops.mesh_bevel_selected
					addr_stack @a0, frame.bev_desc
					t0 = mem64[stack + frame.arg_v1]
					mem32[a0 + cad_ops.BevelSelDesc.selector] = t0:32
					t0 = 1
					mem32[a0 + cad_ops.BevelSelDesc.segs] = t0:32
					a0 = curp
					a1 = ','
					invoke _cur_consume_char
					if r0 == 0 then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.status] = t0
					else
						a0 = sess
						a1 = curp
						invoke _eval_expr_len
						if r1 ~= 0 then
							mem64[stack + frame.status] = r1
							t0 = abi0.REGI_ERR_INVAL
							if r1 == t0 then
								t0 = 1
								mem64[stack + frame.ekind] = t0
							end
						else
							addr_stack @a1, frame.bev_desc
							mem64[a1 + cad_ops.BevelSelDesc.width] = r0
							a0 = curp
							invoke _cur_skip_ws
							t0 = mem64[curp + EvalCur.pos]
							t1 = mem64[curp + EvalCur.len]
							a1 = 0
							if t0 <u t1 then
								a0 = mem64[curp + EvalCur.src]
								a1 = mem8[a0 + t0]
							end
							if a1 == ',' then
								a0 = curp
								a1 = ','
								invoke _cur_consume_char
								a0 = curp
								invoke _cur_skip_ws
								a0 = curp
								invoke _cur_scan_ident
								if r1 == 0 then
									t0 = abi0.REGI_ERR_PARSE
									mem64[stack + frame.status] = t0
								else
									mem64[stack + frame.sel_p] = r0
									mem64[stack + frame.sel_l] = r1
									a0 := r0
									a1 := r1
									addr @a2, s_kw_seg
									a3 = 3
									invoke _span_eq_lit
									if r0 == 0 then
										a0 = mem64[stack + frame.sel_p]
										a1 = mem64[stack + frame.sel_l]
										addr @a2, s_kw_segments
										a3 = 8
										invoke _span_eq_lit
									end
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
									else
										a0 = curp
										a1 = ':'
										invoke _cur_consume_char
										if r0 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										else
											a0 = sess
											a1 = curp
											invoke _eval_expr_dimless
											if r1 ~= 0 then
												mem64[stack + frame.status] = r1
											else
												t0 = r0
												movi @t1, 0x7FF0000000000000
												t0 &= t1
												if t0 == t1 then
													t0 = abi0.REGI_ERR_INVAL
													mem64[stack + frame.status] = t0
												else
													a0 := r0
													invoke fm.to_i64_trunc
													movi @t1, 0xFFFFFFFF
													if r0 <s 1 then
														t0 = abi0.REGI_ERR_INVAL
														mem64[stack + frame.status] = t0
													elseif r0 >u t1 then
														t0 = abi0.REGI_ERR_INVAL
														mem64[stack + frame.status] = t0
													else
														addr_stack @a1, frame.bev_desc
														t0 = r0
														mem32[a1 + cad_ops.BevelSelDesc.segs] = t0:32
													end
												end
											end
										end
									end
								end
							end
							t0 = mem64[stack + frame.status]
							if t0 == 0 then
								a0 = mp
								addr_stack @a1, frame.bev_desc
								addr_stack @a2, frame.tmp_mesh
								invoke cad_ops.mesh_bevel_selected
								if r0 ~= abi0.REGI_OK then
									mem64[stack + frame.status] = r0
									t0 = 2
									mem64[stack + frame.ekind] = t0
								else
									a0 = mp
									invoke em.free
									a0 = mp
									addr_stack @a1, frame.tmp_mesh
									a2 = abi0.EditMesh.SIZE
									invoke mem.copy
								end
							end
						end
					end
				else
					// Bare numeric bevel(w) -> unchanged csg.bevel
					t0 = mem64[stack + frame.tmp_a]
					mem64[curp + EvalCur.pos] = t0
					a0 = sess
					a1 = curp
					invoke _eval_expr_len
					if r1 ~= 0 then
						mem64[stack + frame.status] = r1
						t0 = abi0.REGI_ERR_INVAL
						if r1 == t0 then
							t0 = 1
							mem64[stack + frame.ekind] = t0
						end
					else
						a1 = r0
						a0 = mp
						addr_stack @a2, frame.tmp_mesh
						invoke csg.bevel
						if r0 ~= abi0.REGI_OK then
							mem64[stack + frame.status] = r0
							t0 = 2
							mem64[stack + frame.ekind] = t0
						else
							a0 = mp
							invoke em.free
							a0 = mp
							addr_stack @a1, frame.tmp_mesh
							a2 = abi0.EditMesh.SIZE
							invoke mem.copy
						end
					end
				end
			else
				// 2. shell(t)
				a0 = mem64[stack + frame.kw_p]
				a1 = mem64[stack + frame.kw_l]
				addr @a2, s_kw_shell
				a3 = 5
				invoke _span_eq_lit
				if r0 ~= 0 then
					a0 = sess
					a1 = curp
					invoke _eval_expr_len
					if r1 ~= 0 then
						mem64[stack + frame.status] = r1
						t0 = abi0.REGI_ERR_INVAL
						if r1 == t0 then
							t0 = 1
							mem64[stack + frame.ekind] = t0
						end
					else
						a1 = r0
						a0 = mp
						addr_stack @a2, frame.tmp_mesh
						invoke csg.shell
						if r0 ~= abi0.REGI_OK then
							mem64[stack + frame.status] = r0
							t0 = 2
							mem64[stack + frame.ekind] = t0
						else
							a0 = mp
							invoke em.free
							a0 = mp
							addr_stack @a1, frame.tmp_mesh
							a2 = abi0.EditMesh.SIZE
							invoke mem.copy
						end
					end
				else
					// 3. mirror([axis:]x|y|z|xy|...) -> mods.mirror_mesh(mp, mask)
					a0 = mem64[stack + frame.kw_p]
					a1 = mem64[stack + frame.kw_l]
					addr @a2, s_kw_mirror
					a3 = 6
					invoke _span_eq_lit
					if r0 ~= 0 then
						t0 = 1                      // default X (bit 0)
						mem64[stack + frame.arg_v0] = t0
						a0 = curp
						invoke _cur_skip_ws
						t0 = mem64[curp + EvalCur.pos]
						t1 = mem64[curp + EvalCur.len]
						a1 = 0
						if t0 <u t1 then
							a0 = mem64[curp + EvalCur.src]
							a1 = mem8[a0 + t0]
						end
						if a1 ~= ')' then
							a0 = curp
							invoke _cur_scan_ident
							if r1 == 0 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
							else
								mem64[stack + frame.tmp_a] = r0
								mem64[stack + frame.tmp_b] = r1
								a0 := r0
								a1 := r1
								addr @a2, s_kw_axis
								a3 = 4
								invoke _span_eq_lit
								if r0 ~= 0 then
									a0 = curp
									invoke _cur_skip_ws
									t0 = mem64[curp + EvalCur.pos]
									t1 = mem64[curp + EvalCur.len]
									a1 = 0
									if t0 <u t1 then
										a0 = mem64[curp + EvalCur.src]
										a1 = mem8[a0 + t0]
									end
									if a1 ~= ':' then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
									else
										t0 += 1
										mem64[curp + EvalCur.pos] = t0
										a0 = curp
										invoke _cur_skip_ws
										a0 = curp
										invoke _cur_scan_ident
										mem64[stack + frame.tmp_a] = r0
										mem64[stack + frame.tmp_b] = r1
										if r1 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										end
									end
								end
								t0 = mem64[stack + frame.status]
								if t0 == 0 then
									a0 = mem64[stack + frame.tmp_a]
									a1 = mem64[stack + frame.tmp_b]
									t0 = 0
									t1 = 0
									while t0 <u a1 do
										a2 = mem8[a0 + t0]
										match a2
											when 'x', 'X' then
												t1 |= 1
											when 'y', 'Y' then
												t1 |= 2
											when 'z', 'Z' then
												t1 |= 4
											else
												t1 = 0
												break
										end
										t0 += 1
									end
									if t1 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
									else
										mem64[stack + frame.arg_v0] = t1
									end
								end
							end
						end
						t0 = mem64[stack + frame.status]
						if t0 == 0 then
							a0 = mods.ModKind.MIRROR
							a1 = mp
							a2 = 0
							a3 = 0
							a4 = mem64[stack + frame.arg_v0]
							invoke mods.apply_mesh
							if r0 ~= abi0.REGI_OK then
								mem64[stack + frame.status] = r0
								t0 = 2
								mem64[stack + frame.ekind] = t0
							end
						end
					else
						// 4. bend(angle) -> _eval_bend_mesh(mp, angle_rad)
						a0 = mem64[stack + frame.kw_p]
						a1 = mem64[stack + frame.kw_l]
						addr @a2, s_kw_bend
						a3 = 4
						invoke _span_eq_lit
						if r0 ~= 0 then
							a0 = sess
							a1 = curp
							invoke _eval_expr_deg
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								t0 = abi0.REGI_ERR_INVAL
								if r1 == t0 then
									t0 = 1
									mem64[stack + frame.ekind] = t0
								end
							else
								a0 := r0
								movi @a1, fm.F64_DEG_TO_RAD
								invoke fm.mul
								a2 = r0
								a0 = mods.ModKind.BEND
								a1 = mp
								a3 = 0
								a4 = 0
								invoke mods.apply_mesh
								if r0 ~= abi0.REGI_OK then
									mem64[stack + frame.status] = r0
									t0 = 2
									mem64[stack + frame.ekind] = t0
								end
							end
						else
							// 5. subsurf([levels])
							a0 = mem64[stack + frame.kw_p]
							a1 = mem64[stack + frame.kw_l]
							addr @a2, s_kw_subsurf
							a3 = 7
							invoke _span_eq_lit
							if r0 ~= 0 then
								t0 = 1
								mem64[stack + frame.arg_cnt] = t0
								a0 = curp
								invoke _cur_skip_ws
								t0 = mem64[curp + EvalCur.pos]
								t1 = mem64[curp + EvalCur.len]
								a1 = 0
								if t0 <u t1 then
									a0 = mem64[curp + EvalCur.src]
									a1 = mem8[a0 + t0]
								end
								if a1 ~= ')' then
									a0 = sess
									a1 = curp
									invoke _eval_expr_dimless
									if r1 ~= 0 then
										mem64[stack + frame.status] = r1
									else
										a0 := r0
										invoke fm.to_i64_trunc
										if r0 <s 1 then
											t0 = abi0.REGI_ERR_INVAL
											mem64[stack + frame.status] = t0
										elseif r0 >s 4 then
											t0 = abi0.REGI_ERR_INVAL
											mem64[stack + frame.status] = t0
										else
											mem64[stack + frame.arg_cnt] = r0
										end
									end
								end
								t0 = mem64[stack + frame.status]
								if t0 == 0 then
									t0 = 0
									mem64[stack + frame.tmp_a] = t0
									t1 = mem64[stack + frame.arg_cnt]
									while t0 <u t1 do
										a0 = mods.ModKind.SUBSURF
										a1 = mp
										a2 = 0
										a3 = 0
										a4 = 0
										invoke mods.apply_mesh
										if r0 ~= abi0.REGI_OK then
											mem64[stack + frame.status] = r0
											break
										end
										t0 = mem64[stack + frame.tmp_a]
										t0 += 1
										mem64[stack + frame.tmp_a] = t0
										t1 = mem64[stack + frame.arg_cnt]
									end
								end
							else
								// 6. twist / taper / wave / stretch
								t0 = 99
								mem64[stack + frame.tmp_a] = t0
								a0 = mem64[stack + frame.kw_p]
								a1 = mem64[stack + frame.kw_l]
								addr @a2, s_kw_twist
								a3 = 5
								invoke _span_eq_lit
								if r0 ~= 0 then
									t0 = mods.ModKind.TWIST
									mem64[stack + frame.tmp_a] = t0
								else
									a0 = mem64[stack + frame.kw_p]
									a1 = mem64[stack + frame.kw_l]
									addr @a2, s_kw_taper
									a3 = 5
									invoke _span_eq_lit
									if r0 ~= 0 then
										t0 = mods.ModKind.TAPER
										mem64[stack + frame.tmp_a] = t0
									else
										a0 = mem64[stack + frame.kw_p]
										a1 = mem64[stack + frame.kw_l]
										addr @a2, s_kw_wave
										a3 = 4
										invoke _span_eq_lit
										if r0 ~= 0 then
											t0 = mods.ModKind.WAVE
											mem64[stack + frame.tmp_a] = t0
										else
											a0 = mem64[stack + frame.kw_p]
											a1 = mem64[stack + frame.kw_l]
											addr @a2, s_kw_stretch
											a3 = 7
											invoke _span_eq_lit
											if r0 ~= 0 then
												t0 = mods.ModKind.STRETCH
												mem64[stack + frame.tmp_a] = t0
											end
										end
									end
								end

								t0 = mem64[stack + frame.tmp_a]
								if t0 ~= 99 then
									a0 = sess
									a1 = curp
									invoke _eval_expr_dimless
									if r1 ~= 0 then
										mem64[stack + frame.status] = r1
									else
										a2 = r0
										a0 = mem64[stack + frame.tmp_a]
										a1 = mp
										a3 = 0
										a4 = 0
										invoke mods.apply_mesh
										if r0 ~= abi0.REGI_OK then
											mem64[stack + frame.status] = r0
										end
									end
								else
									// 7. array(count, dx[, dy, dz]) -> mods.array_linear(mp, count, dx, dy, dz)
									a0 = mem64[stack + frame.kw_p]
									a1 = mem64[stack + frame.kw_l]
									addr @a2, s_kw_array
									a3 = 5
									invoke _span_eq_lit
									if r0 ~= 0 then
										a0 = sess
										a1 = curp
										invoke _eval_expr_dimless
										if r1 ~= 0 then
											mem64[stack + frame.status] = r1
										else
											a0 := r0
											invoke fm.to_i64_trunc
											if r0 <s 1 then
												r0 = 1
											end
											mem64[stack + frame.tmp_a] = r0
											t0 = 0
											mem64[stack + frame.arg_v1] = t0    // dy = 0.0
											mem64[stack + frame.arg_v2] = t0    // dz = 0.0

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
											invoke _eval_expr_len
											if r1 ~= 0 then
												mem64[stack + frame.status] = r1
												t0 = abi0.REGI_ERR_INVAL
												if r1 == t0 then
													t0 = 1
													mem64[stack + frame.ekind] = t0
												end
											else
												mem64[stack + frame.arg_v0] = r0    // dx
												// Optional , dy
												a0 = curp
												invoke _cur_skip_ws
												t0 = mem64[curp + EvalCur.pos]
												t1 = mem64[curp + EvalCur.len]
												a1 = 0
												if t0 <u t1 then
													a0 = mem64[curp + EvalCur.src]
													a1 = mem8[a0 + t0]
												end
												if a1 == ',' then
													t0 += 1
													mem64[curp + EvalCur.pos] = t0
													a0 = sess
													a1 = curp
													invoke _eval_expr_len
													if r1 ~= 0 then
														mem64[stack + frame.status] = r1
													else
														mem64[stack + frame.arg_v1] = r0
														// Optional , dz
														a0 = curp
														invoke _cur_skip_ws
														t0 = mem64[curp + EvalCur.pos]
														t1 = mem64[curp + EvalCur.len]
														a1 = 0
														if t0 <u t1 then
															a0 = mem64[curp + EvalCur.src]
															a1 = mem8[a0 + t0]
														end
														if a1 == ',' then
															t0 += 1
															mem64[curp + EvalCur.pos] = t0
															a0 = sess
															a1 = curp
															invoke _eval_expr_len
															if r1 ~= 0 then
																mem64[stack + frame.status] = r1
															else
																mem64[stack + frame.arg_v2] = r0
															end
														end
													end
												end
												t0 = mem64[stack + frame.status]
												if t0 == 0 then
													a0 = mp
													a1 = mem64[stack + frame.tmp_a]
													a2 = mem64[stack + frame.arg_v0]
													a3 = mem64[stack + frame.arg_v1]
													a4 = mem64[stack + frame.arg_v2]
													invoke mods.array_linear
													if r0 ~= abi0.REGI_OK then
														mem64[stack + frame.status] = r0
														t0 = 2
														mem64[stack + frame.ekind] = t0
													end
												end
											end
										end
									else
										// 8. sdf_onion(thick[, pitch])
										a0 = mem64[stack + frame.kw_p]
										a1 = mem64[stack + frame.kw_l]
										addr @a2, s_kw_sdf_onion
										a3 = 9
										invoke _span_eq_lit
										if r0 ~= 0 then
											a0 = sess
											a1 = curp
											invoke _eval_expr_len
											if r1 ~= 0 then
												mem64[stack + frame.status] = r1
											else
												mem64[stack + frame.arg_v0] = r0
												t0 = 0
												mem64[stack + frame.arg_v1] = t0
												a0 = curp
												invoke _cur_skip_ws
												t0 = mem64[curp + EvalCur.pos]
												t1 = mem64[curp + EvalCur.len]
												a1 = 0
												if t0 <u t1 then
													a0 = mem64[curp + EvalCur.src]
													a1 = mem8[a0 + t0]
												end
												if a1 == ',' then
													t0 += 1
													mem64[curp + EvalCur.pos] = t0
													a0 = sess
													a1 = curp
													invoke _eval_expr_len
													if r1 ~= 0 then
														mem64[stack + frame.status] = r1
													else
														mem64[stack + frame.arg_v1] = r0
													end
												end
												t0 = mem64[stack + frame.status]
												if t0 == 0 then
													a0 = mp
													a1 = 0
													a2 = 2
													a3 = mem64[stack + frame.arg_v0]
													a4 = mem64[stack + frame.arg_v1]
													a5 = sess
													invoke _eval_sdf_mesh_op
													if r0 ~= abi0.REGI_OK then
														mem64[stack + frame.status] = r0
														t0 = 2
														mem64[stack + frame.ekind] = t0
													end
												end
											end
										else
											// 9. Try M5/M6 ops (remesh, decimate, uv_unwrap, sculpt, smooth, flatten, pinch, bend_ik, skin_twist, texture, anim, play, swirl)
											a0 = sess
											a1 = curp
											a2 = mp
											a3 = mem64[stack + frame.kw_p]
											a4 = mem64[stack + frame.kw_l]
											invoke _eval_try_m5_op
											if r0 == 0 then
												// OK
											elseif r0 == 2 then
												t0 = mem64[intentp]
												if t0 == abi0.MeshIntent.SOLID then
													t0 = abi0.MeshIntent.SURFACE
													mem64[intentp] = t0
												end
											elseif r0 <s 0 then
												mem64[stack + frame.status] = r0
												t0 = abi0.REGI_ERR_PARSE
												if r0 ~= t0 then
													t0 = 2
													mem64[stack + frame.ekind] = t0
												end
											else
												// 9b. Try Track 9B domain ops (cloth_drape, geo_field, scatter, draw_fx, rigid_sim, rig.pose)
												a0 = sess
												a1 = tx
												a2 = curp
												a3 = mp
												a4 = mem64[stack + frame.kw_p]
												a5 = mem64[stack + frame.kw_l]
												invoke _eval_try_w9_op
												if r0 == 0 then
													// OK
												elseif r0 <s 0 then
													mem64[stack + frame.status] = r0
													t0 = abi0.REGI_ERR_PARSE
													if r0 ~= t0 then
														t0 = 2
														mem64[stack + frame.ekind] = t0
													end
												else
												// 10. attach / on / align / mesh_intent / mat / move / rot / scale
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
														t0 = 1
														mem64[stack + frame.ekind] = t0
													else
														mem64[stack + frame.tmp_a] = r0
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
														else
															a0 = mem64[curp + EvalCur.src]
															a1 = mem8[a0 + t0]
															if a1 ~= '"' then
																t0 = abi0.REGI_ERR_PARSE
																mem64[stack + frame.status] = t0
															else
																t0 += 1
																mem64[stack + frame.tmp_b] = t0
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
																else
																	a3 = t0
																	a2 = mem64[stack + frame.tmp_b]
																	a3 -= a2
																	t0 += 1
																	mem64[curp + EvalCur.pos] = t0
																	a2 = mem64[curp + EvalCur.src]
																	t0 = mem64[stack + frame.tmp_b]
																	a2 += t0
																	a0 = mp
																	a1 = mem64[stack + frame.tmp_a]
																	invoke aglb.attach_to_bone
																	if r0 ~= 0 then
																		mem64[stack + frame.status] = r0
																		t0 = 2
																		mem64[stack + frame.ekind] = t0
																	end
																end
															end
														end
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
															t0 = 1
															mem64[stack + frame.ekind] = t0
														else
															a1 = r0
															a0 = mp
															invoke em.place_on
														end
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
																t0 = 1
																mem64[stack + frame.ekind] = t0
															else
																mem64[stack + frame.tmp_a] = r0
																t0 = em.ALIGN_X | em.ALIGN_Y
																mem64[stack + frame.arg_v0] = t0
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
																		a0 = curp
																		invoke _cur_skip_ws
																		a0 = curp
																		invoke _cur_scan_ident
																		a0 := r0
																		a1 := r1
																		addr @a2, s_kw_axis
																		a3 = 4
																		invoke _span_eq_lit
																		if r0 ~= 0 then
																			a0 = curp
																			invoke _cur_skip_ws
																			t0 = mem64[curp + EvalCur.pos]
																			t1 = mem64[curp + EvalCur.len]
																			if t0 <u t1 then
																				a0 = mem64[curp + EvalCur.src]
																				t1 = mem8[a0 + t0]
																				if t1 == ':' then
																					t0 += 1
																					mem64[curp + EvalCur.pos] = t0
																				end
																			end
																			a0 = curp
																			invoke _cur_skip_ws
																			a0 = curp
																			invoke _cur_scan_ident
																			a3 = r1
																			a2 = r0
																			t0 = 0
																			t1 = 0
																			while t0 <u a3 do
																				a0 = mem8[a2 + t0]
																				match a0
																					when 'x', 'X' then
																						t1 |= em.ALIGN_X
																					when 'y', 'Y' then
																						t1 |= em.ALIGN_Y
																					when 'z', 'Z' then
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
																invoke em.align_to
															end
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
																a0 := r0
																a1 := r1
																addr @a2, s_kw_solid
																a3 = 5
																invoke _span_eq_lit
																if r0 ~= 0 then
																	t0 = abi0.MeshIntent.SOLID
																	mem64[intentp] = t0
																else
																	a0 = mem64[stack + frame.tmp_a]
																	a1 = mem64[stack + frame.tmp_b]
																	addr @a2, s_kw_surface
																	a3 = 7
																	invoke _span_eq_lit
																	if r0 ~= 0 then
																		t0 = abi0.MeshIntent.SURFACE
																		mem64[intentp] = t0
																	else
																		t0 = abi0.MeshIntent.GENERAL
																		mem64[intentp] = t0
																	end
																end
															else
																a0 = mem64[stack + frame.kw_p]
																a1 = mem64[stack + frame.kw_l]
																addr @a2, s_kw_mat
																a3 = 3
																invoke _span_eq_lit
																if r0 ~= 0 then
																	a0 = sess
																	a1 = curp
																	a2 = mp
																	invoke _eval_mat_op
																	if r0 ~= abi0.REGI_OK then
																		mem64[stack + frame.status] = r0
																	end
																else
																	// move / rot / scale
																	t0 = 3
																	mem64[stack + frame.tmp_b] = t0
																	a0 = mem64[stack + frame.kw_p]
																	a1 = mem64[stack + frame.kw_l]
																	addr @a2, s_kw_move
																	a3 = 4
																	invoke _span_eq_lit
																	if r0 ~= 0 then
																		t0 = 0
																		mem64[stack + frame.tmp_b] = t0
																	else
																		a0 = mem64[stack + frame.kw_p]
																		a1 = mem64[stack + frame.kw_l]
																		addr @a2, s_kw_rot
																		a3 = 3
																		invoke _span_eq_lit
																		if r0 ~= 0 then
																			t0 = 1
																			mem64[stack + frame.tmp_b] = t0
																		else
																			a0 = mem64[stack + frame.kw_p]
																			a1 = mem64[stack + frame.kw_l]
																			addr @a2, s_kw_scale
																			a3 = 5
																			invoke _span_eq_lit
																			if r0 ~= 0 then
																				t0 = 2
																				mem64[stack + frame.tmp_b] = t0
																			end
																		end
																	end
																	t0 = mem64[stack + frame.tmp_b]
																	if t0 == 3 then
																		t0 = abi0.REGI_ERR_PARSE
																		mem64[stack + frame.status] = t0
																	else
																		a0 = curp
																		invoke _cur_skip_ws
																		t0 = mem64[curp + EvalCur.pos]
																		t1 = mem64[curp + EvalCur.len]
																		if t0 >=u t1 then
																			t0 = abi0.REGI_ERR_PARSE
																			mem64[stack + frame.status] = t0
																		else
																			a0 = mem64[curp + EvalCur.src]
																			t1 = mem8[a0 + t0]
																			t0 = 0
																			mem64[stack + frame.tmp_a] = t0
																			if t1 == '(' then
																				t0 = mem64[curp + EvalCur.pos]
																				t0 += 1
																				mem64[curp + EvalCur.pos] = t0
																				t0 = 1
																				mem64[stack + frame.tmp_a] = t0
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
																				t0 = mem64[stack + frame.tmp_b]
																				if t0 == 0 then
																					invoke _eval_expr_len
																				elseif t0 == 1 then
																					invoke _eval_expr_deg
																				else
																					invoke _eval_expr_dimless
																				end
																				if r1 ~= 0 then
																					mem64[stack + frame.status] = r1
																					t0 = abi0.REGI_ERR_INVAL
																					if r1 == t0 then
																						t0 = 1
																						mem64[stack + frame.ekind] = t0
																					end
																					break
																				end
																				t0 = mem64[stack + frame.arg_cnt]
																				match t0
																					when 0 then
																						mem64[stack + frame.arg_v0] = r0
																					when 1 then
																						mem64[stack + frame.arg_v1] = r0
																					when 2 then
																						mem64[stack + frame.arg_v2] = r0
																				end
																				t0 += 1
																				mem64[stack + frame.arg_cnt] = t0
																			until t0 >=u 3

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
																			if t0 == 0 then
																				t0 = mem64[stack + frame.tmp_b]
																				if t0 == 0 then
																					a0 = mp
																					a1 = mem64[stack + frame.arg_v0]
																					a2 = mem64[stack + frame.arg_v1]
																					a3 = mem64[stack + frame.arg_v2]
																					invoke em.move
																					t0 = mem32[mp + abi0.EditMesh.flags]
																					t0 &= abi0.MESH_FLAG_HAS_EXTRA
																					if t0 ~= 0 then
																						t1 = mem64[mp + abi0.EditMesh.name_off]
																						if t1 ~= 0 then
																							a0 = mem64[t1 + abi0.MeshExtra.post_tx]
																							a1 = mem64[stack + frame.arg_v0]
																							invoke fm.add
																							t1 = mem64[mp + abi0.EditMesh.name_off]
																							mem64[t1 + abi0.MeshExtra.post_tx] = r0
																							a0 = mem64[t1 + abi0.MeshExtra.post_ty]
																							a1 = mem64[stack + frame.arg_v1]
																							invoke fm.add
																							t1 = mem64[mp + abi0.EditMesh.name_off]
																							mem64[t1 + abi0.MeshExtra.post_ty] = r0
																							a0 = mem64[t1 + abi0.MeshExtra.post_tz]
																							a1 = mem64[stack + frame.arg_v2]
																							invoke fm.add
																							t1 = mem64[mp + abi0.EditMesh.name_off]
																							mem64[t1 + abi0.MeshExtra.post_tz] = r0
																						end
																					end
																				elseif t0 == 1 then
																					a0 = mp
																					a1 = mem64[stack + frame.arg_v0]
																					a2 = mem64[stack + frame.arg_v1]
																					a3 = mem64[stack + frame.arg_v2]
																					invoke em.rotate_xyz
																					t0 = mem32[mp + abi0.EditMesh.flags]
																					t0 &= abi0.MESH_FLAG_HAS_EXTRA
																					if t0 ~= 0 then
																						t1 = mem64[mp + abi0.EditMesh.name_off]
																						if t1 ~= 0 then
																							a0 = mem64[stack + frame.arg_v2]
																							movi @a1, fm.F64_DEG_TO_RAD
																							invoke fm.mul
																							t1 = mem64[mp + abi0.EditMesh.name_off]
																							a0 := r0
																							a1 = mem64[t1 + abi0.MeshExtra.post_rot_z]
																							invoke fm.add
																							t1 = mem64[mp + abi0.EditMesh.name_off]
																							mem64[t1 + abi0.MeshExtra.post_rot_z] = r0
																						end
																					end
																				else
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
																					invoke em.scale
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

			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// ---- Wave 5C Level-2 Helper: Evaluate Inline Tool Mesh Expression (ident | prim(...) | macro(...) | ... | ops) ----
// _eval_tool_mesh(arg0=*EvalSession, arg1=*StoreTx, arg2=*EvalCur, arg3=*EditMesh out_mp) -> (ret0=status, ret1=ekind)
align 4
_eval_tool_mesh:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(sub_cur: u8[32], kw_span: u64[2], mvals: u64[8], muks: u8[8], intent_v: u64, start_pos: u64, mac_p: u64, acnt: u64, has_mesh: u64, status: i64, ekind: u64), align 16
			let sess @ abi.s0, tx @ abi.s1, curp @ abi.s2, mp @ abi.s3, subp @ abi.s4
			sess = a0
			tx = a1
			curp = a2
			mp = a3
			t0 = abi0.MeshIntent.SOLID
			mem64[stack + frame.intent_v] = t0
			t0 = 0
			mem64[stack + frame.has_mesh] = t0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0
			mem64[stack + frame.mac_p] = t0

			// Check if leading identifier is a `def` mesh macro call: ident(...)
			a0 = curp
			invoke _cur_skip_ws
			t0 = mem64[curp + EvalCur.pos]
			mem64[stack + frame.start_pos] = t0
			a0 = curp
			invoke _cur_scan_ident
			if r1 >u 0 then
				a2 := r1
				a1 = r0
				a0 = sess
				invoke _eval_macro_lookup
				if r0 ~= 0 then
					mem64[stack + frame.mac_p] = r0
					a0 = curp
					invoke _cur_skip_ws
					t0 = mem64[curp + EvalCur.pos]
					t1 = mem64[curp + EvalCur.len]
					a1 = 0
					if t0 <u t1 then
						a0 = mem64[curp + EvalCur.src]
						a1 = mem8[a0 + t0]
					end
					if a1 ~= '(' then
						t0 = 0
						mem64[stack + frame.mac_p] = t0
					else
						t0 += 1
						mem64[curp + EvalCur.pos] = t0
					end
				end
			end

			t0 = mem64[stack + frame.mac_p]
			if t0 ~= 0 then
				// Evaluate macro call arguments (0..8)
				t0 = 0
				mem64[stack + frame.acnt] = t0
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
					a1 = mem8[a0 + t0]
					if a1 == ')' then
						t0 += 1
						mem64[curp + EvalCur.pos] = t0
						break
					end
					if a1 == ',' then
						t0 += 1
						mem64[curp + EvalCur.pos] = t0
					end
					t0 = mem64[stack + frame.acnt]
					if t0 >=u EVAL_MAX_MACRO_ARGS then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.status] = t0
						break
					end
					a0 = sess
					a1 = curp
					invoke _eval_expr
					if r1 <s 0 then
						mem64[stack + frame.status] = r1
						t0 = abi0.REGI_ERR_INVAL
						if r1 == t0 then
							t0 = 1
							mem64[stack + frame.ekind] = t0
						end
						break
					end
					t0 = mem64[stack + frame.acnt]
					addr_stack @a3, frame.mvals
					t1 = t0
					t1 <<= 3
					mem64[a3 + t1] = r0
					addr_stack @a3, frame.muks
					mem8[a3 + t0] = r1
					t0 += 1
					mem64[stack + frame.acnt] = t0
				until curp == 0

				t0 = mem64[stack + frame.status]
				if t0 == 0 then
					a1 = mem64[stack + frame.mac_p]
					t0 = mem32[a1 + EvalMacro.param_count]
					t1 = mem64[stack + frame.acnt]
					if t0 ~= t1 then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.status] = t0
					else
						a4 = mem64[sess + EvalSession.macros_ptr]
						a4 += MACRO_TOOL_SAVE_OFF
						a0 = sess
						addr_stack @a2, frame.mvals
						addr_stack @a3, frame.muks
						invoke _eval_save_bind_params
						if r0 ~= abi0.REGI_OK then
							mem64[stack + frame.status] = r0
						else
							addr_stack @subp, frame.sub_cur
							a0 = mem64[sess + EvalSession.macros_ptr]
							a1 = mem64[a0 + EvalMacroTable.arena_ptr]
							a2 = mem64[stack + frame.mac_p]
							t0 = mem64[a2 + EvalMacro.body_off]
							a1 += t0
							mem64[subp + EvalCur.src] = a1
							t0 = mem64[a2 + EvalMacro.body_len]
							mem64[subp + EvalCur.len] = t0
							t0 = 0
							mem64[subp + EvalCur.pos] = t0

							a0 = sess
							a1 = tx
							a2 = subp
							a3 = mp
							addr_stack @a4, frame.intent_v
							invoke _eval_prim_or_ident
							if r0 ~= 0 then
								mem64[stack + frame.status] = r0
								mem64[stack + frame.ekind] = r1
							else
								t0 = 1
								mem64[stack + frame.has_mesh] = t0
								// Run any '| non_csg_op(...)' inside macro body!
								repeat
									a0 = subp
									invoke _cur_skip_ws
									t0 = mem64[subp + EvalCur.pos]
									t1 = mem64[subp + EvalCur.len]
									if t0 >=u t1 then
										break
									end
									a0 = mem64[subp + EvalCur.src]
									a1 = mem8[a0 + t0]
									if a1 ~= '|' then
										break
									end
									t0 += 1
									mem64[subp + EvalCur.pos] = t0
									a0 = subp
									invoke _cur_skip_ws
									a0 = subp
									invoke _cur_scan_ident
									if r1 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
										break
									end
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
													end
												end
											end
										end
									end
									addr_stack @a5, frame.kw_span
									mem64[a5 + 0] = r0
									mem64[a5 + 8] = r1

									a0 = subp
									invoke _cur_skip_ws
									t0 = mem64[subp + EvalCur.pos]
									t1 = mem64[subp + EvalCur.len]
									a1 = 0
									if t0 <u t1 then
										a0 = mem64[subp + EvalCur.src]
										a1 = mem8[a0 + t0]
									end
									if a1 ~= '(' then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
										break
									end
									t0 += 1
									mem64[subp + EvalCur.pos] = t0

									a0 = sess
									a1 = tx
									a2 = subp
									a3 = mp
									addr_stack @a4, frame.intent_v
									addr_stack @a5, frame.kw_span
									invoke _eval_pipe_op_non_csg
									if r0 ~= 0 then
										mem64[stack + frame.status] = r0
										mem64[stack + frame.ekind] = r1
										break
									end
									a0 = subp
									invoke _cur_skip_ws
									t0 = mem64[subp + EvalCur.pos]
									t1 = mem64[subp + EvalCur.len]
									a1 = 0
									if t0 <u t1 then
										a0 = mem64[subp + EvalCur.src]
										a1 = mem8[a0 + t0]
									end
									if a1 ~= ')' then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
										break
									end
									t0 += 1
									mem64[subp + EvalCur.pos] = t0
								until subp == 0
							end

							a2 = mem64[sess + EvalSession.macros_ptr]
							a2 += MACRO_TOOL_SAVE_OFF
							a0 = sess
							a1 = mem64[stack + frame.mac_p]
							invoke _eval_restore_params
						end
					end
				end
			else
				// Rewind and parse normal primitive or existing mesh ident
				t0 = mem64[stack + frame.start_pos]
				mem64[curp + EvalCur.pos] = t0
				a0 = sess
				a1 = tx
				a2 = curp
				a3 = mp
				addr_stack @a4, frame.intent_v
				invoke _eval_prim_or_ident
				if r0 ~= 0 then
					mem64[stack + frame.status] = r0
					mem64[stack + frame.ekind] = r1
				else
					t0 = 1
					mem64[stack + frame.has_mesh] = t0
				end
			end

			// Apply any trailing inline '| op(...)' on outer cursor (e.g., cut(box(10,10,20) | move((5,0,0))))!
			t0 = mem64[stack + frame.status]
			if t0 == 0 then
				repeat
					a0 = curp
					invoke _cur_skip_ws
					t0 = mem64[curp + EvalCur.pos]
					t1 = mem64[curp + EvalCur.len]
					if t0 >=u t1 then
						break
					end
					a0 = mem64[curp + EvalCur.src]
					a1 = mem8[a0 + t0]
					if a1 ~= '|' then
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
									end
								end
							end
						end
					end
					addr_stack @a5, frame.kw_span
					mem64[a5 + 0] = r0
					mem64[a5 + 8] = r1

					a0 = curp
					invoke _cur_skip_ws
					t0 = mem64[curp + EvalCur.pos]
					t1 = mem64[curp + EvalCur.len]
					a1 = 0
					if t0 <u t1 then
						a0 = mem64[curp + EvalCur.src]
						a1 = mem8[a0 + t0]
					end
					if a1 ~= '(' then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.status] = t0
						break
					end
					t0 += 1
					mem64[curp + EvalCur.pos] = t0

					a0 = sess
					a1 = tx
					a2 = curp
					a3 = mp
					addr_stack @a4, frame.intent_v
					addr_stack @a5, frame.kw_span
					invoke _eval_pipe_op_non_csg
					if r0 ~= 0 then
						mem64[stack + frame.status] = r0
						mem64[stack + frame.ekind] = r1
						break
					end
					a0 = curp
					invoke _cur_skip_ws
					t0 = mem64[curp + EvalCur.pos]
					t1 = mem64[curp + EvalCur.len]
					a1 = 0
					if t0 <u t1 then
						a0 = mem64[curp + EvalCur.src]
						a1 = mem8[a0 + t0]
					end
					if a1 ~= ')' then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.status] = t0
						break
					end
					t0 += 1
					mem64[curp + EvalCur.pos] = t0
				until curp == 0
			end

			t0 = mem64[stack + frame.status]
			if t0 ~= 0 then
				t1 = mem64[stack + frame.has_mesh]
				if t1 ~= 0 then
					a0 = mp
					invoke em.free
				end
			end

			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// ---- Dynamic f64[3] Offset List Appender (zero artificial cap, vm.alloc_rw / vm.remap) ----
// _eval_offs_push(arg0=*u64 buf_p, arg1=*u64 cap_p, arg2=*u64 cnt_p, arg3=px, arg4=py, arg5=pz) -> ret0=REGI_OK|OOM
align 4
_eval_offs_push:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(px: u64, py: u64, pz: u64, need: u64, ncap: u64), align 16
			let bufp @ abi.s0, capp @ abi.s1, cntp @ abi.s2
			bufp = a0
			capp = a1
			cntp = a2
			mem64[stack + frame.px] = a3
			mem64[stack + frame.py] = a4
			mem64[stack + frame.pz] = a5

			// need = (cnt + 1) * 24 (guard against u64 overflow)
			t0 = mem64[cntp]
			t0 += 1
			movi @t1, 0x0555555555555555
			if t0 >u t1 then
				r0 = abi0.REGI_ERR_OOM
			else
				a0 = 24
				t0 *= a0
				mem64[stack + frame.need] = t0
				t1 = mem64[capp]
				r0 = abi0.REGI_OK
				if t0 >u t1 then
					if t1 == 0 then
						t1 = 4096
						while t1 <u t0 do
							t1 <<= 1
						end
						mem64[stack + frame.ncap] = t1
						a0 = t1
						invoke vm.alloc_rw
						if r0 == 0 then
							r0 = abi0.REGI_ERR_OOM
						else
							mem64[bufp] = r0
							t1 = mem64[stack + frame.ncap]
							mem64[capp] = t1
							r0 = abi0.REGI_OK
						end
					else
						while t1 <u t0 do
							t1 <<= 1
						end
						mem64[stack + frame.ncap] = t1
						a0 = mem64[bufp]
						a1 = mem64[capp]
						a2 = t1
						invoke vm.remap
						if r0 == 0 then
							r0 = abi0.REGI_ERR_OOM
						else
							mem64[bufp] = r0
							t1 = mem64[stack + frame.ncap]
							mem64[capp] = t1
							r0 = abi0.REGI_OK
						end
					end
				end

				if r0 == abi0.REGI_OK then
					t0 = mem64[cntp]
					a0 = 24
					t0 *= a0
					t1 = mem64[bufp]
					t1 += t0
					a0 = mem64[stack + frame.px]
					mem64[t1 + 0] = a0
					a0 = mem64[stack + frame.py]
					mem64[t1 + 8] = a0
					a0 = mem64[stack + frame.pz]
					mem64[t1 + 16] = a0
					t0 = mem64[cntp]
					t0 += 1
					mem64[cntp] = t0
					r0 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// ---- Batched Disjoint / Sequential CSG Offset Applicator ----
// _eval_csg_apply_offsets(arg0=*EditMesh mp, arg1=*EditMesh tool_mp, arg2=op, arg3=*f64 offs, arg4=cnt) -> ret0=status
align 4
_eval_csg_apply_offsets:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(merged: u8[96], tmp_mesh: u8[96], op_v: u64, i: u64, status: i64), align 16
			let mp @ abi.s0, tool_mp @ abi.s1, offs @ abi.s2, cnt @ abi.s3, p @ abi.s4
			mp = a0
			tool_mp = a1
			mem64[stack + frame.op_v] = a2
			offs = a3
			cnt = a4
			t0 = abi0.REGI_OK
			mem64[stack + frame.status] = t0

			if cnt >u 0 then
				// Try pairwise-disjoint single-pass batch merge when cnt >= 2!
				t0 = 1
				if cnt >=u 2 then
					movi @t1, 0xFFFFFFFF
					if cnt <=u t1 then
						a0 = tool_mp
						a1 = offs
						a2 = cnt
						addr_stack @a3, frame.merged
						invoke csg_fast.merge_disjoint_instances
						t0 = r0
					end
				end

				if t0 == abi0.REGI_OK then
					a0 = mp
					addr_stack @a1, frame.merged
					a2 = mem64[stack + frame.op_v]
					addr_stack @a3, frame.tmp_mesh
					invoke csg.boolean
					mem64[stack + frame.status] = r0
					addr_stack @a0, frame.merged
					invoke em.free
					t0 = mem64[stack + frame.status]
					if t0 == abi0.REGI_OK then
						a0 = mp
						invoke em.free
						a0 = mp
						addr_stack @a1, frame.tmp_mesh
						a2 = abi0.EditMesh.SIZE
						invoke mem.copy
					end
				elseif t0 <s 0 then
					mem64[stack + frame.status] = t0
				else
					// Sequential fallback (cnt == 1 or overlapping tool instances)
					t0 = 0
					mem64[stack + frame.i] = t0
					while t0 <u cnt do
						a0 = 24
						p = t0
						p *= a0
						p += offs

						addr_stack @a0, frame.merged
						a1 = tool_mp
						invoke em.clone
						if r0 ~= abi0.REGI_OK then
							mem64[stack + frame.status] = r0
							break
						end
						addr_stack @a0, frame.merged
						a1 = mem64[p + 0]
						a2 = mem64[p + 8]
						a3 = mem64[p + 16]
						invoke em.move

						a0 = mp
						addr_stack @a1, frame.merged
						a2 = mem64[stack + frame.op_v]
						addr_stack @a3, frame.tmp_mesh
						invoke csg.boolean
						mem64[stack + frame.status] = r0

						addr_stack @a0, frame.merged
						invoke em.free

						t0 = mem64[stack + frame.status]
						if t0 ~= abi0.REGI_OK then
							break
						end

						a0 = mp
						invoke em.free
						a0 = mp
						addr_stack @a1, frame.tmp_mesh
						a2 = abi0.EditMesh.SIZE
						invoke mem.copy

						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
					end
				end
			end

			r0 = mem64[stack + frame.status]
		end
		ret
	end

// ---- CSG Pipe Helper: cut / union / intersect (with optional batch at:[(x,y,z), ...] for cut & union) ----
// _eval_csg_op(arg0=*EvalSession, arg1=*StoreTx, arg2=*EvalCur, arg3=*EditMesh mp, arg4=csg_op) -> (ret0=status, ret1=err_kind)
align 4
_eval_csg_op:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tmp_mesh: u8[96], tool_mesh: u8[96], tool_copy: u8[96], op: u64, px: u64, py: u64, pz: u64, status: i64, ekind: u64, tuple_pos: u64, after_pos: u64, is_comp: u64, var_p: u64, var_l: u64, r_start: i64, r_stop: i64, k_it: i64, saved_vc: u64, var_ex: u64, var_idx: u64, var_oval: u64, var_ouk: u64, offs_p: u64, offs_cap: u64, offs_cnt: u64), align 16
			let sess @ abi.s0, tx @ abi.s1, curp @ abi.s2, mp @ abi.s3, tool_mp @ abi.s4
			sess = a0
			tx = a1
			curp = a2
			mp = a3
			mem64[stack + frame.op] = a4
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0
			mem64[stack + frame.offs_p] = t0
			mem64[stack + frame.offs_cap] = t0
			mem64[stack + frame.offs_cnt] = t0

			// 1. Parse tool mesh expression (ident, prim(...), macro(...), or inline pipe!)
			addr_stack @tool_mp, frame.tool_mesh
			a0 = sess
			a1 = tx
			a2 = curp
			a3 = tool_mp
			invoke _eval_tool_mesh
			if r0 ~= 0 then
				mem64[stack + frame.status] = r0
				mem64[stack + frame.ekind] = r1
			else
				// 2. Check optional ", at:[(x,y,z), ...]" or ", at:[(x,y,z) for i in range(n)]"
				a0 = curp
				invoke _cur_skip_ws
				t0 = mem64[curp + EvalCur.pos]
				t1 = mem64[curp + EvalCur.len]
				a1 = 0
				if t0 <u t1 then
					a0 = mem64[curp + EvalCur.src]
					a1 = mem8[a0 + t0]
				end

				if a1 == ',' then
					a2 = mem64[stack + frame.op]
					if a2 == csg.CsgOp.INTERSECT then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.status] = t0
					else
						t0 += 1
						mem64[curp + EvalCur.pos] = t0
						a0 = curp
						invoke _cur_skip_ws
						a0 = curp
						invoke _cur_scan_ident
						a0 := r0
						a1 := r1
						addr @a2, s_kw_at
						a3 = 2
						invoke _span_eq_lit
						if r0 == 0 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.status] = t0
						else
							a0 = curp
							invoke _cur_skip_ws
							t0 = mem64[curp + EvalCur.pos]
							t1 = mem64[curp + EvalCur.len]
							a1 = 0
							if t0 <u t1 then
								a0 = mem64[curp + EvalCur.src]
								a1 = mem8[a0 + t0]
							end
							if a1 ~= ':' then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
							else
								t0 += 1
								mem64[curp + EvalCur.pos] = t0
								a0 = curp
								invoke _cur_skip_ws
								t0 = mem64[curp + EvalCur.pos]
								t1 = mem64[curp + EvalCur.len]
								a1 = 0
								if t0 <u t1 then
									a0 = mem64[curp + EvalCur.src]
									a1 = mem8[a0 + t0]
								end
								if a1 ~= '[' then
									t0 = abi0.REGI_ERR_PARSE
									mem64[stack + frame.status] = t0
								else
									t0 += 1
									mem64[curp + EvalCur.pos] = t0

									// Lookahead: check if comprehension '[(x,y,z) for var in range(n)]'!
									a0 = curp
									invoke _cur_skip_ws
									t0 = mem64[curp + EvalCur.pos]
									mem64[stack + frame.tuple_pos] = t0
									t1 = 0
									mem64[stack + frame.is_comp] = t1
									t1 = mem64[curp + EvalCur.len]
									if t0 <u t1 then
										a0 = mem64[curp + EvalCur.src]
										a1 = mem8[a0 + t0]
										if a1 == '(' then
											// Scan to matching ')'
											a2 = 1
											t0 += 1
											while t0 <u t1 do
												a1 = mem8[a0 + t0]
												if a1 == '(' then
													a2 += 1
												elseif a1 == ')' then
													a2 -= 1
													if a2 == 0 then
														t0 += 1
														break
													end
												end
												t0 += 1
											end
											if a2 == 0 then
												mem64[curp + EvalCur.pos] = t0
												a0 = curp
												invoke _cur_skip_ws
												a0 = curp
												invoke _cur_scan_ident
												if r1 == 3 then
													a0 := r0
													a1 := r1
													addr @a2, s_kw_for
													a3 = 3
													invoke _span_eq_lit
													if r0 ~= 0 then
														t0 = 1
														mem64[stack + frame.is_comp] = t0
													end
												end
											end
										end
									end

									t0 = mem64[stack + frame.is_comp]
									if t0 ~= 0 then
										// Parse 'var in range(n)' (or 'range(start, stop)') + ']'
										a0 = curp
										invoke _cur_skip_ws
										a0 = curp
										invoke _cur_scan_ident
										if r1 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										elseif r1 >u 31 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										else
											mem64[stack + frame.var_p] = r0
											mem64[stack + frame.var_l] = r1
											a0 = curp
											invoke _cur_skip_ws
											a0 = curp
											invoke _cur_scan_ident
											a0 := r0
											a1 := r1
											addr @a2, s_kw_in
											a3 = 2
											invoke _span_eq_lit
											if r0 == 0 then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.status] = t0
											else
												a0 = curp
												invoke _cur_skip_ws
												a0 = curp
												invoke _cur_scan_ident
												a0 := r0
												a1 := r1
												addr @a2, s_kw_range
												a3 = 5
												invoke _span_eq_lit
												if r0 == 0 then
													t0 = abi0.REGI_ERR_PARSE
													mem64[stack + frame.status] = t0
												else
													a0 = curp
													invoke _cur_skip_ws
													t0 = mem64[curp + EvalCur.pos]
													t1 = mem64[curp + EvalCur.len]
													a1 = 0
													if t0 <u t1 then
														a0 = mem64[curp + EvalCur.src]
														a1 = mem8[a0 + t0]
													end
													if a1 ~= '(' then
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.status] = t0
													else
														t0 += 1
														mem64[curp + EvalCur.pos] = t0
														a0 = sess
														a1 = curp
														invoke _eval_expr_dimless
														if r1 ~= 0 then
															mem64[stack + frame.status] = r1
														else
															a0 := r0
															invoke fm.to_i64_trunc
															t0 = 0
															mem64[stack + frame.r_start] = t0
															mem64[stack + frame.r_stop] = r0

															// Check optional 2nd arg ', stop'
															a0 = curp
															invoke _cur_skip_ws
															t0 = mem64[curp + EvalCur.pos]
															t1 = mem64[curp + EvalCur.len]
															a1 = 0
															if t0 <u t1 then
																a0 = mem64[curp + EvalCur.src]
																a1 = mem8[a0 + t0]
															end
															if a1 == ',' then
																t0 += 1
																mem64[curp + EvalCur.pos] = t0
																t0 = mem64[stack + frame.r_stop]
																mem64[stack + frame.r_start] = t0
																a0 = sess
																a1 = curp
																invoke _eval_expr_dimless
																if r1 ~= 0 then
																	mem64[stack + frame.status] = r1
																else
																	a0 := r0
																	invoke fm.to_i64_trunc
																	mem64[stack + frame.r_stop] = r0
																end
															end

															t0 = mem64[stack + frame.status]
															if t0 == 0 then
																a0 = curp
																invoke _cur_skip_ws
																t0 = mem64[curp + EvalCur.pos]
																t1 = mem64[curp + EvalCur.len]
																a1 = 0
																if t0 <u t1 then
																	a0 = mem64[curp + EvalCur.src]
																	a1 = mem8[a0 + t0]
																end
																if a1 ~= ')' then
																	t0 = abi0.REGI_ERR_PARSE
																	mem64[stack + frame.status] = t0
																else
																	t0 += 1
																	mem64[curp + EvalCur.pos] = t0
																	a0 = curp
																	invoke _cur_skip_ws
																	t0 = mem64[curp + EvalCur.pos]
																	t1 = mem64[curp + EvalCur.len]
																	a1 = 0
																	if t0 <u t1 then
																		a0 = mem64[curp + EvalCur.src]
																		a1 = mem8[a0 + t0]
																	end
																	if a1 ~= ']' then
																		t0 = abi0.REGI_ERR_PARSE
																		mem64[stack + frame.status] = t0
																	else
																		t0 += 1
																		mem64[curp + EvalCur.pos] = t0
																		mem64[stack + frame.after_pos] = t0

																		// Bound check: count = r_stop - r_start <= 256
																		t0 = mem64[stack + frame.r_stop]
																		t1 = mem64[stack + frame.r_start]
																		a0 = t0
																		a0 -= t1
																		if a0 >s 256 then
																			t0 = abi0.REGI_ERR_CAP
																			mem64[stack + frame.status] = t0
																			t0 = 2
																			mem64[stack + frame.ekind] = t0
																		else
																			// Save any shadowed loop var in sess.vars
																			t0 = mem32[sess + EvalSession.var_count]
																			mem64[stack + frame.saved_vc] = t0
																			t0 = 0
																			mem64[stack + frame.var_ex] = t0
																			mem64[stack + frame.var_idx] = t0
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
																				a2 = mem64[stack + frame.var_l]
																				if a1 == a2 then
																					a1 = mem64[stack + frame.var_p]
																					invoke mem.eq
																					if r0 ~= 0 then
																						t0 = mem64[stack + frame.var_idx]
																						a0 = t0
																						a0 <<= 5
																						a1 = t0
																						a1 <<= 4
																						a0 += a1
																						a1 = mem64[sess + EvalSession.vars_ptr]
																						a0 += a1
																						a1 = 1
																						mem64[stack + frame.var_ex] = a1
																						a1 = mem64[a0 + EvalVar.val_f64]
																						mem64[stack + frame.var_oval] = a1
																						a1 = mem8[a0 + EvalVar.unit_kind]
																						mem64[stack + frame.var_ouk] = a1
																						break
																					end
																				end
																				t0 = mem64[stack + frame.var_idx]
																				t0 += 1
																				mem64[stack + frame.var_idx] = t0
																				t1 = mem32[sess + EvalSession.var_count]
																			end

																			// Execute bounded comprehension loop k = r_start .. r_stop-1
																			t0 = mem64[stack + frame.r_start]
																			mem64[stack + frame.k_it] = t0
																			t1 = mem64[stack + frame.r_stop]
																			while t0 <s t1 do
																				a0 = t0
																				invoke fm.from_i64
																				a3 = r0
																				a0 = sess
																				a1 = mem64[stack + frame.var_p]
																				a2 = mem64[stack + frame.var_l]
																				a4 = UNIT_NONE
																				invoke _eval_set_var
																				if r0 ~= abi0.REGI_OK then
																					mem64[stack + frame.status] = r0
																					break
																				end

																				// Reset curp to right after '(' of tuple
																				t0 = mem64[stack + frame.tuple_pos]
																				t0 += 1
																				mem64[curp + EvalCur.pos] = t0

																				a0 = sess
																				a1 = curp
																				invoke _eval_expr_len
																				if r1 ~= 0 then
																					mem64[stack + frame.status] = r1
																					t0 = abi0.REGI_ERR_INVAL
																					if r1 == t0 then
																						t0 = 1
																						mem64[stack + frame.ekind] = t0
																					end
																					break
																				end
																				mem64[stack + frame.px] = r0

																				a0 = curp
																				invoke _cur_skip_ws
																				t0 = mem64[curp + EvalCur.pos]
																				t1 = mem64[curp + EvalCur.len]
																				a1 = 0
																				if t0 <u t1 then
																					a0 = mem64[curp + EvalCur.src]
																					a1 = mem8[a0 + t0]
																				end
																				if a1 ~= ',' then
																					t0 = abi0.REGI_ERR_PARSE
																					mem64[stack + frame.status] = t0
																					break
																				end
																				t0 += 1
																				mem64[curp + EvalCur.pos] = t0

																				a0 = sess
																				a1 = curp
																				invoke _eval_expr_len
																				if r1 ~= 0 then
																					mem64[stack + frame.status] = r1
																					t0 = abi0.REGI_ERR_INVAL
																					if r1 == t0 then
																						t0 = 1
																						mem64[stack + frame.ekind] = t0
																					end
																					break
																				end
																				mem64[stack + frame.py] = r0

																				a0 = curp
																				invoke _cur_skip_ws
																				t0 = mem64[curp + EvalCur.pos]
																				t1 = mem64[curp + EvalCur.len]
																				a1 = 0
																				if t0 <u t1 then
																					a0 = mem64[curp + EvalCur.src]
																					a1 = mem8[a0 + t0]
																				end
																				if a1 ~= ',' then
																					t0 = abi0.REGI_ERR_PARSE
																					mem64[stack + frame.status] = t0
																					break
																				end
																				t0 += 1
																				mem64[curp + EvalCur.pos] = t0

																				a0 = sess
																				a1 = curp
																				invoke _eval_expr_len
																				if r1 ~= 0 then
																					mem64[stack + frame.status] = r1
																					t0 = abi0.REGI_ERR_INVAL
																					if r1 == t0 then
																						t0 = 1
																						mem64[stack + frame.ekind] = t0
																					end
																					break
																				end
																				mem64[stack + frame.pz] = r0

																				a0 = curp
																				invoke _cur_skip_ws
																				t0 = mem64[curp + EvalCur.pos]
																				t1 = mem64[curp + EvalCur.len]
																				a1 = 0
																				if t0 <u t1 then
																					a0 = mem64[curp + EvalCur.src]
																					a1 = mem8[a0 + t0]
																				end
																				if a1 ~= ')' then
																					t0 = abi0.REGI_ERR_PARSE
																					mem64[stack + frame.status] = t0
																					break
																				end

																				// Collect (px, py, pz) into dynamic batch offset list (disjoint instances execute in 1 CSG cut!)
																				addr_stack @a0, frame.offs_p
																				addr_stack @a1, frame.offs_cap
																				addr_stack @a2, frame.offs_cnt
																				a3 = mem64[stack + frame.px]
																				a4 = mem64[stack + frame.py]
																				a5 = mem64[stack + frame.pz]
																				invoke _eval_offs_push
																				if r0 ~= abi0.REGI_OK then
																					mem64[stack + frame.status] = r0
																					t0 = 2
																					mem64[stack + frame.ekind] = t0
																					break
																				end

																				t0 = mem64[stack + frame.k_it]
																				t0 += 1
																				mem64[stack + frame.k_it] = t0
																				t1 = mem64[stack + frame.r_stop]
																			end

																			// Restore loop variable & cursor position cleanly!
																			t0 = mem64[stack + frame.var_ex]
																			if t0 ~= 0 then
																				t1 = mem64[stack + frame.var_idx]
																				a0 = t1
																				a0 <<= 5
																				a1 = t1
																				a1 <<= 4
																				a0 += a1
																				a1 = mem64[sess + EvalSession.vars_ptr]
																				a0 += a1
																				a1 = mem64[stack + frame.var_oval]
																				mem64[a0 + EvalVar.val_f64] = a1
																				a1 = mem64[stack + frame.var_ouk]
																				mem8[a0 + EvalVar.unit_kind] = a1
																			end
																			t0 = mem64[stack + frame.saved_vc]
																			mem32[sess + EvalSession.var_count] = t0:32
																			t0 = mem64[stack + frame.after_pos]
																			mem64[curp + EvalCur.pos] = t0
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
										// Explicit point list: rewind to tuple_pos; empty '[]' or comma-separated '(x,y,z)' tuples with NO trailing comma
										t0 = mem64[stack + frame.tuple_pos]
										mem64[curp + EvalCur.pos] = t0
										a0 = curp
										invoke _cur_skip_ws
										t0 = mem64[curp + EvalCur.pos]
										t1 = mem64[curp + EvalCur.len]
										if t0 >=u t1 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										else
											a0 = mem64[curp + EvalCur.src]
											a1 = mem8[a0 + t0]
											if a1 == ']' then
												t0 += 1
												mem64[curp + EvalCur.pos] = t0
											else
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
													a1 = mem8[a0 + t0]
													if a1 ~= '(' then
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.status] = t0
														break
													end
													t0 += 1
													mem64[curp + EvalCur.pos] = t0

													a0 = sess
													a1 = curp
													invoke _eval_expr_len
													if r1 ~= 0 then
														mem64[stack + frame.status] = r1
														t0 = abi0.REGI_ERR_INVAL
														if r1 == t0 then
															t0 = 1
															mem64[stack + frame.ekind] = t0
														end
														break
													end
													mem64[stack + frame.px] = r0

													a0 = curp
													invoke _cur_skip_ws
													t0 = mem64[curp + EvalCur.pos]
													t1 = mem64[curp + EvalCur.len]
													a1 = 0
													if t0 <u t1 then
														a0 = mem64[curp + EvalCur.src]
														a1 = mem8[a0 + t0]
													end
													if a1 ~= ',' then
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.status] = t0
														break
													end
													t0 += 1
													mem64[curp + EvalCur.pos] = t0

													a0 = sess
													a1 = curp
													invoke _eval_expr_len
													if r1 ~= 0 then
														mem64[stack + frame.status] = r1
														t0 = abi0.REGI_ERR_INVAL
														if r1 == t0 then
															t0 = 1
															mem64[stack + frame.ekind] = t0
														end
														break
													end
													mem64[stack + frame.py] = r0

													a0 = curp
													invoke _cur_skip_ws
													t0 = mem64[curp + EvalCur.pos]
													t1 = mem64[curp + EvalCur.len]
													a1 = 0
													if t0 <u t1 then
														a0 = mem64[curp + EvalCur.src]
														a1 = mem8[a0 + t0]
													end
													if a1 ~= ',' then
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.status] = t0
														break
													end
													t0 += 1
													mem64[curp + EvalCur.pos] = t0

													a0 = sess
													a1 = curp
													invoke _eval_expr_len
													if r1 ~= 0 then
														mem64[stack + frame.status] = r1
														t0 = abi0.REGI_ERR_INVAL
														if r1 == t0 then
															t0 = 1
															mem64[stack + frame.ekind] = t0
														end
														break
													end
													mem64[stack + frame.pz] = r0

													a0 = curp
													invoke _cur_skip_ws
													t0 = mem64[curp + EvalCur.pos]
													t1 = mem64[curp + EvalCur.len]
													a1 = 0
													if t0 <u t1 then
														a0 = mem64[curp + EvalCur.src]
														a1 = mem8[a0 + t0]
													end
													if a1 ~= ')' then
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.status] = t0
														break
													end
													t0 += 1
													mem64[curp + EvalCur.pos] = t0

													// Collect (px, py, pz) into dynamic batch offset list
													addr_stack @a0, frame.offs_p
													addr_stack @a1, frame.offs_cap
													addr_stack @a2, frame.offs_cnt
													a3 = mem64[stack + frame.px]
													a4 = mem64[stack + frame.py]
													a5 = mem64[stack + frame.pz]
													invoke _eval_offs_push
													if r0 ~= abi0.REGI_OK then
														mem64[stack + frame.status] = r0
														t0 = 2
														mem64[stack + frame.ekind] = t0
														break
													end

													// Strictly require ',' (followed by another '(') or ']' after each tuple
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
													if a1 == ']' then
														t0 += 1
														mem64[curp + EvalCur.pos] = t0
														break
													elseif a1 == ',' then
														t0 += 1
														mem64[curp + EvalCur.pos] = t0
													else
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.status] = t0
														break
													end
												until curp == 0
											end
										end
									end
								end
							end
						end
					end
				else
					// Standard single-position CSG boolean
					a0 = mp
					a1 = tool_mp
					a2 = mem64[stack + frame.op]
					addr_stack @a3, frame.tmp_mesh
					invoke csg.boolean
					if r0 ~= abi0.REGI_OK then
						mem64[stack + frame.status] = r0
						t0 = 2
						mem64[stack + frame.ekind] = t0
					else
						a0 = mp
						invoke em.free
						a0 = mp
						addr_stack @a1, frame.tmp_mesh
						a2 = abi0.EditMesh.SIZE
						invoke mem.copy
					end
				end

				// Apply any collected at:[...] offsets (batched single CSG cut if disjoint!) and free offset buffer
				t0 = mem64[stack + frame.offs_p]
				if t0 ~= 0 then
					t1 = mem64[stack + frame.status]
					if t1 == 0 then
						a4 = mem64[stack + frame.offs_cnt]
						if a4 >u 0 then
							a0 = mp
							a1 = tool_mp
							a2 = mem64[stack + frame.op]
							a3 = t0
							invoke _eval_csg_apply_offsets
							if r0 ~= abi0.REGI_OK then
								mem64[stack + frame.status] = r0
								t1 = 2
								mem64[stack + frame.ekind] = t1
							end
						end
					end
					a0 = mem64[stack + frame.offs_p]
					a1 = mem64[stack + frame.offs_cap]
					invoke vm.free
				end

				// Always free owned tool_mesh
				a0 = tool_mp
				invoke em.free
			end

			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// ---- Wave 5C Level-4 Helper: Full Mesh Pipeline (mesh_src + '|' op(...)* including CSG & SDF blends!) ----
// _eval_full_pipe(arg0=*EvalSession, arg1=*StoreTx, arg2=*EvalCur, arg3=*EditMesh mp, arg4=*u64 intent_p, arg5=skip_src) -> (ret0=status, ret1=ekind)
align 4
_eval_full_pipe:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tool_mesh: u8[96], kw_span: u64[2], arg_v0: u64, arg_v1: u64, sdf_kind: u64, status: i64, ekind: u64), align 16
			let sess @ abi.s0, tx @ abi.s1, curp @ abi.s2, mp @ abi.s3, intentp @ abi.s4
			sess = a0
			tx = a1
			curp = a2
			mp = a3
			intentp = a4
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0

			if a5 == 0 then
				a0 = sess
				a1 = tx
				a2 = curp
				a3 = mp
				a4 = intentp
				invoke _eval_prim_or_ident
				if r0 ~= 0 then
					mem64[stack + frame.status] = r0
					mem64[stack + frame.ekind] = r1
				end
			end

			t0 = mem64[stack + frame.status]
			if t0 == 0 then
				repeat
					a0 = curp
					invoke _cur_skip_ws
					t0 = mem64[curp + EvalCur.pos]
					t1 = mem64[curp + EvalCur.len]
					if t0 >=u t1 then
						break
					end
					a0 = mem64[curp + EvalCur.src]
					a1 = mem8[a0 + t0]
					if a1 ~= '|' then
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
									end
								end
							end
						end
					end
					addr_stack @a5, frame.kw_span
					mem64[a5 + 0] = r0
					mem64[a5 + 8] = r1

					a0 = curp
					invoke _cur_skip_ws
					t0 = mem64[curp + EvalCur.pos]
					t1 = mem64[curp + EvalCur.len]
					a1 = 0
					if t0 <u t1 then
						a0 = mem64[curp + EvalCur.src]
						a1 = mem8[a0 + t0]
					end
					if a1 ~= '(' then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.status] = t0
						break
					end
					t0 += 1
					mem64[curp + EvalCur.pos] = t0

					// Check CSG ops: cut | union | intersect
					addr_stack @a5, frame.kw_span
					a0 = mem64[a5 + 0]
					a1 = mem64[a5 + 8]
					addr @a2, s_kw_cut
					a3 = 3
					invoke _span_eq_lit
					if r0 ~= 0 then
						a0 = sess
						a1 = tx
						a2 = curp
						a3 = mp
						a4 = csg.CsgOp.CUT
						invoke _eval_csg_op
						if r0 ~= abi0.REGI_OK then
							mem64[stack + frame.status] = r0
							mem64[stack + frame.ekind] = r1
							break
						end
					else
						addr_stack @a5, frame.kw_span
						a0 = mem64[a5 + 0]
						a1 = mem64[a5 + 8]
						addr @a2, s_kw_union
						a3 = 5
						invoke _span_eq_lit
						if r0 ~= 0 then
							a0 = sess
							a1 = tx
							a2 = curp
							a3 = mp
							a4 = csg.CsgOp.UNION
							invoke _eval_csg_op
							if r0 ~= abi0.REGI_OK then
								mem64[stack + frame.status] = r0
								mem64[stack + frame.ekind] = r1
								break
							end
						else
							addr_stack @a5, frame.kw_span
							a0 = mem64[a5 + 0]
							a1 = mem64[a5 + 8]
							addr @a2, s_kw_intersect
							a3 = 9
							invoke _span_eq_lit
							if r0 ~= 0 then
								a0 = sess
								a1 = tx
								a2 = curp
								a3 = mp
								a4 = csg.CsgOp.INTERSECT
								invoke _eval_csg_op
								if r0 ~= abi0.REGI_OK then
									mem64[stack + frame.status] = r0
									mem64[stack + frame.ekind] = r1
									break
								end
							else
								// Check composable Mesh-SDF blends: sdf_union(Tool, k[, pitch]) | sdf_cut(Tool, k[, pitch])
								t0 = 99
								mem64[stack + frame.sdf_kind] = t0
								addr_stack @a5, frame.kw_span
								a0 = mem64[a5 + 0]
								a1 = mem64[a5 + 8]
								addr @a2, s_kw_sdf_union
								a3 = 9
								invoke _span_eq_lit
								if r0 ~= 0 then
									t0 = 0
									mem64[stack + frame.sdf_kind] = t0
								else
									addr_stack @a5, frame.kw_span
									a0 = mem64[a5 + 0]
									a1 = mem64[a5 + 8]
									addr @a2, s_kw_sdf_cut
									a3 = 7
									invoke _span_eq_lit
									if r0 ~= 0 then
										t0 = 1
										mem64[stack + frame.sdf_kind] = t0
									end
								end

								t0 = mem64[stack + frame.sdf_kind]
								if t0 ~= 99 then
									a0 = sess
									a1 = tx
									a2 = curp
									addr_stack @a3, frame.tool_mesh
									invoke _eval_tool_mesh
									if r0 ~= 0 then
										mem64[stack + frame.status] = r0
										mem64[stack + frame.ekind] = r1
										break
									end
									t0 = 0
									mem64[stack + frame.arg_v0] = t0    // k (default 0)
									mem64[stack + frame.arg_v1] = t0    // pitch (default 0 -> auto)
									a0 = curp
									invoke _cur_skip_ws
									t0 = mem64[curp + EvalCur.pos]
									t1 = mem64[curp + EvalCur.len]
									a1 = 0
									if t0 <u t1 then
										a0 = mem64[curp + EvalCur.src]
										a1 = mem8[a0 + t0]
									end
									if a1 == ',' then
										t0 += 1
										mem64[curp + EvalCur.pos] = t0
										a0 = sess
										a1 = curp
										invoke _eval_expr_len
										if r1 ~= 0 then
											mem64[stack + frame.status] = r1
											addr_stack @a0, frame.tool_mesh
											invoke em.free
											break
										end
										mem64[stack + frame.arg_v0] = r0
										a0 = curp
										invoke _cur_skip_ws
										t0 = mem64[curp + EvalCur.pos]
										t1 = mem64[curp + EvalCur.len]
										a1 = 0
										if t0 <u t1 then
											a0 = mem64[curp + EvalCur.src]
											a1 = mem8[a0 + t0]
										end
										if a1 == ',' then
											t0 += 1
											mem64[curp + EvalCur.pos] = t0
											a0 = sess
											a1 = curp
											invoke _eval_expr_len
											if r1 ~= 0 then
												mem64[stack + frame.status] = r1
												addr_stack @a0, frame.tool_mesh
												invoke em.free
												break
											end
											mem64[stack + frame.arg_v1] = r0
										end
									end
									a0 = mp
									addr_stack @a1, frame.tool_mesh
									a2 = mem64[stack + frame.sdf_kind]
									a3 = mem64[stack + frame.arg_v0]
									a4 = mem64[stack + frame.arg_v1]
									a5 = sess
									invoke _eval_sdf_mesh_op
									mem64[stack + frame.status] = r0
									addr_stack @a0, frame.tool_mesh
									invoke em.free
									t0 = mem64[stack + frame.status]
									if t0 ~= abi0.REGI_OK then
										t0 = 2
										mem64[stack + frame.ekind] = t0
										break
									end
								else
									// All non-CSG pipe ops
									a0 = sess
									a1 = tx
									a2 = curp
									a3 = mp
									a4 = intentp
									addr_stack @a5, frame.kw_span
									invoke _eval_pipe_op_non_csg
									if r0 ~= abi0.REGI_OK then
										mem64[stack + frame.status] = r0
										mem64[stack + frame.ekind] = r1
										break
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
					a1 = 0
					if t0 <u t1 then
						a0 = mem64[curp + EvalCur.src]
						a1 = mem8[a0 + t0]
					end
					if a1 ~= ')' then
						t0 = abi0.REGI_ERR_PARSE
						mem64[stack + frame.status] = t0
						break
					end
					t0 += 1
					mem64[curp + EvalCur.pos] = t0
				until curp == 0
			end

			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// ---- Query ?section(Part, z): Horizontal Plane Cross-Section Slicer ----
// _eval_query_section(arg0=*EditMesh mp, arg1=name_p, arg2=name_l, arg3=z_f64, arg4=*ByteBuf outb) -> ret0=REGI_OK|OOM
align 4
_eval_query_section:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(name_p: u64, name_l: u64, z_val: u64, outb: u64, seg_buf: u64, seg_sz: u64, vis_p: u64, seg_n: u64, area2: u64, perim: u64, loops: u64, px: u64, py: u64, qx: u64, qy: u64, has_p: u64, has_q: u64, ei: u64, va: u64, vb: u64, da: u64, db: u64, a_blw: u64, b_blw: u64, tt: u64, ix: u64, iy: u64, cur_x: u64, cur_y: u64, st_x: u64, st_y: u64, step: u64, j: u64, found: u64, best_j: i64, best_d: u64, zmin: u64, zmax: u64, dz: u64, z_eff: u64, vc: u64, do_slice: u64, coplanar: u64), align 16
			let mp @ abi.s0, tc @ abi.s1, ti @ abi.s2, sptr @ abi.s3, res @ abi.s4
			mp = a0
			mem64[stack + frame.name_p] = a1
			mem64[stack + frame.name_l] = a2
			mem64[stack + frame.z_val] = a3
			mem64[stack + frame.outb] = a4

			tc = mem32[mp + abi0.EditMesh.tri_count]
			t0 = mem32[mp + abi0.EditMesh.vert_count]
			mem64[stack + frame.vc] = t0
			t0 = 0
			mem64[stack + frame.seg_buf] = t0
			mem64[stack + frame.seg_sz] = t0
			mem64[stack + frame.vis_p] = t0
			mem64[stack + frame.seg_n] = t0
			mem64[stack + frame.area2] = t0
			mem64[stack + frame.perim] = t0
			mem64[stack + frame.loops] = t0
			mem64[stack + frame.do_slice] = t0
			res = abi0.REGI_OK

			// 1. Compute mesh AABB [zmin, zmax] and determine safe z_eff strictly off coplanar horizontal faces
			t0 = mem64[stack + frame.vc]
			if tc >u 0 then
				if t0 >u 0 then
					a0 = mem64[mp + abi0.EditMesh.verts_z]
					t1 = mem64[a0]
					mem64[stack + frame.zmin] = t1
					mem64[stack + frame.zmax] = t1
					ti = 1
					while ti <u t0 do
						a1 = ti
						a1 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a0 = mem64[a0 + a1]
						mem64[stack + frame.tt] = a0
						a1 = mem64[stack + frame.zmin]
						invoke fm.min
						mem64[stack + frame.zmin] = r0
						a0 = mem64[stack + frame.tt]
						a1 = mem64[stack + frame.zmax]
						invoke fm.max
						mem64[stack + frame.zmax] = r0
						ti += 1
						t0 = mem64[stack + frame.vc]
					end

					a0 = mem64[stack + frame.zmax]
					a1 = mem64[stack + frame.zmin]
					invoke fm.sub
					mem64[stack + frame.dz] = r0
					a0 := r0
					movi @a1, fm.F64_EPS
					invoke fm.cmp_gt
					if r0 ~= 0 then
						// Check z_val in [zmin - 1e-9, zmax + 1e-9]
						a0 = mem64[stack + frame.zmin]
						movi @a1, F64_1E_9
						invoke fm.sub
						a1 := r0
						a0 = mem64[stack + frame.z_val]
						invoke fm.cmp_lt
						if r0 == 0 then
							a0 = mem64[stack + frame.zmax]
							movi @a1, F64_1E_9
							invoke fm.add
							a1 := r0
							a0 = mem64[stack + frame.z_val]
							invoke fm.cmp_gt
							if r0 == 0 then
								t0 = 1
								mem64[stack + frame.do_slice] = t0

								// Compute z_eff nudged off zmin, zmax, and any coplanar interior vertex Z
								a0 = mem64[stack + frame.z_val]
								a1 = mem64[stack + frame.zmin]
								invoke fm.sub
								a0 := r0
								invoke fm.abs
								a0 := r0
								movi @a1, F64_1E_9
								invoke fm.cmp_le
								if r0 ~= 0 then
									a0 = mem64[stack + frame.dz]
									movi @a1, F64_1E_7
									invoke fm.mul
									a1 := r0
									a0 = mem64[stack + frame.zmin]
									invoke fm.add
									mem64[stack + frame.z_eff] = r0
								else
									a0 = mem64[stack + frame.z_val]
									a1 = mem64[stack + frame.zmax]
									invoke fm.sub
									a0 := r0
									invoke fm.abs
									a0 := r0
									movi @a1, F64_1E_9
									invoke fm.cmp_le
									if r0 ~= 0 then
										a0 = mem64[stack + frame.dz]
										movi @a1, F64_1E_7
										invoke fm.mul
										a1 := r0
										a0 = mem64[stack + frame.zmax]
										invoke fm.sub
										mem64[stack + frame.z_eff] = r0
									else
										t0 = mem64[stack + frame.z_val]
										mem64[stack + frame.z_eff] = t0
										ti = 0
										t0 = mem64[stack + frame.vc]
										while ti <u t0 do
											a1 = ti
											a1 <<= 3
											a0 = mem64[mp + abi0.EditMesh.verts_z]
											a0 = mem64[a0 + a1]
											a1 = mem64[stack + frame.z_val]
											invoke fm.sub
											a0 := r0
											invoke fm.abs
											a0 := r0
											movi @a1, F64_1E_9
											invoke fm.cmp_le
											if r0 ~= 0 then
												// Interior vertex at z_val: nudge by +1e-8 * dz clamped inside (zmin, zmax)
												a0 = mem64[stack + frame.dz]
												movi @a1, F64_1E_8
												invoke fm.mul
												a1 := r0
												a0 = mem64[stack + frame.z_val]
												invoke fm.add
												mem64[stack + frame.z_eff] = r0

												a0 = mem64[stack + frame.dz]
												movi @a1, F64_1E_7
												invoke fm.mul
												mem64[stack + frame.tt] = r0
												a1 := r0
												a0 = mem64[stack + frame.zmax]
												invoke fm.sub
												a1 := r0
												a0 = mem64[stack + frame.z_eff]
												invoke fm.min
												mem64[stack + frame.z_eff] = r0

												a0 = mem64[stack + frame.zmin]
												a1 = mem64[stack + frame.tt]
												invoke fm.add
												a1 := r0
												a0 = mem64[stack + frame.z_eff]
												invoke fm.max
												mem64[stack + frame.z_eff] = r0
												break
											end
											ti += 1
											t0 = mem64[stack + frame.vc]
										end
									end
								end
							end
						end
					end
				end
			end

			t0 = mem64[stack + frame.do_slice]
			if t0 ~= 0 then
				// Allocate seg_buf (tc * 32 B) + visited (tc B)
				t0 = tc
				t0 <<= 5
				t0 += tc
				t0 += 4095
				movi @t1, 0xFFFFFFFFFFFFF000
				t0 &= t1
				mem64[stack + frame.seg_sz] = t0
				a0 = t0
				invoke vm.alloc_rw
				if r0 == 0 then
					res = abi0.REGI_ERR_OOM
				else
					mem64[stack + frame.seg_buf] = r0
					t0 = tc
					t0 <<= 5
					t0 += r0
					mem64[stack + frame.vis_p] = t0

					// Slice every non-coplanar triangle against Z = z_eff using half-open (d >= 0 vs d < 0)
					ti = 0
					while ti <u tc do
						// Skip triangle if all 3 vertices lie within 1e-9 of z_eff (coplanar horizontal face)
						t0 = 1
						mem64[stack + frame.coplanar] = t0
						a1 = ti
						a1 <<= 2
						a0 = mem64[mp + abi0.EditMesh.tris_i0]
						a2 = mem32[a0 + a1]
						a2 <<= 3
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						a0 = mem64[a0 + a2]
						a1 = mem64[stack + frame.z_eff]
						invoke fm.sub
						a0 := r0
						invoke fm.abs
						a0 := r0
						movi @a1, F64_1E_9
						invoke fm.cmp_le
						if r0 == 0 then
							t0 = 0
							mem64[stack + frame.coplanar] = t0
						else
							a1 = ti
							a1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a2 = mem32[a0 + a1]
							a2 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a0 = mem64[a0 + a2]
							a1 = mem64[stack + frame.z_eff]
							invoke fm.sub
							a0 := r0
							invoke fm.abs
							a0 := r0
							movi @a1, F64_1E_9
							invoke fm.cmp_le
							if r0 == 0 then
								t0 = 0
								mem64[stack + frame.coplanar] = t0
							else
								a1 = ti
								a1 <<= 2
								a0 = mem64[mp + abi0.EditMesh.tris_i2]
								a2 = mem32[a0 + a1]
								a2 <<= 3
								a0 = mem64[mp + abi0.EditMesh.verts_z]
								a0 = mem64[a0 + a2]
								a1 = mem64[stack + frame.z_eff]
								invoke fm.sub
								a0 := r0
								invoke fm.abs
								a0 := r0
								movi @a1, F64_1E_9
								invoke fm.cmp_le
								if r0 == 0 then
									t0 = 0
									mem64[stack + frame.coplanar] = t0
								end
							end
						end

						t0 = mem64[stack + frame.coplanar]
						if t0 == 0 then
							t0 = 0
							mem64[stack + frame.has_p] = t0
							mem64[stack + frame.has_q] = t0
							mem64[stack + frame.ei] = t0
							while t0 <u 3 do
								a1 = ti
								a1 <<= 2
								if t0 == 0 then
									a0 = mem64[mp + abi0.EditMesh.tris_i0]
									a2 = mem32[a0 + a1]
									a0 = mem64[mp + abi0.EditMesh.tris_i1]
									a3 = mem32[a0 + a1]
								elseif t0 == 1 then
									a0 = mem64[mp + abi0.EditMesh.tris_i1]
									a2 = mem32[a0 + a1]
									a0 = mem64[mp + abi0.EditMesh.tris_i2]
									a3 = mem32[a0 + a1]
								else
									a0 = mem64[mp + abi0.EditMesh.tris_i2]
									a2 = mem32[a0 + a1]
									a0 = mem64[mp + abi0.EditMesh.tris_i0]
									a3 = mem32[a0 + a1]
								end
								mem64[stack + frame.va] = a2
								mem64[stack + frame.vb] = a3

								a0 = mem64[mp + abi0.EditMesh.verts_z]
								a2 <<= 3
								a0 = mem64[a0 + a2]
								a1 = mem64[stack + frame.z_eff]
								invoke fm.sub
								mem64[stack + frame.da] = r0
								a0 := r0
								a1 = fm.F64_ZERO
								invoke fm.cmp_lt
								mem64[stack + frame.a_blw] = r0

								a0 = mem64[mp + abi0.EditMesh.verts_z]
								a3 = mem64[stack + frame.vb]
								a3 <<= 3
								a0 = mem64[a0 + a3]
								a1 = mem64[stack + frame.z_eff]
								invoke fm.sub
								mem64[stack + frame.db] = r0
								a0 := r0
								a1 = fm.F64_ZERO
								invoke fm.cmp_lt
								mem64[stack + frame.b_blw] = r0

								t0 = mem64[stack + frame.a_blw]
								t1 = mem64[stack + frame.b_blw]
								if t0 ~= t1 then
									// Edge crosses Z = z_eff! t = da / (da - db)
									a0 = mem64[stack + frame.da]
									a1 = mem64[stack + frame.db]
									invoke fm.sub
									a1 := r0
									a0 = mem64[stack + frame.da]
									invoke fm.div
									mem64[stack + frame.tt] = r0

									a3 = mem64[mp + abi0.EditMesh.verts_x]
									a0 = mem64[stack + frame.va]
									a0 <<= 3
									a0 = mem64[a3 + a0]
									a1 = mem64[stack + frame.vb]
									a1 <<= 3
									a1 = mem64[a3 + a1]
									a2 = mem64[stack + frame.tt]
									invoke fm.lerp
									mem64[stack + frame.ix] = r0

									a3 = mem64[mp + abi0.EditMesh.verts_y]
									a0 = mem64[stack + frame.va]
									a0 <<= 3
									a0 = mem64[a3 + a0]
									a1 = mem64[stack + frame.vb]
									a1 <<= 3
									a1 = mem64[a3 + a1]
									a2 = mem64[stack + frame.tt]
									invoke fm.lerp
									mem64[stack + frame.iy] = r0

									t0 = mem64[stack + frame.a_blw]
									if t0 == 0 then
										// above -> below: oriented segment START P
										t1 = mem64[stack + frame.ix]
										mem64[stack + frame.px] = t1
										t1 = mem64[stack + frame.iy]
										mem64[stack + frame.py] = t1
										t1 = 1
										mem64[stack + frame.has_p] = t1
									else
										// below -> above: oriented segment END Q
										t1 = mem64[stack + frame.ix]
										mem64[stack + frame.qx] = t1
										t1 = mem64[stack + frame.iy]
										mem64[stack + frame.qy] = t1
										t1 = 1
										mem64[stack + frame.has_q] = t1
									end
								end

								t0 = mem64[stack + frame.ei]
								t0 += 1
								mem64[stack + frame.ei] = t0
							end

							t0 = mem64[stack + frame.has_p]
							t1 = mem64[stack + frame.has_q]
							if t0 ~= 0 then
								if t1 ~= 0 then
									a0 = mem64[stack + frame.qx]
									a1 = mem64[stack + frame.px]
									invoke fm.sub
									mem64[stack + frame.ix] = r0
									a0 = mem64[stack + frame.qy]
									a1 = mem64[stack + frame.py]
									invoke fm.sub
									a1 := r0
									a0 = mem64[stack + frame.ix]
									invoke fm.hypot
									mem64[stack + frame.tt] = r0
									a0 := r0
									movi @a1, fm.F64_EPS
									invoke fm.cmp_gt
									if r0 ~= 0 then
										// Accumulate perimeter
										a0 = mem64[stack + frame.perim]
										a1 = mem64[stack + frame.tt]
										invoke fm.add
										mem64[stack + frame.perim] = r0

										// Accumulate 2 * signed shoelace area: px*qy - qx*py
										a0 = mem64[stack + frame.px]
										a1 = mem64[stack + frame.qy]
										invoke fm.mul
										mem64[stack + frame.ix] = r0
										a0 = mem64[stack + frame.qx]
										a1 = mem64[stack + frame.py]
										invoke fm.mul
										a1 := r0
										a0 = mem64[stack + frame.ix]
										invoke fm.sub
										a1 := r0
										a0 = mem64[stack + frame.area2]
										invoke fm.add
										mem64[stack + frame.area2] = r0

										// Store segment (px, py, qx, qy)
										t0 = mem64[stack + frame.seg_n]
										sptr = t0
										sptr <<= 5
										a0 = mem64[stack + frame.seg_buf]
										sptr += a0
										t1 = mem64[stack + frame.px]
										mem64[sptr + 0] = t1
										t1 = mem64[stack + frame.py]
										mem64[sptr + 8] = t1
										t1 = mem64[stack + frame.qx]
										mem64[sptr + 16] = t1
										t1 = mem64[stack + frame.qy]
										mem64[sptr + 24] = t1
										t0 += 1
										mem64[stack + frame.seg_n] = t0
									end
								end
							end
						end

						ti += 1
					end

					// Count closed loops via nearest-endpoint chaining (tol 1e-6 m, min 3 segments per closed loop)
					ti = 0
					t1 = mem64[stack + frame.seg_n]
					while ti <u t1 do
						a0 = mem64[stack + frame.vis_p]
						a1 = mem8[a0 + ti]
						if a1 == 0 then
							a1 = 1
							mem8[a0 + ti] = a1
							sptr = ti
							sptr <<= 5
							a0 = mem64[stack + frame.seg_buf]
							sptr += a0
							t0 = mem64[sptr + 0]
							mem64[stack + frame.st_x] = t0
							t0 = mem64[sptr + 8]
							mem64[stack + frame.st_y] = t0
							t0 = mem64[sptr + 16]
							mem64[stack + frame.cur_x] = t0
							t0 = mem64[sptr + 24]
							mem64[stack + frame.cur_y] = t0

							t0 = 0
							mem64[stack + frame.step] = t0
							while t0 <u t1 do
								// Find nearest unvisited segment j whose start matches cur within 1e-6 m
								t0 = -1
								mem64[stack + frame.best_j] = t0
								movi @t0, fm.F64_POS_INF
								mem64[stack + frame.best_d] = t0
								t0 = 0
								mem64[stack + frame.j] = t0
								t1 = mem64[stack + frame.seg_n]
								while t0 <u t1 do
									a0 = mem64[stack + frame.vis_p]
									a1 = mem8[a0 + t0]
									if a1 == 0 then
										sptr = t0
										sptr <<= 5
										a0 = mem64[stack + frame.seg_buf]
										sptr += a0
										a0 = mem64[sptr + 0]
										a1 = mem64[stack + frame.cur_x]
										invoke fm.sub
										a0 := r0
										invoke fm.abs
										mem64[stack + frame.ix] = r0
										a0 := r0
										movi @a1, UNIT_UM_F64
										invoke fm.cmp_le
										if r0 ~= 0 then
											a0 = mem64[sptr + 8]
											a1 = mem64[stack + frame.cur_y]
											invoke fm.sub
											a0 := r0
											invoke fm.abs
											mem64[stack + frame.iy] = r0
											a0 := r0
											movi @a1, UNIT_UM_F64
											invoke fm.cmp_le
											if r0 ~= 0 then
												a0 = mem64[stack + frame.ix]
												a1 = mem64[stack + frame.iy]
												invoke fm.add
												mem64[stack + frame.tt] = r0
												a0 := r0
												a1 = mem64[stack + frame.best_d]
												invoke fm.cmp_lt
												if r0 ~= 0 then
													t0 = mem64[stack + frame.tt]
													mem64[stack + frame.best_d] = t0
													t0 = mem64[stack + frame.j]
													mem64[stack + frame.best_j] = t0
												end
											end
										end
									end
									t0 = mem64[stack + frame.j]
									t0 += 1
									mem64[stack + frame.j] = t0
									t1 = mem64[stack + frame.seg_n]
								end

								// Close loop once >= 3 segments chained (step >= 2) and start is within tol & <= nearest unvisited
								t0 = 0
								mem64[stack + frame.found] = t0
								t0 = mem64[stack + frame.step]
								if t0 >=u 2 then
									a0 = mem64[stack + frame.cur_x]
									a1 = mem64[stack + frame.st_x]
									invoke fm.sub
									a0 := r0
									invoke fm.abs
									mem64[stack + frame.ix] = r0
									a0 := r0
									movi @a1, UNIT_UM_F64
									invoke fm.cmp_le
									if r0 ~= 0 then
										a0 = mem64[stack + frame.cur_y]
										a1 = mem64[stack + frame.st_y]
										invoke fm.sub
										a0 := r0
										invoke fm.abs
										mem64[stack + frame.iy] = r0
										a0 := r0
										movi @a1, UNIT_UM_F64
										invoke fm.cmp_le
										if r0 ~= 0 then
											a0 = mem64[stack + frame.ix]
											a1 = mem64[stack + frame.iy]
											invoke fm.add
											a0 := r0
											a1 = mem64[stack + frame.best_d]
											invoke fm.cmp_le
											if r0 ~= 0 then
												t0 = mem64[stack + frame.loops]
												t0 += 1
												mem64[stack + frame.loops] = t0
												t0 = 1
												mem64[stack + frame.found] = t0
											end
										end
									end
								end

								t0 = mem64[stack + frame.found]
								if t0 ~= 0 then
									break
								end

								t0 = mem64[stack + frame.best_j]
								if t0 <s 0 then
									break
								end
								a0 = mem64[stack + frame.vis_p]
								a1 = 1
								mem8[a0 + t0] = a1
								sptr = t0
								sptr <<= 5
								a0 = mem64[stack + frame.seg_buf]
								sptr += a0
								a0 = mem64[sptr + 16]
								mem64[stack + frame.cur_x] = a0
								a0 = mem64[sptr + 24]
								mem64[stack + frame.cur_y] = a0
								t0 = mem64[stack + frame.step]
								t0 += 1
								mem64[stack + frame.step] = t0
								t1 = mem64[stack + frame.seg_n]
							end
						end
						ti += 1
						t1 = mem64[stack + frame.seg_n]
					end

					a0 = mem64[stack + frame.seg_buf]
					a1 = mem64[stack + frame.seg_sz]
					invoke vm.free
				end
			end

			if res == abi0.REGI_OK then
				// area = 0.5 * area2
				a0 = mem64[stack + frame.area2]
				movi @a1, fm.F64_HALF
				invoke fm.mul
				a0 := r0
				invoke fm.canon_zero
				mem64[stack + frame.area2] = r0

				// Print "section(<Name>, z=<z>): loops=<L> area=<A> perim=<P>\n"
				a0 = mem64[stack + frame.outb]
				addr @a1, s_sec_pre
				a2 = 8
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.name_p]
				a2 = mem64[stack + frame.name_l]
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				addr @a1, s_sec_z
				a2 = 4
				invoke bb.push_bytes
				a0 = mem64[stack + frame.z_val]
				invoke fm.canon_zero
				a1 := r0
				a0 = mem64[stack + frame.outb]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				addr @a1, s_sec_loops
				a2 = 9
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.loops]
				invoke bb.push_u64_dec
				a0 = mem64[stack + frame.outb]
				addr @a1, s_sec_area
				a2 = 6
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.area2]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				addr @a1, s_sec_perim
				a2 = 7
				invoke bb.push_bytes
				a0 = mem64[stack + frame.perim]
				invoke fm.canon_zero
				a1 := r0
				a0 = mem64[stack + frame.outb]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				a1 = 10
				invoke bb.push_u8
			end

			r0 = res
		end
		ret
	end

// ---- Query ?features(Part): Deterministic Geometric Fact Summary ----
// _eval_query_features(arg0=*EditMesh mp, arg1=name_p, arg2=name_l, arg3=*ByteBuf outb) -> ret0=REGI_OK|OOM
align 4
_eval_query_features:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], v0: u8[24], v1: u8[24], v2: u8[24], e1: u8[24], e2: u8[24], nrm: u8[24], unrm: u8[24], rc: u8[24], tri_buf: u8[72], name_p: u64, name_l: u64, outb: u64, dx: u64, dy: u64, dz: u64, c2x: u64, c2y: u64, c2z: u64, tol: u64, tol_sq: u64, lo_x: u64, hi_x: u64, lo_y: u64, hi_y: u64, lo_z: u64, hi_z: u64, a_pz: u64, a_nz: u64, a_px: u64, a_nx: u64, a_py: u64, a_ny: u64, a_ob: u64, tri_a: u64, sym_x: u64, sym_y: u64, sym_z: u64, ax: u64, vi: u64, vj: u64, step: u64, ok_v: u64), align 16
			let mp @ abi.s0, tc @ abi.s1, vc @ abi.s2, ti @ abi.s3, res @ abi.s4
			mp = a0
			mem64[stack + frame.name_p] = a1
			mem64[stack + frame.name_l] = a2
			mem64[stack + frame.outb] = a3

			a0 = mp
			addr_stack @a1, frame.inv
			invoke cad_ops.fast_compute_invariants
			res = r0

			if res == abi0.REGI_OK then
				// Bounding box size = (dx, dy, dz) and doubled centers c2 = min + max
				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
				a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
				invoke fm.sub
				a0 := r0
				invoke fm.canon_zero
				mem64[stack + frame.dx] = r0
				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
				a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
				invoke fm.add
				mem64[stack + frame.c2x] = r0

				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
				a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
				invoke fm.sub
				a0 := r0
				invoke fm.canon_zero
				mem64[stack + frame.dy] = r0
				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
				a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
				invoke fm.add
				mem64[stack + frame.c2y] = r0

				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
				a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
				invoke fm.sub
				a0 := r0
				invoke fm.canon_zero
				mem64[stack + frame.dz] = r0
				addr_stack @t0, frame.inv
				a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
				a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
				invoke fm.add
				mem64[stack + frame.c2z] = r0

				// tol = max(diag * 1e-4, 1e-6), tol_sq = tol * tol
				a0 = mem64[stack + frame.dx]
				a1 = a0
				invoke fm.mul
				mem64[stack + frame.tol] = r0
				a0 = mem64[stack + frame.dy]
				a1 = a0
				invoke fm.mul
				a1 := r0
				a0 = mem64[stack + frame.tol]
				invoke fm.add
				mem64[stack + frame.tol] = r0
				a0 = mem64[stack + frame.dz]
				a1 = a0
				invoke fm.mul
				a1 := r0
				a0 = mem64[stack + frame.tol]
				invoke fm.add
				a0 := r0
				invoke fm.sqrt
				a0 := r0
				movi @a1, F64_1E_4
				invoke fm.mul
				a0 := r0
				movi @a1, UNIT_UM_F64
				invoke fm.max
				mem64[stack + frame.tol] = r0
				a0 := r0
				a1 = a0
				invoke fm.mul
				mem64[stack + frame.tol_sq] = r0

				// 1. Dominant planar face orientation areas (+z/-z/+x/-x/+y/-y/oblique)
				t0 = 0
				mem64[stack + frame.a_pz] = t0
				mem64[stack + frame.a_nz] = t0
				mem64[stack + frame.a_px] = t0
				mem64[stack + frame.a_nx] = t0
				mem64[stack + frame.a_py] = t0
				mem64[stack + frame.a_ny] = t0
				mem64[stack + frame.a_ob] = t0

				tc = mem32[mp + abi0.EditMesh.tri_count]
				ti = 0
				while ti <u tc do
					a1 = ti
					a1 <<= 2
					a0 = mem64[mp + abi0.EditMesh.tris_i0]
					a2 = mem32[a0 + a1]
					a2 <<= 3
					addr_stack @t0, frame.v0
					a0 = mem64[mp + abi0.EditMesh.verts_x]
					t1 = mem64[a0 + a2]
					mem64[t0 + 0] = t1
					a0 = mem64[mp + abi0.EditMesh.verts_y]
					t1 = mem64[a0 + a2]
					mem64[t0 + 8] = t1
					a0 = mem64[mp + abi0.EditMesh.verts_z]
					t1 = mem64[a0 + a2]
					mem64[t0 + 16] = t1

					a0 = mem64[mp + abi0.EditMesh.tris_i1]
					a2 = mem32[a0 + a1]
					a2 <<= 3
					addr_stack @t0, frame.v1
					a0 = mem64[mp + abi0.EditMesh.verts_x]
					t1 = mem64[a0 + a2]
					mem64[t0 + 0] = t1
					a0 = mem64[mp + abi0.EditMesh.verts_y]
					t1 = mem64[a0 + a2]
					mem64[t0 + 8] = t1
					a0 = mem64[mp + abi0.EditMesh.verts_z]
					t1 = mem64[a0 + a2]
					mem64[t0 + 16] = t1

					a0 = mem64[mp + abi0.EditMesh.tris_i2]
					a2 = mem32[a0 + a1]
					a2 <<= 3
					addr_stack @t0, frame.v2
					a0 = mem64[mp + abi0.EditMesh.verts_x]
					t1 = mem64[a0 + a2]
					mem64[t0 + 0] = t1
					a0 = mem64[mp + abi0.EditMesh.verts_y]
					t1 = mem64[a0 + a2]
					mem64[t0 + 8] = t1
					a0 = mem64[mp + abi0.EditMesh.verts_z]
					t1 = mem64[a0 + a2]
					mem64[t0 + 16] = t1

					addr_stack @a0, frame.e1
					addr_stack @a1, frame.v1
					addr_stack @a2, frame.v0
					invoke fm.vec3_sub
					addr_stack @a0, frame.e2
					addr_stack @a1, frame.v2
					addr_stack @a2, frame.v0
					invoke fm.vec3_sub
					addr_stack @a0, frame.e1
					addr_stack @a1, frame.e2
					addr_stack @a2, frame.nrm
					invoke fm.vec3_cross
					addr_stack @a0, frame.nrm
					addr_stack @a1, frame.unrm
					invoke fm.vec3_norm
					mem64[stack + frame.tri_a] = r0
					a0 := r0
					movi @a1, fm.F64_EPS
					invoke fm.cmp_gt
					if r0 ~= 0 then
						a0 = mem64[stack + frame.tri_a]
						movi @a1, fm.F64_HALF
						invoke fm.mul
						mem64[stack + frame.tri_a] = r0

						// Classify normal into +z/-z/+x/-x/+y/-y/oblique (|dot| >= 0.99)
						addr_stack @t0, frame.unrm
						a0 = mem64[t0 + 16]
						movi @a1, F64_099
						invoke fm.cmp_lt
						if r0 == 0 then
							a0 = mem64[stack + frame.a_pz]
							a1 = mem64[stack + frame.tri_a]
							invoke fm.add
							mem64[stack + frame.a_pz] = r0
						else
							addr_stack @t0, frame.unrm
							a0 = mem64[t0 + 16]
							movi @a1, F64_NEG_099
							invoke fm.cmp_le
							if r0 ~= 0 then
								a0 = mem64[stack + frame.a_nz]
								a1 = mem64[stack + frame.tri_a]
								invoke fm.add
								mem64[stack + frame.a_nz] = r0
							else
								addr_stack @t0, frame.unrm
								a0 = mem64[t0 + 0]
								movi @a1, F64_099
								invoke fm.cmp_lt
								if r0 == 0 then
									a0 = mem64[stack + frame.a_px]
									a1 = mem64[stack + frame.tri_a]
									invoke fm.add
									mem64[stack + frame.a_px] = r0
								else
									addr_stack @t0, frame.unrm
									a0 = mem64[t0 + 0]
									movi @a1, F64_NEG_099
									invoke fm.cmp_le
									if r0 ~= 0 then
										a0 = mem64[stack + frame.a_nx]
										a1 = mem64[stack + frame.tri_a]
										invoke fm.add
										mem64[stack + frame.a_nx] = r0
									else
										addr_stack @t0, frame.unrm
										a0 = mem64[t0 + 8]
										movi @a1, F64_099
										invoke fm.cmp_lt
										if r0 == 0 then
											a0 = mem64[stack + frame.a_py]
											a1 = mem64[stack + frame.tri_a]
											invoke fm.add
											mem64[stack + frame.a_py] = r0
										else
											addr_stack @t0, frame.unrm
											a0 = mem64[t0 + 8]
											movi @a1, F64_NEG_099
											invoke fm.cmp_le
											if r0 ~= 0 then
												a0 = mem64[stack + frame.a_ny]
												a1 = mem64[stack + frame.tri_a]
												invoke fm.add
												mem64[stack + frame.a_ny] = r0
											else
												a0 = mem64[stack + frame.a_ob]
												a1 = mem64[stack + frame.tri_a]
												invoke fm.add
												mem64[stack + frame.a_ob] = r0
											end
										end
									end
								end
							end
						end
					end
					ti += 1
				end

				// 2. 3-axis geometric reflection symmetry: every reflected triangle centroid must lie within tol of mesh surface
				t0 = 1
				mem64[stack + frame.sym_x] = t0
				mem64[stack + frame.sym_y] = t0
				mem64[stack + frame.sym_z] = t0
				if tc == 0 then
					t0 = 0
					mem64[stack + frame.sym_x] = t0
					mem64[stack + frame.sym_y] = t0
					mem64[stack + frame.sym_z] = t0
				else
					// Stride = max(1, tc >> 11) so all <2048-tri CAD meshes check 100% of triangles while huge meshes stay bounded
					t0 = tc
					t0 >>= 11
					if t0 == 0 then
						t0 = 1
					end
					mem64[stack + frame.step] = t0

					t0 = 0
					mem64[stack + frame.ax] = t0
					while t0 <u 3 do
						t1 = 1
						mem64[stack + frame.ok_v] = t1
						t1 = 0
						mem64[stack + frame.vi] = t1
						while t1 <u tc do
							// Load triangle vi and compute its centroid c_i = (v0 + v1 + v2) / 3
							a0 = mp
							a1 = t1
							addr_stack @a2, frame.tri_buf
							invoke em._load_tri

							addr_stack @t0, frame.tri_buf
							a0 = mem64[t0 + 0]
							a1 = mem64[t0 + 24]
							invoke fm.add
							addr_stack @t0, frame.tri_buf
							a0 := r0
							a1 = mem64[t0 + 48]
							invoke fm.add
							a0 := r0
							movi @a1, F64_THREE
							invoke fm.div
							addr_stack @t0, frame.rc
							mem64[t0 + 0] = r0

							addr_stack @t0, frame.tri_buf
							a0 = mem64[t0 + 8]
							a1 = mem64[t0 + 32]
							invoke fm.add
							addr_stack @t0, frame.tri_buf
							a0 := r0
							a1 = mem64[t0 + 56]
							invoke fm.add
							a0 := r0
							movi @a1, F64_THREE
							invoke fm.div
							addr_stack @t0, frame.rc
							mem64[t0 + 8] = r0

							addr_stack @t0, frame.tri_buf
							a0 = mem64[t0 + 16]
							a1 = mem64[t0 + 40]
							invoke fm.add
							addr_stack @t0, frame.tri_buf
							a0 := r0
							a1 = mem64[t0 + 64]
							invoke fm.add
							a0 := r0
							movi @a1, F64_THREE
							invoke fm.div
							addr_stack @t0, frame.rc
							mem64[t0 + 16] = r0

							// Reflect centroid across bbox center plane on axis ax: rc[ax] = c2[ax] - rc[ax]
							t0 = mem64[stack + frame.ax]
							if t0 == 0 then
								addr_stack @t1, frame.rc
								a0 = mem64[stack + frame.c2x]
								a1 = mem64[t1 + 0]
								invoke fm.sub
								addr_stack @t1, frame.rc
								mem64[t1 + 0] = r0
							elseif t0 == 1 then
								addr_stack @t1, frame.rc
								a0 = mem64[stack + frame.c2y]
								a1 = mem64[t1 + 8]
								invoke fm.sub
								addr_stack @t1, frame.rc
								mem64[t1 + 8] = r0
							else
								addr_stack @t1, frame.rc
								a0 = mem64[stack + frame.c2z]
								a1 = mem64[t1 + 16]
								invoke fm.sub
								addr_stack @t1, frame.rc
								mem64[t1 + 16] = r0
							end

							// Precompute [rc - tol, rc + tol] AABB cull window
							addr_stack @t1, frame.rc
							a0 = mem64[t1 + 0]
							a1 = mem64[stack + frame.tol]
							invoke fm.sub
							mem64[stack + frame.lo_x] = r0
							addr_stack @t1, frame.rc
							a0 = mem64[t1 + 0]
							a1 = mem64[stack + frame.tol]
							invoke fm.add
							mem64[stack + frame.hi_x] = r0

							addr_stack @t1, frame.rc
							a0 = mem64[t1 + 8]
							a1 = mem64[stack + frame.tol]
							invoke fm.sub
							mem64[stack + frame.lo_y] = r0
							addr_stack @t1, frame.rc
							a0 = mem64[t1 + 8]
							a1 = mem64[stack + frame.tol]
							invoke fm.add
							mem64[stack + frame.hi_y] = r0

							addr_stack @t1, frame.rc
							a0 = mem64[t1 + 16]
							a1 = mem64[stack + frame.tol]
							invoke fm.sub
							mem64[stack + frame.lo_z] = r0
							addr_stack @t1, frame.rc
							a0 = mem64[t1 + 16]
							a1 = mem64[stack + frame.tol]
							invoke fm.add
							mem64[stack + frame.hi_z] = r0

							// Verify rc lies within tol of at least one triangle tj of the mesh
							t0 = 0
							mem64[stack + frame.vj] = t0
							ti = 0                      // matched flag
							while t0 <u tc do
								a0 = mp
								a1 = t0
								addr_stack @a2, frame.tri_buf
								invoke em._load_tri

								vc = 0                  // cull flag (1 = disjoint AABB)
								addr_stack @t1, frame.tri_buf
								a0 = mem64[t1 + 0]
								a1 = mem64[stack + frame.lo_x]
								invoke fm.cmp_lt
								if r0 ~= 0 then
									addr_stack @t1, frame.tri_buf
									a0 = mem64[t1 + 24]
									a1 = mem64[stack + frame.lo_x]
									invoke fm.cmp_lt
									if r0 ~= 0 then
										addr_stack @t1, frame.tri_buf
										a0 = mem64[t1 + 48]
										a1 = mem64[stack + frame.lo_x]
										invoke fm.cmp_lt
										if r0 ~= 0 then
											vc = 1
										end
									end
								end
								if vc == 0 then
									addr_stack @t1, frame.tri_buf
									a0 = mem64[t1 + 0]
									a1 = mem64[stack + frame.hi_x]
									invoke fm.cmp_gt
									if r0 ~= 0 then
										addr_stack @t1, frame.tri_buf
										a0 = mem64[t1 + 24]
										a1 = mem64[stack + frame.hi_x]
										invoke fm.cmp_gt
										if r0 ~= 0 then
											addr_stack @t1, frame.tri_buf
											a0 = mem64[t1 + 48]
											a1 = mem64[stack + frame.hi_x]
											invoke fm.cmp_gt
											if r0 ~= 0 then
												vc = 1
											end
										end
									end
								end
								if vc == 0 then
									addr_stack @t1, frame.tri_buf
									a0 = mem64[t1 + 8]
									a1 = mem64[stack + frame.lo_y]
									invoke fm.cmp_lt
									if r0 ~= 0 then
										addr_stack @t1, frame.tri_buf
										a0 = mem64[t1 + 32]
										a1 = mem64[stack + frame.lo_y]
										invoke fm.cmp_lt
										if r0 ~= 0 then
											addr_stack @t1, frame.tri_buf
											a0 = mem64[t1 + 56]
											a1 = mem64[stack + frame.lo_y]
											invoke fm.cmp_lt
											if r0 ~= 0 then
												vc = 1
											end
										end
									end
								end
								if vc == 0 then
									addr_stack @t1, frame.tri_buf
									a0 = mem64[t1 + 8]
									a1 = mem64[stack + frame.hi_y]
									invoke fm.cmp_gt
									if r0 ~= 0 then
										addr_stack @t1, frame.tri_buf
										a0 = mem64[t1 + 32]
										a1 = mem64[stack + frame.hi_y]
										invoke fm.cmp_gt
										if r0 ~= 0 then
											addr_stack @t1, frame.tri_buf
											a0 = mem64[t1 + 56]
											a1 = mem64[stack + frame.hi_y]
											invoke fm.cmp_gt
											if r0 ~= 0 then
												vc = 1
											end
										end
									end
								end
								if vc == 0 then
									addr_stack @t1, frame.tri_buf
									a0 = mem64[t1 + 16]
									a1 = mem64[stack + frame.lo_z]
									invoke fm.cmp_lt
									if r0 ~= 0 then
										addr_stack @t1, frame.tri_buf
										a0 = mem64[t1 + 40]
										a1 = mem64[stack + frame.lo_z]
										invoke fm.cmp_lt
										if r0 ~= 0 then
											addr_stack @t1, frame.tri_buf
											a0 = mem64[t1 + 64]
											a1 = mem64[stack + frame.lo_z]
											invoke fm.cmp_lt
											if r0 ~= 0 then
												vc = 1
											end
										end
									end
								end
								if vc == 0 then
									addr_stack @t1, frame.tri_buf
									a0 = mem64[t1 + 16]
									a1 = mem64[stack + frame.hi_z]
									invoke fm.cmp_gt
									if r0 ~= 0 then
										addr_stack @t1, frame.tri_buf
										a0 = mem64[t1 + 40]
										a1 = mem64[stack + frame.hi_z]
										invoke fm.cmp_gt
										if r0 ~= 0 then
											addr_stack @t1, frame.tri_buf
											a0 = mem64[t1 + 64]
											a1 = mem64[stack + frame.hi_z]
											invoke fm.cmp_gt
											if r0 ~= 0 then
												vc = 1
											end
										end
									end
								end

								if vc == 0 then
									addr_stack @a0, frame.rc
									addr_stack @a1, frame.tri_buf
									invoke em._pt_tri_dist_sq
									a0 := r0
									a1 = mem64[stack + frame.tol_sq]
									invoke fm.cmp_le
									if r0 ~= 0 then
										ti = 1
										break
									end
								end

								t0 = mem64[stack + frame.vj]
								t0 += 1
								mem64[stack + frame.vj] = t0
							end

							if ti == 0 then
								t0 = 0
								mem64[stack + frame.ok_v] = t0
								break
							end
							t1 = mem64[stack + frame.vi]
							t0 = mem64[stack + frame.step]
							t1 += t0
							mem64[stack + frame.vi] = t1
						end

						t0 = mem64[stack + frame.ax]
						t1 = mem64[stack + frame.ok_v]
						if t0 == 0 then
							mem64[stack + frame.sym_x] = t1
						elseif t0 == 1 then
							mem64[stack + frame.sym_y] = t1
						else
							mem64[stack + frame.sym_z] = t1
						end
						t0 += 1
						mem64[stack + frame.ax] = t0
					end
				end

				// 3. Emit formatted summary:
				// features(<Name>): size=(dx,dy,dz) vol=<V> g=<G> sym=[sx,sy,sz] faces(+z=.. -z=.. +x=.. -x=.. +y=.. -y=.. oblique=..)\n
				a0 = mem64[stack + frame.outb]
				addr @a1, s_feat_pre
				a2 = 9
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.name_p]
				a2 = mem64[stack + frame.name_l]
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				addr @a1, s_feat_size
				a2 = 9
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.dx]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				a1 = ','
				invoke bb.push_u8
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.dy]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				a1 = ','
				invoke bb.push_u8
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.dz]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				a1 = ')'
				invoke bb.push_u8

				a0 = mem64[stack + frame.outb]
				addr @a1, s_obs_vol
				a2 = 5
				invoke bb.push_bytes
				addr_stack @t0, frame.inv
				a1 = mem64[t0 + abi0.MeshInvariants.volume]
				a0 = mem64[stack + frame.outb]
				invoke iou.push_f64_short

				a0 = mem64[stack + frame.outb]
				addr @a1, s_obs_g
				a2 = 3
				invoke bb.push_bytes
				addr_stack @t0, frame.inv
				a1 = mem32[t0 + abi0.MeshInvariants.genus]
				movi @t0, 0x80000000
				if a1 >=u t0 then
					movi @t0, 0xFFFFFFFF00000000
					a1 |= t0
				end
				a0 = mem64[stack + frame.outb]
				invoke bb.push_i64_dec

				a0 = mem64[stack + frame.outb]
				addr @a1, s_feat_sym
				a2 = 6
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.sym_x]
				invoke bb.push_u64_dec
				a0 = mem64[stack + frame.outb]
				a1 = ','
				invoke bb.push_u8
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.sym_y]
				invoke bb.push_u64_dec
				a0 = mem64[stack + frame.outb]
				a1 = ','
				invoke bb.push_u8
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.sym_z]
				invoke bb.push_u64_dec

				a0 = mem64[stack + frame.outb]
				addr @a1, s_feat_fpz
				a2 = 11
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.a_pz]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				addr @a1, s_feat_fnz
				a2 = 4
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.a_nz]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				addr @a1, s_feat_fpx
				a2 = 4
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.a_px]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				addr @a1, s_feat_fnx
				a2 = 4
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.a_nx]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				addr @a1, s_feat_fpy
				a2 = 4
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.a_py]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				addr @a1, s_feat_fny
				a2 = 4
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.a_ny]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				addr @a1, s_feat_fob
				a2 = 9
				invoke bb.push_bytes
				a0 = mem64[stack + frame.outb]
				a1 = mem64[stack + frame.a_ob]
				invoke iou.push_f64_short
				a0 = mem64[stack + frame.outb]
				a1 = ')'
				invoke bb.push_u8
				a0 = mem64[stack + frame.outb]
				a1 = 10
				invoke bb.push_u8
			end

			r0 = res
		end
		ret
	end

// ---- Wave 5C Helper: Parse 'def name(p1, p2, ...) = <body_until_semi_or_nl>' ----
// _eval_parse_def(arg0=*EvalSession, arg1=*EvalCur) -> ret0=REGI_OK|err
align 4
_eval_parse_def:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(spec: u8[352], bstart: u64, bend: u64, in_q: u64, rc: i64), align 16
			let sess @ abi.s0, curp @ abi.s1, specp @ abi.s2, pcnt @ abi.s3
			sess = a0
			curp = a1
			addr_stack @specp, frame.spec
			t0 = 0
			mem64[stack + frame.rc] = t0

			a0 = specp
			a1 = EvalMacro.SIZE
			invoke mem.zero

			// 1. Scan macro name
			a0 = curp
			invoke _cur_skip_ws
			a0 = curp
			invoke _cur_scan_ident
			if r1 == 0 then
				t0 = abi0.REGI_ERR_PARSE
				mem64[stack + frame.rc] = t0
			elseif r1 >u 31 then
				t0 = abi0.REGI_ERR_PARSE
				mem64[stack + frame.rc] = t0
			else
				mem32[specp + EvalMacro.name_len] = r1:32
				a2 := r1
				a1 = r0
				a0 = specp
				invoke mem.copy

				// 2. Expect '(' and scan 0..8 parameter names until ')'
				a0 = curp
				invoke _cur_skip_ws
				t0 = mem64[curp + EvalCur.pos]
				t1 = mem64[curp + EvalCur.len]
				a1 = 0
				if t0 <u t1 then
					a0 = mem64[curp + EvalCur.src]
					a1 = mem8[a0 + t0]
				end
				if a1 ~= '(' then
					t0 = abi0.REGI_ERR_PARSE
					mem64[stack + frame.rc] = t0
				else
					t0 += 1
					mem64[curp + EvalCur.pos] = t0
					pcnt = 0
					repeat
						a0 = curp
						invoke _cur_skip_ws
						t0 = mem64[curp + EvalCur.pos]
						t1 = mem64[curp + EvalCur.len]
						if t0 >=u t1 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.rc] = t0
							break
						end
						a0 = mem64[curp + EvalCur.src]
						a1 = mem8[a0 + t0]
						if a1 == ')' then
							t0 += 1
							mem64[curp + EvalCur.pos] = t0
							break
						end
						if a1 == ',' then
							t0 += 1
							mem64[curp + EvalCur.pos] = t0
							a0 = curp
							invoke _cur_skip_ws
						end
						if pcnt >=u EVAL_MAX_MACRO_ARGS then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.rc] = t0
							break
						end
						a0 = curp
						invoke _cur_scan_ident
						if r1 == 0 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.rc] = t0
							break
						elseif r1 >u 31 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.rc] = t0
							break
						end
						a2 := r1
						a1 = r0
						a0 = pcnt
						a0 <<= 2
						a0 += specp
						mem32[a0 + EvalMacro.param_lens] = a2:32
						a0 = pcnt
						a0 <<= 5
						a0 += specp
						a0 += EvalMacro.params
						invoke mem.copy
						pcnt += 1
					until curp == 0

					t0 = mem64[stack + frame.rc]
					if t0 == 0 then
						mem32[specp + EvalMacro.param_count] = pcnt:32
						// 3. Expect '='
						a0 = curp
						invoke _cur_skip_ws
						t0 = mem64[curp + EvalCur.pos]
						t1 = mem64[curp + EvalCur.len]
						a1 = 0
						if t0 <u t1 then
							a0 = mem64[curp + EvalCur.src]
							a1 = mem8[a0 + t0]
						end
						if a1 ~= '=' then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.rc] = t0
						else
							t0 += 1
							mem64[curp + EvalCur.pos] = t0
							// Skip leading spaces/tabs (not newline)
							a0 = mem64[curp + EvalCur.src]
							t1 = mem64[curp + EvalCur.len]
							while t0 <u t1 do
								a1 = mem8[a0 + t0]
								if a1 == ' ' then
									t0 += 1
								elseif a1 == 9 then
									t0 += 1
								else
									break
								end
							end
							mem64[stack + frame.bstart] = t0

							// Scan body until ';' or '\n' (outside quotes) or EOF
							a2 = 0                  // in_quote
							while t0 <u t1 do
								a1 = mem8[a0 + t0]
								if a1 == '"' then
									a2 ^= 1
								elseif a2 == 0 then
									if a1 == ';' then
										break
									elseif a1 == 10 then
										break
									elseif a1 == 13 then
										break
									end
								end
								t0 += 1
							end
							mem64[curp + EvalCur.pos] = t0
							// Trim trailing spaces/tabs
							a3 = mem64[stack + frame.bstart]
							while t0 >u a3 do
								a1 = t0
								a1 -= 1
								a1 = mem8[a0 + a1]
								if a1 == ' ' then
									t0 -= 1
								elseif a1 == 9 then
									t0 -= 1
								else
									break
								end
							end
							t0 -= a3
							if t0 == 0 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.rc] = t0
							else
								a2 = a0
								a2 += a3            // body_p
								a3 = t0             // body_l
								a0 = sess
								a1 = specp
								invoke _eval_macro_define
								mem64[stack + frame.rc] = r0
							end
						end
					end
				end
			end

			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ---- Track 9B Helpers: Lexer Primitives, Scene/Timeline/Rig Directives, Stroke/Fluid Sources & Domain Pipe Ops ----

// _cur_consume_char(arg0=*EvalCur, arg1=ch_u8) -> ret0=1|0
align 4
_cur_consume_char:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, align 16
			let curp @ abi.s0, chr @ abi.s1
			curp = a0
			chr = a1
			invoke _cur_skip_ws
			t0 = mem64[curp + EvalCur.pos]
			t1 = mem64[curp + EvalCur.len]
			if t0 <u t1 then
				t1 = mem64[curp + EvalCur.src]
				t1 = mem8[t1 + t0]
				if t1 == chr then
					t0 += 1
					mem64[curp + EvalCur.pos] = t0
					r0 = 1
				else
					r0 = 0
				end
			else
				r0 = 0
			end
		end
		ret
	end

// _cur_scan_str(arg0=*EvalCur) -> (ret0=str_ptr_or_0, ret1=str_len)
align 4
_cur_scan_str:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let curp @ abi.s0, start_p @ abi.s1, src @ abi.s2
			curp = a0
			invoke _cur_skip_ws
			src = mem64[curp + EvalCur.src]
			t0 = mem64[curp + EvalCur.pos]
			t1 = mem64[curp + EvalCur.len]
			if t0 <u t1 then
				a0 = mem8[src + t0]
				if a0 == '"' then
					t0 += 1
					start_p = t0
					while t0 <u t1 do
						a0 = mem8[src + t0]
						if a0 == '"' then
							break
						end
						t0 += 1
					end
					if t0 <u t1 then
						r0 = src
						r0 += start_p
						r1 = t0
						r1 -= start_p
						t0 += 1
						mem64[curp + EvalCur.pos] = t0
					else
						r0 = 0
						r1 = 0
					end
				else
					r0 = 0
					r1 = 0
				end
			else
				r0 = 0
				r1 = 0
			end
		end
		ret
	end

// _euler_xyz_to_quat(arg0=rx_rad, arg1=ry_rad, arg2=rz_rad, arg3=*rig.Quat out)
// Computes Rz(rz) * Ry(ry) * Rx(rx) matching constraints.asm XYZ Euler convention.
align 4
_euler_xyz_to_quat:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(ax: u8[24], qx: u8[32], qy: u8[32], qz: u8[32], qt: u8[32]), align 16
			let rx @ abi.s0, ry @ abi.s1, rz @ abi.s2, outq @ abi.s3
			rx = a0
			ry = a1
			rz = a2
			outq = a3

			// qx = axis_angle((1,0,0), rx)
			addr_stack @a0, frame.ax
			movi @t0, fm.F64_ONE
			mem64[a0 + 0] = t0
			t0 = 0
			mem64[a0 + 8] = t0
			mem64[a0 + 16] = t0
			a1 = rx
			addr_stack @a2, frame.qx
			invoke rig.quat_from_axis_angle

			// qy = axis_angle((0,1,0), ry)
			addr_stack @a0, frame.ax
			t0 = 0
			mem64[a0 + 0] = t0
			movi @t0, fm.F64_ONE
			mem64[a0 + 8] = t0
			t0 = 0
			mem64[a0 + 16] = t0
			a1 = ry
			addr_stack @a2, frame.qy
			invoke rig.quat_from_axis_angle

			// qz = axis_angle((0,0,1), rz)
			addr_stack @a0, frame.ax
			t0 = 0
			mem64[a0 + 0] = t0
			mem64[a0 + 8] = t0
			movi @t0, fm.F64_ONE
			mem64[a0 + 16] = t0
			a1 = rz
			addr_stack @a2, frame.qz
			invoke rig.quat_from_axis_angle

			// qt = qy * qx; outq = qz * qt
			addr_stack @a0, frame.qy
			addr_stack @a1, frame.qx
			addr_stack @a2, frame.qt
			invoke rig.quat_mul
			addr_stack @a0, frame.qz
			addr_stack @a1, frame.qt
			a2 = outq
			invoke rig.quat_mul
		end
		ret
	end

// _eval_try_scene_stmt(arg0=*EvalSession, arg1=*EvalCur, arg2=lhs_p, arg3=lhs_l) -> (ret0=matched_0_1, ret1=status)
// Handles top-level: camera(...), light(...), comp(...), seq.strip(...), rig.bone(...), rig.key(...), rig.constrain(...)
align 4
_eval_try_scene_stmt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vals: u64[8], hvec: u8[24], tvec: u8[24], xf_own: u8[80], xf_tgt: u8[80], cspec: u8[128], lhs_p: u64, lhs_l: u64, str_p: u64, str_l: u64, i0: i64, i1: i64, i2: i64, kind: u64, status: i64), align 16
			let sess @ abi.s0, curp @ abi.s1, meta @ abi.s2, bptr @ abi.s3, idx @ abi.s4
			sess = a0
			curp = a1
			mem64[stack + frame.lhs_p] = a2
			mem64[stack + frame.lhs_l] = a3
			t0 = 0
			mem64[stack + frame.kind] = t0
			mem64[stack + frame.status] = t0

			// Classify directive keyword (1=camera, 2=light, 3=comp, 4=seq.strip, 5=rig.bone, 6=rig.key, 7=rig.constrain)
			a0 = mem64[stack + frame.lhs_p]
			a1 = mem64[stack + frame.lhs_l]
			addr @a2, s_kw_camera
			a3 = 6
			invoke _span_eq_lit
			if r0 ~= 0 then
				t0 = 1
				mem64[stack + frame.kind] = t0
			else
				a0 = mem64[stack + frame.lhs_p]
				a1 = mem64[stack + frame.lhs_l]
				addr @a2, s_kw_light
				a3 = 5
				invoke _span_eq_lit
				if r0 ~= 0 then
					t0 = 2
					mem64[stack + frame.kind] = t0
				else
					a0 = mem64[stack + frame.lhs_p]
					a1 = mem64[stack + frame.lhs_l]
					addr @a2, s_kw_comp
					a3 = 4
					invoke _span_eq_lit
					if r0 ~= 0 then
						t0 = 3
						mem64[stack + frame.kind] = t0
					else
						a0 = mem64[stack + frame.lhs_p]
						a1 = mem64[stack + frame.lhs_l]
						addr @a2, s_kw_seq_strip
						a3 = 9
						invoke _span_eq_lit
						if r0 ~= 0 then
							t0 = 4
							mem64[stack + frame.kind] = t0
						else
							a0 = mem64[stack + frame.lhs_p]
							a1 = mem64[stack + frame.lhs_l]
							addr @a2, s_kw_rig_bone
							a3 = 8
							invoke _span_eq_lit
							if r0 ~= 0 then
								t0 = 5
								mem64[stack + frame.kind] = t0
							else
								a0 = mem64[stack + frame.lhs_p]
								a1 = mem64[stack + frame.lhs_l]
								addr @a2, s_kw_rig_key
								a3 = 7
								invoke _span_eq_lit
								if r0 ~= 0 then
									t0 = 6
									mem64[stack + frame.kind] = t0
								else
									a0 = mem64[stack + frame.lhs_p]
									a1 = mem64[stack + frame.lhs_l]
									addr @a2, s_kw_rig_constrain
									a3 = 13
									invoke _span_eq_lit
									if r0 ~= 0 then
										t0 = 7
										mem64[stack + frame.kind] = t0
									else
										a0 = mem64[stack + frame.lhs_p]
										a1 = mem64[stack + frame.lhs_l]
										addr @a2, s_kw_world
										a3 = 5
										invoke _span_eq_lit
										if r0 ~= 0 then
											t0 = 8
											mem64[stack + frame.kind] = t0
										end
									end
								end
							end
						end
					end
				end
			end

			t0 = mem64[stack + frame.kind]
			if t0 == 0 then
				r0 = 0
				r1 = 0
			else
				// Expect '('
				a0 = curp
				a1 = '('
				invoke _cur_consume_char
				if r0 == 0 then
					t0 = abi0.REGI_ERR_PARSE
					mem64[stack + frame.status] = t0
				else
					a0 = sess
					invoke _eval_ensure_scene_meta
					meta = r0
					if meta == 0 then
						t0 = abi0.REGI_ERR_OOM
						mem64[stack + frame.status] = t0
					end
				end

				t0 = mem64[stack + frame.status]
				if t0 == 0 then
					t0 = mem64[stack + frame.kind]
					match t0
						when 1 then
							// ---- camera(x, y, z, tx, ty, tz [, fov_deg]) ----
							idx = 0
							while idx <u 6 do
								if idx >u 0 then
									a0 = curp
									a1 = ','
									invoke _cur_consume_char
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
										break
									end
								end
								a0 = sess
								a1 = curp
								invoke _eval_expr_len
								if r1 ~= 0 then
									mem64[stack + frame.status] = r1
									break
								end
								addr_stack @t0, frame.vals
								t1 = idx
								t1 <<= 3
								mem64[t0 + t1] = r0
								idx += 1
							end
							t0 = mem64[stack + frame.status]
							if t0 == 0 then
								movi @t0, F64_45
								mem64[stack + frame.vals + 48] = t0
								a0 = curp
								a1 = ','
								invoke _cur_consume_char
								if r0 ~= 0 then
									a0 = sess
									a1 = curp
									invoke _eval_expr_deg
									if r1 ~= 0 then
										mem64[stack + frame.status] = r1
									else
										mem64[stack + frame.vals + 48] = r0
									end
								end
							end
							t0 = mem64[stack + frame.status]
							if t0 == 0 then
								a0 = curp
								a1 = ')'
								invoke _cur_consume_char
								if r0 == 0 then
									t0 = abi0.REGI_ERR_PARSE
									mem64[stack + frame.status] = t0
								else
									// Validate 0 < fov < 180
									a0 = mem64[stack + frame.vals + 48]
									a1 = 0
									invoke fm.cmp_gt
									if r0 == 0 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									else
										a0 = mem64[stack + frame.vals + 48]
										movi @a1, F64_180
										invoke fm.cmp_lt
										if r0 == 0 then
											t0 = abi0.REGI_ERR_INVAL
											mem64[stack + frame.status] = t0
										else
											// Validate ||cam_target - cam_pos||^2 > 1e-12 (rejects degenerate/NaN camera)
											a0 = mem64[stack + frame.vals + 24]
											a1 = mem64[stack + frame.vals + 0]
											invoke fm.sub
											a1 = r0
											a0 := r0
											invoke fm.mul
											mem64[stack + frame.i0] = r0
											a0 = mem64[stack + frame.vals + 32]
											a1 = mem64[stack + frame.vals + 8]
											invoke fm.sub
											a1 = r0
											a0 := r0
											invoke fm.mul
											a1 = r0
											a0 = mem64[stack + frame.i0]
											invoke fm.add
											mem64[stack + frame.i0] = r0
											a0 = mem64[stack + frame.vals + 40]
											a1 = mem64[stack + frame.vals + 16]
											invoke fm.sub
											a1 = r0
											a0 := r0
											invoke fm.mul
											a1 = r0
											a0 = mem64[stack + frame.i0]
											invoke fm.add
											a0 := r0
											movi @a1, 0x3D719799812DEA11        // 1e-12
											invoke fm.cmp_gt
											if r0 == 0 then
												t0 = abi0.REGI_ERR_INVAL
												mem64[stack + frame.status] = t0
											else
												t0 = 1
												mem32[meta + EvalSceneMeta.has_cam] = t0:32
												t0 = mem64[stack + frame.vals + 0]
												mem64[meta + EvalSceneMeta.cam_pos + 0] = t0
												t0 = mem64[stack + frame.vals + 8]
												mem64[meta + EvalSceneMeta.cam_pos + 8] = t0
												t0 = mem64[stack + frame.vals + 16]
												mem64[meta + EvalSceneMeta.cam_pos + 16] = t0
												t0 = mem64[stack + frame.vals + 24]
												mem64[meta + EvalSceneMeta.cam_target + 0] = t0
												t0 = mem64[stack + frame.vals + 32]
												mem64[meta + EvalSceneMeta.cam_target + 8] = t0
												t0 = mem64[stack + frame.vals + 40]
												mem64[meta + EvalSceneMeta.cam_target + 16] = t0
												t0 = mem64[stack + frame.vals + 48]
												mem64[meta + EvalSceneMeta.cam_fov_deg] = t0
											end
										end
									end
								end
							end

						when 2 then
							// ---- light(x, y, z, r, g, b [, radius]) ----
							idx = 0
							while idx <u 6 do
								if idx >u 0 then
									a0 = curp
									a1 = ','
									invoke _cur_consume_char
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
										break
									end
								end
								a0 = sess
								a1 = curp
								if idx <u 3 then
									invoke _eval_expr_len
								else
									invoke _eval_expr_dimless
								end
								if r1 ~= 0 then
									mem64[stack + frame.status] = r1
									break
								end
								addr_stack @t0, frame.vals
								t1 = idx
								t1 <<= 3
								mem64[t0 + t1] = r0
								idx += 1
							end
							t0 = mem64[stack + frame.status]
							if t0 == 0 then
								movi @t0, F64_035
								mem64[stack + frame.vals + 48] = t0
								a0 = curp
								a1 = ','
								invoke _cur_consume_char
								if r0 ~= 0 then
									a0 = sess
									a1 = curp
									invoke _eval_expr_len
									if r1 ~= 0 then
										mem64[stack + frame.status] = r1
									else
										mem64[stack + frame.vals + 48] = r0
									end
								end
							end
							t0 = mem64[stack + frame.status]
							if t0 == 0 then
								a0 = curp
								a1 = ')'
								invoke _cur_consume_char
								if r0 == 0 then
									t0 = abi0.REGI_ERR_PARSE
									mem64[stack + frame.status] = t0
								else
									t0 = 1
									mem32[meta + EvalSceneMeta.has_light] = t0:32
									t0 = mem64[stack + frame.vals + 0]
									mem64[meta + EvalSceneMeta.light_pos + 0] = t0
									t0 = mem64[stack + frame.vals + 8]
									mem64[meta + EvalSceneMeta.light_pos + 8] = t0
									t0 = mem64[stack + frame.vals + 16]
									mem64[meta + EvalSceneMeta.light_pos + 16] = t0
									t0 = mem64[stack + frame.vals + 24]
									mem64[meta + EvalSceneMeta.light_rgb + 0] = t0
									t0 = mem64[stack + frame.vals + 32]
									mem64[meta + EvalSceneMeta.light_rgb + 8] = t0
									t0 = mem64[stack + frame.vals + 40]
									mem64[meta + EvalSceneMeta.light_rgb + 16] = t0
									t0 = mem64[stack + frame.vals + 48]
									mem64[meta + EvalSceneMeta.light_radius] = t0
								end
							end

						when 3 then
							// ---- comp("op" [, p0 [, p1]]) ----
							a0 = curp
							invoke _cur_scan_str
							if r0 == 0 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
							else
								mem64[stack + frame.str_p] = r0
								mem64[stack + frame.str_l] = r1
								// bptr = op_kind: 0=unknown, 1..7=CompOp, 10=agx, 11=neutral, 12=aces2, 13=filmic, 14=srgb, 15=tone
								bptr = 0
								a0 = mem64[stack + frame.str_p]
								a1 = mem64[stack + frame.str_l]
								addr @a2, s_kw_exposure
								a3 = 8
								invoke _span_eq_lit
								if r0 ~= 0 then
									bptr = 1
								else
									a0 = mem64[stack + frame.str_p]
									a1 = mem64[stack + frame.str_l]
									addr @a2, s_kw_gamma
									a3 = 5
									invoke _span_eq_lit
									if r0 ~= 0 then
										bptr = 2
									else
										a0 = mem64[stack + frame.str_p]
										a1 = mem64[stack + frame.str_l]
										addr @a2, s_kw_saturation
										a3 = 10
										invoke _span_eq_lit
										if r0 ~= 0 then
											bptr = 3
										else
											a0 = mem64[stack + frame.str_p]
											a1 = mem64[stack + frame.str_l]
											addr @a2, s_kw_sharpen
											a3 = 7
											invoke _span_eq_lit
											if r0 ~= 0 then
												bptr = 4
											else
												a0 = mem64[stack + frame.str_p]
												a1 = mem64[stack + frame.str_l]
												addr @a2, s_kw_blur
												a3 = 4
												invoke _span_eq_lit
												if r0 ~= 0 then
													bptr = 5
												else
													a0 = mem64[stack + frame.str_p]
													a1 = mem64[stack + frame.str_l]
													addr @a2, s_kw_bright_contrast
													a3 = 15
													invoke _span_eq_lit
													if r0 ~= 0 then
														bptr = 6
													else
														a0 = mem64[stack + frame.str_p]
														a1 = mem64[stack + frame.str_l]
														addr @a2, s_kw_vignette
														a3 = 8
														invoke _span_eq_lit
														if r0 ~= 0 then
															bptr = 7
														else
															a0 = mem64[stack + frame.str_p]
															a1 = mem64[stack + frame.str_l]
															addr @a2, s_kw_agx
															a3 = 3
															invoke _span_eq_lit
															if r0 ~= 0 then
																bptr = 10
															else
																a0 = mem64[stack + frame.str_p]
																a1 = mem64[stack + frame.str_l]
																addr @a2, s_kw_neutral
																a3 = 7
																invoke _span_eq_lit
																if r0 ~= 0 then
																	bptr = 11
																else
																	a0 = mem64[stack + frame.str_p]
																	a1 = mem64[stack + frame.str_l]
																	addr @a2, s_kw_aces2
																	a3 = 5
																	invoke _span_eq_lit
																	if r0 ~= 0 then
																		bptr = 12
																	else
																		a0 = mem64[stack + frame.str_p]
																		a1 = mem64[stack + frame.str_l]
																		addr @a2, s_kw_filmic
																		a3 = 6
																		invoke _span_eq_lit
																		if r0 ~= 0 then
																			bptr = 13
																		else
																			a0 = mem64[stack + frame.str_p]
																			a1 = mem64[stack + frame.str_l]
																			addr @a2, s_kw_srgb
																			a3 = 4
																			invoke _span_eq_lit
																			if r0 ~= 0 then
																				bptr = 14
																			else
																				a0 = mem64[stack + frame.str_p]
																				a1 = mem64[stack + frame.str_l]
																				addr @a2, s_kw_tone
																				a3 = 4
																				invoke _span_eq_lit
																				if r0 ~= 0 then
																					bptr = 15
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

								if bptr == 0 then
									t0 = abi0.REGI_ERR_UNSUP
									mem64[stack + frame.status] = t0
								elseif bptr >=u 10 then
									if bptr <=u 14 then
										// Direct tone mode: comp("agx"|"neutral"|"aces2"|"filmic"|"srgb")
										a0 = curp
										a1 = ')'
										invoke _cur_consume_char
										if r0 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										else
											match bptr
												when 10 then
													t0 = rc.ToneMode.AGX
												when 11 then
													t0 = rc.ToneMode.KHRONOS_PBR_NEUTRAL
												when 12 then
													t0 = rc.ToneMode.ACES_2_0
												when 13 then
													t0 = rc.ToneMode.FILMIC
												else
													t0 = rc.ToneMode.SRGB
											end
											mem32[meta + EvalSceneMeta.tone_mode] = t0:32
										end
									else
										// comp("tone", "agx"|"neutral"|"aces2"|1|2|3)
										a0 = curp
										a1 = ','
										invoke _cur_consume_char
										if r0 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										else
											a0 = curp
											invoke _cur_scan_str
											if r0 ~= 0 then
												mem64[stack + frame.str_p] = r0
												mem64[stack + frame.str_l] = r1
												a0 = mem64[stack + frame.str_p]
												a1 = mem64[stack + frame.str_l]
												addr @a2, s_kw_agx
												a3 = 3
												invoke _span_eq_lit
												if r0 ~= 0 then
													t1 = rc.ToneMode.AGX
												else
													a0 = mem64[stack + frame.str_p]
													a1 = mem64[stack + frame.str_l]
													addr @a2, s_kw_neutral
													a3 = 7
													invoke _span_eq_lit
													if r0 ~= 0 then
														t1 = rc.ToneMode.KHRONOS_PBR_NEUTRAL
													else
														a0 = mem64[stack + frame.str_p]
														a1 = mem64[stack + frame.str_l]
														addr @a2, s_kw_aces2
														a3 = 5
														invoke _span_eq_lit
														if r0 ~= 0 then
															t1 = rc.ToneMode.ACES_2_0
														else
															a0 = mem64[stack + frame.str_p]
															a1 = mem64[stack + frame.str_l]
															addr @a2, s_kw_filmic
															a3 = 6
															invoke _span_eq_lit
															if r0 ~= 0 then
																t1 = rc.ToneMode.FILMIC
															else
																a0 = mem64[stack + frame.str_p]
																a1 = mem64[stack + frame.str_l]
																addr @a2, s_kw_srgb
																a3 = 4
																invoke _span_eq_lit
																if r0 ~= 0 then
																	t1 = rc.ToneMode.SRGB
																else
																	t1 = 99
																end
															end
														end
													end
												end
												if t1 == 99 then
													t0 = abi0.REGI_ERR_UNSUP
													mem64[stack + frame.status] = t0
												else
													mem64[stack + frame.i0] = t1
													a0 = curp
													a1 = ')'
													invoke _cur_consume_char
													if r0 == 0 then
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.status] = t0
													else
														t0 = mem64[stack + frame.i0]
														mem32[meta + EvalSceneMeta.tone_mode] = t0:32
													end
												end
											else
												a0 = sess
												a1 = curp
												invoke _eval_expr_dimless
												if r1 ~= 0 then
													mem64[stack + frame.status] = r1
												else
													a0 := r0
													invoke fm.to_i64_trunc
													mem64[stack + frame.i0] = r0
													a0 = curp
													a1 = ')'
													invoke _cur_consume_char
													if r0 == 0 then
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.status] = t0
													else
														t0 = mem64[stack + frame.i0]
														if t0 == 0 then
															t1 = 0
														elseif t0 == 1 then
															t1 = rc.ToneMode.AGX
														elseif t0 == 2 then
															t1 = rc.ToneMode.KHRONOS_PBR_NEUTRAL
														elseif t0 == 3 then
															t1 = rc.ToneMode.ACES_2_0
														else
															t1 = 99
														end
														if t1 == 99 then
															t0 = abi0.REGI_ERR_INVAL
															mem64[stack + frame.status] = t0
														else
															mem32[meta + EvalSceneMeta.tone_mode] = t1:32
														end
													end
												end
											end
										end
									end
								else
									// Compositor operator bptr in 1..7: requires ',' p0 [, p1] ')'
									a0 = curp
									a1 = ','
									invoke _cur_consume_char
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
									else
										a0 = sess
										a1 = curp
										invoke _eval_expr_dimless
										if r1 ~= 0 then
											mem64[stack + frame.status] = r1
										else
											mem64[stack + frame.vals + 0] = r0
											t0 = 0
											mem64[stack + frame.vals + 8] = t0
											a0 = curp
											a1 = ','
											invoke _cur_consume_char
											if r0 ~= 0 then
												a0 = sess
												a1 = curp
												invoke _eval_expr_dimless
												if r1 ~= 0 then
													mem64[stack + frame.status] = r1
												else
													mem64[stack + frame.vals + 8] = r0
												end
											end
										end
									end
									t0 = mem64[stack + frame.status]
									if t0 == 0 then
										a0 = curp
										a1 = ')'
										invoke _cur_consume_char
										if r0 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										else
											// Scale by 100 for exposure(1), gamma(2), saturation(3), sharpen(4), vignette(7); raw for blur(5), bright_contrast(6)
											a0 = mem64[stack + frame.vals + 0]
											if bptr ~= 5 then
												if bptr ~= 6 then
													movi @a1, F64_100
													invoke fm.mul
													a0 := r0
												end
											end
											invoke fb.round
											a0 := r0
											invoke fm.to_i64_trunc
											mem64[stack + frame.i0] = r0

											a0 = mem64[stack + frame.vals + 8]
											invoke fb.round
											a0 := r0
											invoke fm.to_i64_trunc
											mem64[stack + frame.i1] = r0

											match bptr
												when 1 then
													t0 = comp.CompOp.EXPOSURE
												when 2 then
													t0 = comp.CompOp.GAMMA
												when 3 then
													t0 = comp.CompOp.SATURATION
												when 4 then
													t0 = comp.CompOp.SHARPEN
												when 5 then
													t0 = comp.CompOp.BLUR
												when 6 then
													t0 = comp.CompOp.BRIGHT_CONTRAST
												else
													t0 = comp.CompOp.VIGNETTE
											end
											mem32[meta + EvalSceneMeta.comp_op] = t0:32
											t0 = mem64[stack + frame.i0]
											mem32[meta + EvalSceneMeta.comp_p0] = t0:32
											t0 = mem64[stack + frame.i1]
											mem32[meta + EvalSceneMeta.comp_p1] = t0:32
										end
									end
								end
							end

						when 4 then
							// ---- seq.strip(start, dur, ch [, "name"]) ----
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
							else
								a0 := r0
								invoke fm.to_i64_trunc
								mem64[stack + frame.i0] = r0
								a0 = curp
								a1 = ','
								invoke _cur_consume_char
								if r0 == 0 then
									t0 = abi0.REGI_ERR_PARSE
									mem64[stack + frame.status] = t0
								else
									a0 = sess
									a1 = curp
									invoke _eval_expr_dimless
									if r1 ~= 0 then
										mem64[stack + frame.status] = r1
									else
										a0 := r0
										invoke fm.to_i64_trunc
										mem64[stack + frame.i1] = r0
										a0 = curp
										a1 = ','
										invoke _cur_consume_char
										if r0 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										else
											a0 = sess
											a1 = curp
											invoke _eval_expr_dimless
											if r1 ~= 0 then
												mem64[stack + frame.status] = r1
											else
												a0 := r0
												invoke fm.to_i64_trunc
												mem64[stack + frame.i2] = r0
												addr @t0, s_kw_strip_def
												mem64[stack + frame.str_p] = t0
												t0 = 5
												mem64[stack + frame.str_l] = t0
												a0 = curp
												a1 = ','
												invoke _cur_consume_char
												if r0 ~= 0 then
													a0 = curp
													invoke _cur_scan_str
													if r0 == 0 then
														t0 = abi0.REGI_ERR_PARSE
														mem64[stack + frame.status] = t0
													else
														mem64[stack + frame.str_p] = r0
														mem64[stack + frame.str_l] = r1
													end
												end
											end
										end
									end
								end
							end
							t0 = mem64[stack + frame.status]
							if t0 == 0 then
								a0 = curp
								a1 = ')'
								invoke _cur_consume_char
								if r0 == 0 then
									t0 = abi0.REGI_ERR_PARSE
									mem64[stack + frame.status] = t0
								else
									a0 = mem64[stack + frame.i0]    // start
									t0 = mem64[stack + frame.i1]    // dur
									t1 = mem64[stack + frame.i2]    // ch
									bptr = mem32[meta + EvalSceneMeta.strip_count]
									movi @a1, 0x7FFFFFFF
									if a0 <s 0 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif t0 <=s 0 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif a0 >s a1 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif t0 >s a1 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif t1 <s 1 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif t1 >s seq.MAX_CHANNELS then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif bptr >=u EVAL_MAX_SEQ_STRIPS then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									else
										a2 = a0
										a2 += t0
										if a2 >s a1 then
											t0 = abi0.REGI_ERR_INVAL
											mem64[stack + frame.status] = t0
										else
											// dst = &meta.strips[bptr * 96]
											a0 = bptr
											a1 = seq.SeqStrip.SIZE
											a0 *= a1
											a0 += meta
											movi @t0, EvalSceneMeta.strips
											a0 += t0
											bptr = a0
											a1 = seq.SeqStrip.SIZE
											invoke mem.zero
											t0 = mem64[stack + frame.i2]
											mem32[bptr + seq.SeqStrip.channel] = t0:32
											t0 = seq.StripKind.COMPOSITOR
											mem32[bptr + seq.SeqStrip.kind] = t0:32
											t0 = mem64[stack + frame.i0]
											mem32[bptr + seq.SeqStrip.start_frame] = t0:32
											t1 = mem64[stack + frame.i1]
											t0 += t1
											mem32[bptr + seq.SeqStrip.end_frame] = t0:32
											movi @t0, fm.F64_ONE
											mem64[bptr + seq.SeqStrip.opacity] = t0
											a2 = mem64[stack + frame.str_l]
											if a2 >u 31 then
												a2 = 31
											end
											if a2 >u 0 then
												a0 = bptr
												a0 += seq.SeqStrip.name
												a1 = mem64[stack + frame.str_p]
												invoke mem.copy
											end
											t0 = mem32[meta + EvalSceneMeta.strip_count]
											t0 += 1
											mem32[meta + EvalSceneMeta.strip_count] = t0:32
										end
									end
								end
							end

						when 5 then
							// ---- rig.bone(parent, hx, hy, hz, tx, ty, tz) ----
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
							else
								a0 := r0
								invoke fm.to_i64_trunc
								mem64[stack + frame.i0] = r0
								idx = 0
								while idx <u 6 do
									a0 = curp
									a1 = ','
									invoke _cur_consume_char
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
										break
									end
									a0 = sess
									a1 = curp
									invoke _eval_expr_len
									if r1 ~= 0 then
										mem64[stack + frame.status] = r1
										break
									end
									addr_stack @t0, frame.vals
									t1 = idx
									t1 <<= 3
									mem64[t0 + t1] = r0
									idx += 1
								end
							end
							t0 = mem64[stack + frame.status]
							if t0 == 0 then
								a0 = curp
								a1 = ')'
								invoke _cur_consume_char
								if r0 == 0 then
									t0 = abi0.REGI_ERR_PARSE
									mem64[stack + frame.status] = t0
								else
									bptr = mem32[meta + EvalSceneMeta.bone_count]
									t0 = mem64[stack + frame.i0]    // parent_idx
									t1 = -1
									if bptr >=u EVAL_MAX_RIG_BONES then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif t0 <s t1 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif t0 >=s bptr then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									else
										addr_stack @a2, frame.hvec
										t0 = mem64[stack + frame.vals + 0]
										mem64[a2 + 0] = t0
										t0 = mem64[stack + frame.vals + 8]
										mem64[a2 + 8] = t0
										t0 = mem64[stack + frame.vals + 16]
										mem64[a2 + 16] = t0
										addr_stack @a3, frame.tvec
										t0 = mem64[stack + frame.vals + 24]
										mem64[a3 + 0] = t0
										t0 = mem64[stack + frame.vals + 32]
										mem64[a3 + 8] = t0
										t0 = mem64[stack + frame.vals + 40]
										mem64[a3 + 16] = t0

										a0 = bptr
										a1 = rig.Bone.SIZE
										a0 *= a1
										a0 += meta
										a0 += EvalSceneMeta.bones
										a1 = mem64[stack + frame.i0]
										invoke rig.bone_init

										bptr += 1
										mem32[meta + EvalSceneMeta.bone_count] = bptr:32
										a0 = meta
										a0 += EvalSceneMeta.bones
										a1 = bptr
										invoke rig.armature_eval_fk
									end
								end
							end

						when 6 then
							// ---- rig.key(bone_idx, frame, rx_deg, ry_deg, rz_deg) ----
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
							else
								a0 := r0
								invoke fm.to_i64_trunc
								mem64[stack + frame.i0] = r0
								a0 = curp
								a1 = ','
								invoke _cur_consume_char
								if r0 == 0 then
									t0 = abi0.REGI_ERR_PARSE
									mem64[stack + frame.status] = t0
								else
									a0 = sess
									a1 = curp
									invoke _eval_expr_dimless
									if r1 ~= 0 then
										mem64[stack + frame.status] = r1
									else
										a0 := r0
										invoke fm.to_i64_trunc
										mem64[stack + frame.i1] = r0
										idx = 0
										while idx <u 3 do
											a0 = curp
											a1 = ','
											invoke _cur_consume_char
											if r0 == 0 then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.status] = t0
												break
											end
											a0 = sess
											a1 = curp
											invoke _eval_expr_deg
											if r1 ~= 0 then
												mem64[stack + frame.status] = r1
												break
											end
											a0 := r0
											movi @a1, fm.F64_DEG_TO_RAD
											invoke fm.mul
											addr_stack @t0, frame.vals
											t1 = idx
											t1 <<= 3
											mem64[t0 + t1] = r0
											idx += 1
										end
									end
								end
							end
							t0 = mem64[stack + frame.status]
							if t0 == 0 then
								a0 = curp
								a1 = ')'
								invoke _cur_consume_char
								if r0 == 0 then
									t0 = abi0.REGI_ERR_PARSE
									mem64[stack + frame.status] = t0
								else
									t0 = mem64[stack + frame.i0]    // bone_idx
									t1 = mem32[meta + EvalSceneMeta.bone_count]
									bptr = mem32[meta + EvalSceneMeta.key_count]
									a0 = mem64[stack + frame.i1]    // frame
									movi @a1, 1000000
									if t0 <s 0 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif t0 >=u t1 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif a0 <s 0 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif a0 >s a1 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									elseif bptr >=u EVAL_MAX_RIG_KEYS then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									else
										// Append EvalRigKey at meta.keys[bptr]
										a0 = bptr
										a0 <<= 5                    // * 32
										a0 += meta
										movi @t0, EvalSceneMeta.keys
										a0 += t0
										t0 = mem64[stack + frame.i0]
										mem32[a0 + EvalRigKey.bone_idx] = t0:32
										t1 = mem64[stack + frame.i1]
										mem32[a0 + EvalRigKey.frame] = t1:32
										t1 = mem64[stack + frame.vals + 0]
										mem64[a0 + EvalRigKey.rx_rad] = t1
										t1 = mem64[stack + frame.vals + 8]
										mem64[a0 + EvalRigKey.ry_rad] = t1
										t1 = mem64[stack + frame.vals + 16]
										mem64[a0 + EvalRigKey.rz_rad] = t1
										bptr += 1
										mem32[meta + EvalSceneMeta.key_count] = bptr:32

										// Also update bone.pose_rot to XYZ Euler quat & refresh FK!
										a3 = mem64[stack + frame.i0]
										t1 = rig.Bone.SIZE
										a3 *= t1
										a3 += meta
										a3 += EvalSceneMeta.bones
										a3 += rig.Bone.pose_rot
										a0 = mem64[stack + frame.vals + 0]
										a1 = mem64[stack + frame.vals + 8]
										a2 = mem64[stack + frame.vals + 16]
										invoke _euler_xyz_to_quat

										a0 = meta
										a0 += EvalSceneMeta.bones
										a1 = mem32[meta + EvalSceneMeta.bone_count]
										invoke rig.armature_eval_fk
									end
								end
							end

						when 7 then
							// ---- rig.constrain(bone_idx, "limit_rot"|"copy_loc"|"track_to", ...) ----
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
							else
								a0 := r0
								invoke fm.to_i64_trunc
								mem64[stack + frame.i0] = r0
								a0 = curp
								a1 = ','
								invoke _cur_consume_char
								if r0 == 0 then
									t0 = abi0.REGI_ERR_PARSE
									mem64[stack + frame.status] = t0
								else
									a0 = curp
									invoke _cur_scan_str
									if r0 == 0 then
										t0 = abi0.REGI_ERR_PARSE
										mem64[stack + frame.status] = t0
									else
										mem64[stack + frame.str_p] = r0
										mem64[stack + frame.str_l] = r1
										t0 = mem64[stack + frame.i0]
										t1 = mem32[meta + EvalSceneMeta.bone_count]
										if t0 <s 0 then
											t0 = abi0.REGI_ERR_INVAL
											mem64[stack + frame.status] = t0
										elseif t0 >=u t1 then
											t0 = abi0.REGI_ERR_INVAL
											mem64[stack + frame.status] = t0
										end
									end
								end
							end

							t0 = mem64[stack + frame.status]
							if t0 == 0 then
								// Compute bone ptr bptr = &meta.bones[i0]
								bptr = mem64[stack + frame.i0]
								t1 = rig.Bone.SIZE
								bptr *= t1
								bptr += meta
								bptr += EvalSceneMeta.bones

								// Initialize owner Xform & ConstraintSpec
								addr_stack @a0, frame.xf_own
								invoke con.xform_identity
								addr_stack @a0, frame.xf_tgt
								invoke con.xform_identity
								addr_stack @a0, frame.cspec
								a1 = con.ConstraintSpec.SIZE
								invoke mem.zero
								addr_stack @a0, frame.cspec
								movi @t0, fm.F64_ONE
								mem64[a0 + con.ConstraintSpec.influence] = t0

								// Copy bone world_head / pose_rot into owner Xform
								addr_stack @a0, frame.xf_own
								t0 = mem64[bptr + rig.Bone.world_head + 0]
								mem64[a0 + con.Xform.px] = t0
								t0 = mem64[bptr + rig.Bone.world_head + 8]
								mem64[a0 + con.Xform.py] = t0
								t0 = mem64[bptr + rig.Bone.world_head + 16]
								mem64[a0 + con.Xform.pz] = t0
								t0 = mem64[bptr + rig.Bone.pose_rot + 0]
								mem64[a0 + con.Xform.qx] = t0
								t0 = mem64[bptr + rig.Bone.pose_rot + 8]
								mem64[a0 + con.Xform.qy] = t0
								t0 = mem64[bptr + rig.Bone.pose_rot + 16]
								mem64[a0 + con.Xform.qz] = t0
								t0 = mem64[bptr + rig.Bone.pose_rot + 24]
								mem64[a0 + con.Xform.qw] = t0

								// Match constraint kind
								a0 = mem64[stack + frame.str_p]
								a1 = mem64[stack + frame.str_l]
								addr @a2, s_kw_limit_rot
								a3 = 9
								invoke _span_eq_lit
								if r0 ~= 0 then
									// Parse 2 (min_z, max_z) or 6 (min_x, max_x, min_y, max_y, min_z, max_z) degree args
									idx = 0
									while idx <u 6 do
										a0 = curp
										a1 = ','
										invoke _cur_consume_char
										if r0 == 0 then
											break
										end
										a0 = sess
										a1 = curp
										invoke _eval_expr_deg
										if r1 ~= 0 then
											mem64[stack + frame.status] = r1
											break
										end
										a0 := r0
										movi @a1, fm.F64_DEG_TO_RAD
										invoke fm.mul
										addr_stack @t0, frame.vals
										t1 = idx
										t1 <<= 3
										mem64[t0 + t1] = r0
										idx += 1
									end
									t0 = mem64[stack + frame.status]
									if t0 == 0 then
										a0 = curp
										a1 = ')'
										invoke _cur_consume_char
										if r0 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										elseif idx == 2 then
											a0 = mem64[stack + frame.vals + 0]
											a1 = mem64[stack + frame.vals + 8]
											invoke fm.cmp_le
											if r0 == 0 then
												t0 = abi0.REGI_ERR_INVAL
												mem64[stack + frame.status] = t0
											else
												addr_stack @a1, frame.cspec
												t0 = con.ConstraintKind.LIMIT_ROTATION
												mem32[a1 + con.ConstraintSpec.kind] = t0:32
												t0 = con.FLAG_MIN_Z | con.FLAG_MAX_Z
												mem32[a1 + con.ConstraintSpec.flags] = t0:32
												t0 = mem64[stack + frame.vals + 0]
												mem64[a1 + con.ConstraintSpec.min_z] = t0
												t0 = mem64[stack + frame.vals + 8]
												mem64[a1 + con.ConstraintSpec.max_z] = t0
												addr_stack @a0, frame.xf_own
												invoke con.eval
												if r0 ~= abi0.REGI_OK then
													mem64[stack + frame.status] = r0
												else
													addr_stack @a0, frame.xf_own
													t0 = mem64[a0 + con.Xform.qx]
													mem64[bptr + rig.Bone.pose_rot + 0] = t0
													t0 = mem64[a0 + con.Xform.qy]
													mem64[bptr + rig.Bone.pose_rot + 8] = t0
													t0 = mem64[a0 + con.Xform.qz]
													mem64[bptr + rig.Bone.pose_rot + 16] = t0
													t0 = mem64[a0 + con.Xform.qw]
													mem64[bptr + rig.Bone.pose_rot + 24] = t0
												end
											end
										elseif idx == 6 then
											a0 = mem64[stack + frame.vals + 0]
											a1 = mem64[stack + frame.vals + 8]
											invoke fm.cmp_le
											if r0 == 0 then
												t0 = abi0.REGI_ERR_INVAL
												mem64[stack + frame.status] = t0
											else
												a0 = mem64[stack + frame.vals + 16]
												a1 = mem64[stack + frame.vals + 24]
												invoke fm.cmp_le
												if r0 == 0 then
													t0 = abi0.REGI_ERR_INVAL
													mem64[stack + frame.status] = t0
												else
													a0 = mem64[stack + frame.vals + 32]
													a1 = mem64[stack + frame.vals + 40]
													invoke fm.cmp_le
													if r0 == 0 then
														t0 = abi0.REGI_ERR_INVAL
														mem64[stack + frame.status] = t0
													else
														addr_stack @a1, frame.cspec
														t0 = con.ConstraintKind.LIMIT_ROTATION
														mem32[a1 + con.ConstraintSpec.kind] = t0:32
														t0 = con.FLAG_LIMIT_ALL
														mem32[a1 + con.ConstraintSpec.flags] = t0:32
														t0 = mem64[stack + frame.vals + 0]
														mem64[a1 + con.ConstraintSpec.min_x] = t0
														t0 = mem64[stack + frame.vals + 8]
														mem64[a1 + con.ConstraintSpec.max_x] = t0
														t0 = mem64[stack + frame.vals + 16]
														mem64[a1 + con.ConstraintSpec.min_y] = t0
														t0 = mem64[stack + frame.vals + 24]
														mem64[a1 + con.ConstraintSpec.max_y] = t0
														t0 = mem64[stack + frame.vals + 32]
														mem64[a1 + con.ConstraintSpec.min_z] = t0
														t0 = mem64[stack + frame.vals + 40]
														mem64[a1 + con.ConstraintSpec.max_z] = t0
														addr_stack @a0, frame.xf_own
														invoke con.eval
														if r0 ~= abi0.REGI_OK then
															mem64[stack + frame.status] = r0
														else
															addr_stack @a0, frame.xf_own
															t0 = mem64[a0 + con.Xform.qx]
															mem64[bptr + rig.Bone.pose_rot + 0] = t0
															t0 = mem64[a0 + con.Xform.qy]
															mem64[bptr + rig.Bone.pose_rot + 8] = t0
															t0 = mem64[a0 + con.Xform.qz]
															mem64[bptr + rig.Bone.pose_rot + 16] = t0
															t0 = mem64[a0 + con.Xform.qw]
															mem64[bptr + rig.Bone.pose_rot + 24] = t0
														end
													end
												end
											end
										else
											t0 = abi0.REGI_ERR_INVAL
											mem64[stack + frame.status] = t0
										end
									end
								else
									a0 = mem64[stack + frame.str_p]
									a1 = mem64[stack + frame.str_l]
									addr @a2, s_kw_copy_loc
									a3 = 8
									invoke _span_eq_lit
									if r0 ~= 0 then
										// copy_loc(tx, ty, tz)
										idx = 0
										while idx <u 3 do
											a0 = curp
											a1 = ','
											invoke _cur_consume_char
											if r0 == 0 then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.status] = t0
												break
											end
											a0 = sess
											a1 = curp
											invoke _eval_expr_len
											if r1 ~= 0 then
												mem64[stack + frame.status] = r1
												break
											end
											addr_stack @t0, frame.vals
											t1 = idx
											t1 <<= 3
											mem64[t0 + t1] = r0
											idx += 1
										end
										t0 = mem64[stack + frame.status]
										if t0 == 0 then
											a0 = curp
											a1 = ')'
											invoke _cur_consume_char
											if r0 == 0 then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.status] = t0
											else
												addr_stack @a2, frame.xf_tgt
												t0 = mem64[stack + frame.vals + 0]
												mem64[a2 + con.Xform.px] = t0
												t0 = mem64[stack + frame.vals + 8]
												mem64[a2 + con.Xform.py] = t0
												t0 = mem64[stack + frame.vals + 16]
												mem64[a2 + con.Xform.pz] = t0
												addr_stack @a1, frame.cspec
												t0 = con.ConstraintKind.COPY_LOCATION
												mem32[a1 + con.ConstraintSpec.kind] = t0:32
												t0 = con.FLAG_XYZ
												mem32[a1 + con.ConstraintSpec.flags] = t0:32
												mem64[a1 + con.ConstraintSpec.target_ptr] = a2
												addr_stack @a0, frame.xf_own
												invoke con.eval
												if r0 ~= abi0.REGI_OK then
													mem64[stack + frame.status] = r0
												else
													// pose_pos = owner.p - rest_head
													addr_stack @t0, frame.xf_own
													a0 = mem64[t0 + con.Xform.px]
													a1 = mem64[bptr + rig.Bone.rest_head + 0]
													invoke fm.sub
													mem64[bptr + rig.Bone.pose_pos + 0] = r0
													addr_stack @t0, frame.xf_own
													a0 = mem64[t0 + con.Xform.py]
													a1 = mem64[bptr + rig.Bone.rest_head + 8]
													invoke fm.sub
													mem64[bptr + rig.Bone.pose_pos + 8] = r0
													addr_stack @t0, frame.xf_own
													a0 = mem64[t0 + con.Xform.pz]
													a1 = mem64[bptr + rig.Bone.rest_head + 16]
													invoke fm.sub
													mem64[bptr + rig.Bone.pose_pos + 16] = r0
												end
											end
										end
									else
										a0 = mem64[stack + frame.str_p]
										a1 = mem64[stack + frame.str_l]
										addr @a2, s_kw_track_to
										a3 = 8
										invoke _span_eq_lit
										if r0 ~= 0 then
											// track_to(tx, ty, tz)
											idx = 0
											while idx <u 3 do
												a0 = curp
												a1 = ','
												invoke _cur_consume_char
												if r0 == 0 then
													t0 = abi0.REGI_ERR_PARSE
													mem64[stack + frame.status] = t0
													break
												end
												a0 = sess
												a1 = curp
												invoke _eval_expr_len
												if r1 ~= 0 then
													mem64[stack + frame.status] = r1
													break
												end
												addr_stack @t0, frame.vals
												t1 = idx
												t1 <<= 3
												mem64[t0 + t1] = r0
												idx += 1
											end
											t0 = mem64[stack + frame.status]
											if t0 == 0 then
												a0 = curp
												a1 = ')'
												invoke _cur_consume_char
												if r0 == 0 then
													t0 = abi0.REGI_ERR_PARSE
													mem64[stack + frame.status] = t0
												else
													addr_stack @a2, frame.xf_tgt
													t0 = mem64[stack + frame.vals + 0]
													mem64[a2 + con.Xform.px] = t0
													t0 = mem64[stack + frame.vals + 8]
													mem64[a2 + con.Xform.py] = t0
													t0 = mem64[stack + frame.vals + 16]
													mem64[a2 + con.Xform.pz] = t0
													addr_stack @a1, frame.cspec
													t0 = con.ConstraintKind.TRACK_TO
													mem32[a1 + con.ConstraintSpec.kind] = t0:32
													t0 = con.TRACK_AXIS_Z
													mem32[a1 + con.ConstraintSpec.flags] = t0:32
													mem64[a1 + con.ConstraintSpec.target_ptr] = a2
													addr_stack @a0, frame.xf_own
													invoke con.eval
													if r0 ~= abi0.REGI_OK then
														mem64[stack + frame.status] = r0
													else
														addr_stack @a0, frame.xf_own
														t0 = mem64[a0 + con.Xform.qx]
														mem64[bptr + rig.Bone.pose_rot + 0] = t0
														t0 = mem64[a0 + con.Xform.qy]
														mem64[bptr + rig.Bone.pose_rot + 8] = t0
														t0 = mem64[a0 + con.Xform.qz]
														mem64[bptr + rig.Bone.pose_rot + 16] = t0
														t0 = mem64[a0 + con.Xform.qw]
														mem64[bptr + rig.Bone.pose_rot + 24] = t0
													end
												end
											end
										else
											t0 = abi0.REGI_ERR_UNSUP
											mem64[stack + frame.status] = t0
										end
									end
								end

								// Refresh FK if constraint succeeded
								t0 = mem64[stack + frame.status]
								if t0 == 0 then
									a0 = meta
									a0 += EvalSceneMeta.bones
									a1 = mem32[meta + EvalSceneMeta.bone_count]
									invoke rig.armature_eval_fk
								end
							end
						when 8 then
							// ---- world([sky:1][, bloom:1][, lens:1][, firefly:1]) ----
							t0 = 60
							mem64[stack + frame.vals + 0] = t0
							a0 = curp
							invoke _cur_skip_ws
							t0 = mem64[curp + EvalCur.pos]
							t1 = mem64[curp + EvalCur.len]
							if t0 >=u t1 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
							else
								a0 = mem64[curp + EvalCur.src]
								t1 = mem8[a0 + t0]
								if t1 == ')' then
									t0 += 1
									mem64[curp + EvalCur.pos] = t0
								else
									repeat
										a0 = curp
										invoke _cur_skip_ws
										a0 = curp
										invoke _cur_scan_ident
										if r1 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
											break
										end
										mem64[stack + frame.str_p] = r0
										mem64[stack + frame.str_l] = r1
										t0 = 0
										mem64[stack + frame.vals + 8] = t0
										a0 := r0
										a1 := r1
										addr @a2, s_kw_sky
										a3 = 3
										invoke _span_eq_lit
										if r0 ~= 0 then
											t0 = 32
											mem64[stack + frame.vals + 8] = t0
										else
											a0 = mem64[stack + frame.str_p]
											a1 = mem64[stack + frame.str_l]
											addr @a2, s_kw_bloom
											a3 = 5
											invoke _span_eq_lit
											if r0 ~= 0 then
												t0 = 8
												mem64[stack + frame.vals + 8] = t0
											else
												a0 = mem64[stack + frame.str_p]
												a1 = mem64[stack + frame.str_l]
												addr @a2, s_kw_lens
												a3 = 4
												invoke _span_eq_lit
												if r0 ~= 0 then
													t0 = 16
													mem64[stack + frame.vals + 8] = t0
												else
													a0 = mem64[stack + frame.str_p]
													a1 = mem64[stack + frame.str_l]
													addr @a2, s_kw_firefly
													a3 = 7
													invoke _span_eq_lit
													if r0 ~= 0 then
														t0 = 4
														mem64[stack + frame.vals + 8] = t0
													end
												end
											end
										end
										t0 = mem64[stack + frame.vals + 8]
										if t0 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
											break
										end
										a0 = curp
										a1 = ':'
										invoke _cur_consume_char
										if r0 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
											break
										end
										a0 = curp
										invoke _cur_skip_ws
										t0 = mem64[curp + EvalCur.pos]
										mem64[stack + frame.vals + 16] = t0
										t0 = 0
										mem64[stack + frame.vals + 32] = t0
										a0 = curp
										invoke _cur_scan_ident
										if r1 >u 0 then
											mem64[stack + frame.str_p] = r0
											mem64[stack + frame.str_l] = r1
											a0 := r0
											a1 := r1
											addr @a2, s_kw_true
											a3 = 4
											invoke _span_eq_lit
											if r0 ~= 0 then
												t0 = 1
												mem64[stack + frame.vals + 24] = t0
												mem64[stack + frame.vals + 32] = t0
											else
												a0 = mem64[stack + frame.str_p]
												a1 = mem64[stack + frame.str_l]
												addr @a2, s_kw_false
												a3 = 5
												invoke _span_eq_lit
												if r0 ~= 0 then
													t0 = 0
													mem64[stack + frame.vals + 24] = t0
													t0 = 1
													mem64[stack + frame.vals + 32] = t0
												end
											end
										end
										t0 = mem64[stack + frame.vals + 32]
										if t0 == 0 then
											t0 = mem64[stack + frame.vals + 16]
											mem64[curp + EvalCur.pos] = t0
											a0 = sess
											a1 = curp
											invoke _eval_expr_dimless
											if r1 ~= 0 then
												mem64[stack + frame.status] = r1
												break
											end
											t0 = r0
											movi @t1, 0x7FF0000000000000
											t0 &= t1
											if t0 == t1 then
												t0 = abi0.REGI_ERR_INVAL
												mem64[stack + frame.status] = t0
												break
											end
											a0 := r0
											invoke fm.to_i64_trunc
											mem64[stack + frame.vals + 24] = r0
										end
										t0 = mem64[stack + frame.vals + 0]
										t1 = mem64[stack + frame.vals + 8]
										a0 = mem64[stack + frame.vals + 24]
										if a0 ~= 0 then
											t0 |= t1
										else
											movi @a0, 0xFFFFFFFFFFFFFFFF
											t1 ^= a0
											t0 &= t1
										end
										mem64[stack + frame.vals + 0] = t0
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
										if a1 == ')' then
											t0 += 1
											mem64[curp + EvalCur.pos] = t0
											break
										end
										if a1 ~= ',' then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
											break
										end
										t0 += 1
										mem64[curp + EvalCur.pos] = t0
									until curp == 0
								end
							end
							t0 = mem64[stack + frame.status]
							if t0 == 0 then
								t0 = mem64[stack + frame.vals + 0]
								mem64[meta + EvalSceneMeta._pad] = t0
							end

					end
				end

				r0 = 1
				r1 = mem64[stack + frame.status]
			end
		end
		ret
	end

// _eval_make_terrain_prim(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
align 4
_eval_make_terrain_prim:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(desc: u8[80], key_p: u64, key_l: u64, slot: u64, pos_idx: u64, status: i64, ekind: u64, tmp_a: u64), align 16
			let sess @ abi.s0, curp @ abi.s1, mp @ abi.s2
			sess = a0
			curp = a1
			mp = a2
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0
			mem64[stack + frame.pos_idx] = t0

			addr_stack @a0, frame.desc
			a1 = 80
			invoke mem.zero
			addr_stack @a0, frame.desc
			// Defaults: res=32, scale=1.0, seed=42, octaves=4, falloff=0, flats=0, ridged=0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + cad_ops.TerrainDesc.scale] = t0
			t0 = 32
			mem32[a0 + cad_ops.TerrainDesc.res] = t0:32
			t0 = 42
			mem32[a0 + cad_ops.TerrainDesc.seed] = t0:32
			t0 = 4
			mem32[a0 + cad_ops.TerrainDesc.octaves] = t0:32

			a0 = curp
			invoke _cur_skip_ws
			t0 = mem64[curp + EvalCur.pos]
			t1 = mem64[curp + EvalCur.len]
			if t0 >=u t1 then
				t0 = abi0.REGI_ERR_PARSE
				mem64[stack + frame.status] = t0
			else
				a0 = mem64[curp + EvalCur.src]
				t1 = mem8[a0 + t0]
				if t1 == ')' then
					t0 += 1
					mem64[curp + EvalCur.pos] = t0
				else
					repeat
						// Optional named key: ident ':'
						a0 = curp
						invoke _cur_skip_ws
						t0 = mem64[curp + EvalCur.pos]
						mem64[stack + frame.tmp_a] = t0
						t0 = 0
						mem64[stack + frame.key_l] = t0
						a0 = curp
						invoke _cur_scan_ident
						if r1 >u 0 then
							mem64[stack + frame.key_p] = r0
							mem64[stack + frame.key_l] = r1
							a0 = curp
							invoke _cur_skip_ws
							t0 = mem64[curp + EvalCur.pos]
							t1 = mem64[curp + EvalCur.len]
							a1 = 0
							if t0 <u t1 then
								a0 = mem64[curp + EvalCur.src]
								a1 = mem8[a0 + t0]
							end
							if a1 == ':' then
								t0 += 1
								mem64[curp + EvalCur.pos] = t0
							else
								t0 = 0
								mem64[stack + frame.key_l] = t0
								t0 = mem64[stack + frame.tmp_a]
								mem64[curp + EvalCur.pos] = t0
							end
						else
							t0 = mem64[stack + frame.tmp_a]
							mem64[curp + EvalCur.pos] = t0
						end

						t0 = mem64[stack + frame.key_l]
						if t0 >u 0 then
							a0 = 26
							a1 = mem64[stack + frame.key_p]
							a2 = t0
							invoke _resolve_cad_kwarg
							if r0 <s 0 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
								break
							end
							mem64[stack + frame.slot] = r0
						else
							t0 = mem64[stack + frame.pos_idx]
							if t0 >=u 12 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
								break
							end
							mem64[stack + frame.slot] = t0
							t0 += 1
							mem64[stack + frame.pos_idx] = t0
						end

						t0 = mem64[stack + frame.slot]
						if t0 <=u 2 then
							// sx, sy, height (length)
							a0 = sess
							a1 = curp
							invoke _eval_expr_len
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								t0 = abi0.REGI_ERR_INVAL
								if r1 == t0 then
									t0 = 1
									mem64[stack + frame.ekind] = t0
								end
								break
							end
							addr_stack @a1, frame.desc
							t0 = mem64[stack + frame.slot]
							t0 <<= 3
							a1 += t0
							mem64[a1 + cad_ops.TerrainDesc.sx] = r0
						elseif t0 == 3 then
							// res (2..65535)
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							t0 = r0
							movi @t1, 0x7FF0000000000000
							t0 &= t1
							if t0 == t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							a0 := r0
							invoke fm.to_i64_trunc
							if r0 <s 2 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							movi @t1, 65535
							if r0 >s t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							addr_stack @a1, frame.desc
							t0 = r0
							mem32[a1 + cad_ops.TerrainDesc.res] = t0:32
						elseif t0 == 4 then
							// scale (dimensionless)
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							addr_stack @a1, frame.desc
							mem64[a1 + cad_ops.TerrainDesc.scale] = r0
						elseif t0 == 5 then
							// seed
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							t0 = r0
							movi @t1, 0x7FF0000000000000
							t0 &= t1
							if t0 == t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							a0 := r0
							invoke fm.to_i64_trunc
							addr_stack @a1, frame.desc
							t0 = r0
							mem32[a1 + cad_ops.TerrainDesc.seed] = t0:32
						elseif t0 == 6 then
							// octaves (1..32)
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							t0 = r0
							movi @t1, 0x7FF0000000000000
							t0 &= t1
							if t0 == t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							a0 := r0
							invoke fm.to_i64_trunc
							if r0 <s 1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							elseif r0 >s 32 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							addr_stack @a1, frame.desc
							t0 = r0
							mem32[a1 + cad_ops.TerrainDesc.octaves] = t0:32
						elseif t0 == 7 then
							// falloff (dimensionless)
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							addr_stack @a1, frame.desc
							mem64[a1 + cad_ops.TerrainDesc.falloff] = r0
						elseif t0 == 8 then
							// flat_x (length)
							a0 = sess
							a1 = curp
							invoke _eval_expr_len
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							addr_stack @a1, frame.desc
							a1 += cad_ops.TerrainDesc.flat_x
							mem64[a1 + 0] = r0
						elseif t0 == 9 then
							// flat_y (length)
							a0 = sess
							a1 = curp
							invoke _eval_expr_len
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							addr_stack @a1, frame.desc
							a1 += cad_ops.TerrainDesc.flat_y
							mem64[a1 + 0] = r0
						elseif t0 == 10 then
							// flat_r (length)
							a0 = sess
							a1 = curp
							invoke _eval_expr_len
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							addr_stack @a1, frame.desc
							a1 += cad_ops.TerrainDesc.flat_r
							mem64[a1 + 0] = r0
						else
							// ridged
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							t0 = r0
							movi @t1, 0x7FF0000000000000
							t0 &= t1
							if t0 == t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							a0 := r0
							invoke fm.to_i64_trunc
							addr_stack @a1, frame.desc
							if r0 ~= 0 then
								t0 = 1
							else
								t0 = 0
							end
							mem32[a1 + cad_ops.TerrainDesc.ridged] = t0:32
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
						t1 = mem8[a0 + t0]
						if t1 == ')' then
							t0 += 1
							mem64[curp + EvalCur.pos] = t0
							break
						end
						if t1 ~= ',' then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.status] = t0
							break
						end
						t0 += 1
						mem64[curp + EvalCur.pos] = t0
					until curp == 0
				end
			end

			t0 = mem64[stack + frame.status]
			if t0 == 0 then
				a0 = mp
				addr_stack @a1, frame.desc
				invoke cad_ops.make_terrain
				if r0 ~= abi0.REGI_OK then
					mem64[stack + frame.status] = r0
					t0 = 2
					mem64[stack + frame.ekind] = t0
				end
			end
			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// _eval_make_ico_prim(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
align 4
_eval_make_ico_prim:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(key_p: u64, key_l: u64, slot: u64, pos_idx: u64, status: i64, ekind: u64, tmp_a: u64, radius: u64, subdiv: u64), align 16
			let sess @ abi.s0, curp @ abi.s1, mp @ abi.s2
			sess = a0
			curp = a1
			mp = a2
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0
			mem64[stack + frame.pos_idx] = t0
			mem64[stack + frame.radius] = t0
			t0 = 2
			mem64[stack + frame.subdiv] = t0

			a0 = curp
			invoke _cur_skip_ws
			t0 = mem64[curp + EvalCur.pos]
			t1 = mem64[curp + EvalCur.len]
			if t0 >=u t1 then
				t0 = abi0.REGI_ERR_PARSE
				mem64[stack + frame.status] = t0
			else
				a0 = mem64[curp + EvalCur.src]
				t1 = mem8[a0 + t0]
				if t1 == ')' then
					t0 += 1
					mem64[curp + EvalCur.pos] = t0
				else
					repeat
						a0 = curp
						invoke _cur_skip_ws
						t0 = mem64[curp + EvalCur.pos]
						mem64[stack + frame.tmp_a] = t0
						t0 = 0
						mem64[stack + frame.key_l] = t0
						a0 = curp
						invoke _cur_scan_ident
						if r1 >u 0 then
							mem64[stack + frame.key_p] = r0
							mem64[stack + frame.key_l] = r1
							a0 = curp
							invoke _cur_skip_ws
							t0 = mem64[curp + EvalCur.pos]
							t1 = mem64[curp + EvalCur.len]
							a1 = 0
							if t0 <u t1 then
								a0 = mem64[curp + EvalCur.src]
								a1 = mem8[a0 + t0]
							end
							if a1 == ':' then
								t0 += 1
								mem64[curp + EvalCur.pos] = t0
							else
								t0 = 0
								mem64[stack + frame.key_l] = t0
								t0 = mem64[stack + frame.tmp_a]
								mem64[curp + EvalCur.pos] = t0
							end
						else
							t0 = mem64[stack + frame.tmp_a]
							mem64[curp + EvalCur.pos] = t0
						end

						t0 = mem64[stack + frame.key_l]
						if t0 >u 0 then
							a0 = 27
							a1 = mem64[stack + frame.key_p]
							a2 = t0
							invoke _resolve_cad_kwarg
							if r0 <s 0 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
								break
							end
							mem64[stack + frame.slot] = r0
						else
							t0 = mem64[stack + frame.pos_idx]
							if t0 >=u 2 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
								break
							end
							mem64[stack + frame.slot] = t0
							t0 += 1
							mem64[stack + frame.pos_idx] = t0
						end

						t0 = mem64[stack + frame.slot]
						if t0 == 0 then
							a0 = sess
							a1 = curp
							invoke _eval_expr_len
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							mem64[stack + frame.radius] = r0
						else
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							t0 = r0
							movi @t1, 0x7FF0000000000000
							t0 &= t1
							if t0 == t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							a0 := r0
							invoke fm.to_i64_trunc
							if r0 <s 0 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							elseif r0 >s 13 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							mem64[stack + frame.subdiv] = r0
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
						t1 = mem8[a0 + t0]
						if t1 == ')' then
							t0 += 1
							mem64[curp + EvalCur.pos] = t0
							break
						end
						if t1 ~= ',' then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.status] = t0
							break
						end
						t0 += 1
						mem64[curp + EvalCur.pos] = t0
					until curp == 0
				end
			end

			t0 = mem64[stack + frame.status]
			if t0 == 0 then
				a0 = mp
				a1 = mem64[stack + frame.radius]
				a2 = mem64[stack + frame.subdiv]
				invoke cad_ops.make_icosphere
				if r0 ~= abi0.REGI_OK then
					mem64[stack + frame.status] = r0
					t0 = 2
					mem64[stack + frame.ekind] = t0
				end
			end
			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// _eval_make_arc_tube_prim(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
align 4
_eval_make_arc_tube_prim:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(desc: u8[72], key_p: u64, key_l: u64, slot: u64, pos_idx: u64, status: i64, ekind: u64, tmp_a: u64, radius: u64, bend: u64, deg: u64, segs: u64, arc_segs: u64, has_bend: u64), align 16
			let sess @ abi.s0, curp @ abi.s1, mp @ abi.s2
			sess = a0
			curp = a1
			mp = a2
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0
			mem64[stack + frame.pos_idx] = t0
			mem64[stack + frame.radius] = t0
			mem64[stack + frame.bend] = t0
			mem64[stack + frame.has_bend] = t0
			movi @t0, 0x4056800000000000        // deg = 90.0
			mem64[stack + frame.deg] = t0
			t0 = 12
			mem64[stack + frame.segs] = t0
			t0 = 16
			mem64[stack + frame.arc_segs] = t0

			a0 = curp
			invoke _cur_skip_ws
			t0 = mem64[curp + EvalCur.pos]
			t1 = mem64[curp + EvalCur.len]
			if t0 >=u t1 then
				t0 = abi0.REGI_ERR_PARSE
				mem64[stack + frame.status] = t0
			else
				a0 = mem64[curp + EvalCur.src]
				t1 = mem8[a0 + t0]
				if t1 == ')' then
					t0 += 1
					mem64[curp + EvalCur.pos] = t0
				else
					repeat
						a0 = curp
						invoke _cur_skip_ws
						t0 = mem64[curp + EvalCur.pos]
						mem64[stack + frame.tmp_a] = t0
						t0 = 0
						mem64[stack + frame.key_l] = t0
						a0 = curp
						invoke _cur_scan_ident
						if r1 >u 0 then
							mem64[stack + frame.key_p] = r0
							mem64[stack + frame.key_l] = r1
							a0 = curp
							invoke _cur_skip_ws
							t0 = mem64[curp + EvalCur.pos]
							t1 = mem64[curp + EvalCur.len]
							a1 = 0
							if t0 <u t1 then
								a0 = mem64[curp + EvalCur.src]
								a1 = mem8[a0 + t0]
							end
							if a1 == ':' then
								t0 += 1
								mem64[curp + EvalCur.pos] = t0
							else
								t0 = 0
								mem64[stack + frame.key_l] = t0
								t0 = mem64[stack + frame.tmp_a]
								mem64[curp + EvalCur.pos] = t0
							end
						else
							t0 = mem64[stack + frame.tmp_a]
							mem64[curp + EvalCur.pos] = t0
						end

						t0 = mem64[stack + frame.key_l]
						if t0 >u 0 then
							a0 = 28
							a1 = mem64[stack + frame.key_p]
							a2 = t0
							invoke _resolve_cad_kwarg
							if r0 <s 0 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
								break
							end
							mem64[stack + frame.slot] = r0
						else
							t0 = mem64[stack + frame.pos_idx]
							if t0 >=u 5 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
								break
							end
							mem64[stack + frame.slot] = t0
							t0 += 1
							mem64[stack + frame.pos_idx] = t0
						end

						t0 = mem64[stack + frame.slot]
						if t0 == 0 then
							a0 = sess
							a1 = curp
							invoke _eval_expr_len
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							mem64[stack + frame.radius] = r0
						elseif t0 == 1 then
							a0 = sess
							a1 = curp
							invoke _eval_expr_len
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							mem64[stack + frame.bend] = r0
							t1 = 1
							mem64[stack + frame.has_bend] = t1
						elseif t0 == 2 then
							a0 = sess
							a1 = curp
							invoke _eval_expr_deg
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							mem64[stack + frame.deg] = r0
						elseif t0 == 3 then
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							t0 = r0
							movi @t1, 0x7FF0000000000000
							t0 &= t1
							if t0 == t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							a0 := r0
							invoke fm.to_i64_trunc
							movi @t1, 0xFFFFFFFF
							if r0 <s 3 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							elseif r0 >u t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							mem64[stack + frame.segs] = r0
						else
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							t0 = r0
							movi @t1, 0x7FF0000000000000
							t0 &= t1
							if t0 == t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							a0 := r0
							invoke fm.to_i64_trunc
							movi @t1, 0xFFFFFFFF
							if r0 <s 2 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							elseif r0 >u t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							mem64[stack + frame.arc_segs] = r0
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
						t1 = mem8[a0 + t0]
						if t1 == ')' then
							t0 += 1
							mem64[curp + EvalCur.pos] = t0
							break
						end
						if t1 ~= ',' then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.status] = t0
							break
						end
						t0 += 1
						mem64[curp + EvalCur.pos] = t0
					until curp == 0
				end
			end

			t0 = mem64[stack + frame.status]
			if t0 == 0 then
				t0 = mem64[stack + frame.has_bend]
				if t0 == 0 then
					a0 = mem64[stack + frame.radius]
					movi @a1, 0x4008000000000000    // 3.0 * radius
					invoke fm.mul
					mem64[stack + frame.bend] = r0
				end
				addr_stack @a0, frame.desc
				a1 = 72
				invoke mem.zero
				addr_stack @a0, frame.desc
				t0 = mem64[stack + frame.bend]
				mem64[a0 + cad_ops.ArcTubeDesc.rx] = t0
				mem64[a0 + cad_ops.ArcTubeDesc.rz] = t0
				t0 = mem64[stack + frame.deg]
				mem64[a0 + cad_ops.ArcTubeDesc.end_deg] = t0
				t0 = mem64[stack + frame.radius]
				mem64[a0 + cad_ops.ArcTubeDesc.radius] = t0
				t0 = mem64[stack + frame.segs]
				mem32[a0 + cad_ops.ArcTubeDesc.segs] = t0:32
				t0 = mem64[stack + frame.arc_segs]
				mem32[a0 + cad_ops.ArcTubeDesc.arc_segs] = t0:32

				a0 = mp
				addr_stack @a1, frame.desc
				invoke cad_ops.make_arc_tube
				if r0 ~= abi0.REGI_OK then
					mem64[stack + frame.status] = r0
					t0 = 2
					mem64[stack + frame.ekind] = t0
				end
			end
			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// _eval_op_solidify(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
align 4
_eval_op_solidify:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(tmp_mesh: u8[96], status: i64, ekind: u64), align 16
			let sess @ abi.s0, curp @ abi.s1, mp @ abi.s2
			sess = a0
			curp = a1
			mp = a2
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0

			a0 = sess
			a1 = curp
			invoke _eval_expr_len
			if r1 ~= 0 then
				mem64[stack + frame.status] = r1
				t0 = abi0.REGI_ERR_INVAL
				if r1 == t0 then
					t0 = 1
					mem64[stack + frame.ekind] = t0
				end
			else
				a1 = r0
				a0 = mp
				addr_stack @a2, frame.tmp_mesh
				invoke cad_ops.mesh_solidify
				if r0 ~= abi0.REGI_OK then
					mem64[stack + frame.status] = r0
					t0 = 2
					mem64[stack + frame.ekind] = t0
				else
					a0 = mp
					invoke em.free
					a0 = mp
					addr_stack @a1, frame.tmp_mesh
					a2 = abi0.EditMesh.SIZE
					invoke mem.copy
				end
			end
			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// _eval_op_radial(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
align 4
_eval_op_radial:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(desc: u8[16], tmp_mesh: u8[96], key_p: u64, key_l: u64, slot: u64, pos_idx: u64, status: i64, ekind: u64, tmp_a: u64), align 16
			let sess @ abi.s0, curp @ abi.s1, mp @ abi.s2
			sess = a0
			curp = a1
			mp = a2
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0
			mem64[stack + frame.pos_idx] = t0

			addr_stack @a0, frame.desc
			a1 = 16
			invoke mem.zero
			addr_stack @a0, frame.desc
			t0 = 2
			mem32[a0 + cad_ops.RadialDesc.axis] = t0:32

			a0 = curp
			invoke _cur_skip_ws
			t0 = mem64[curp + EvalCur.pos]
			t1 = mem64[curp + EvalCur.len]
			if t0 >=u t1 then
				t0 = abi0.REGI_ERR_PARSE
				mem64[stack + frame.status] = t0
			else
				a0 = mem64[curp + EvalCur.src]
				t1 = mem8[a0 + t0]
				if t1 ~= ')' then
					repeat
						a0 = curp
						invoke _cur_skip_ws
						t0 = mem64[curp + EvalCur.pos]
						mem64[stack + frame.tmp_a] = t0
						t0 = 0
						mem64[stack + frame.key_l] = t0
						a0 = curp
						invoke _cur_scan_ident
						if r1 >u 0 then
							mem64[stack + frame.key_p] = r0
							mem64[stack + frame.key_l] = r1
							a0 = curp
							invoke _cur_skip_ws
							t0 = mem64[curp + EvalCur.pos]
							t1 = mem64[curp + EvalCur.len]
							a1 = 0
							if t0 <u t1 then
								a0 = mem64[curp + EvalCur.src]
								a1 = mem8[a0 + t0]
							end
							if a1 == ':' then
								t0 += 1
								mem64[curp + EvalCur.pos] = t0
							else
								t0 = 0
								mem64[stack + frame.key_l] = t0
								t0 = mem64[stack + frame.tmp_a]
								mem64[curp + EvalCur.pos] = t0
							end
						else
							t0 = mem64[stack + frame.tmp_a]
							mem64[curp + EvalCur.pos] = t0
						end

						t0 = mem64[stack + frame.key_l]
						if t0 >u 0 then
							a0 = 29
							a1 = mem64[stack + frame.key_p]
							a2 = t0
							invoke _resolve_cad_kwarg
							if r0 <s 0 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
								break
							end
							mem64[stack + frame.slot] = r0
						else
							t0 = mem64[stack + frame.pos_idx]
							if t0 >=u 4 then
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
								break
							end
							mem64[stack + frame.slot] = t0
							t0 += 1
							mem64[stack + frame.pos_idx] = t0
						end

						t0 = mem64[stack + frame.slot]
						if t0 == 0 then
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							t0 = r0
							movi @t1, 0x7FF0000000000000
							t0 &= t1
							if t0 == t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							a0 := r0
							invoke fm.to_i64_trunc
							if r0 <=s 0 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							movi @t1, 0xFFFFFFFF
							if r0 >u t1 then
								t0 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.status] = t0
								break
							end
							addr_stack @a1, frame.desc
							t0 = r0
							mem32[a1 + cad_ops.RadialDesc.count] = t0:32
						elseif t0 == 1 then
							// deg/span: accepted for syntax; RadialDesc sweeps a full 360 deg
							a0 = sess
							a1 = curp
							invoke _eval_expr_deg
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
						elseif t0 == 2 then
							// axis: x/y/z identifier or 0/1/2 numeric
							a0 = curp
							invoke _cur_skip_ws
							t0 = mem64[curp + EvalCur.pos]
							mem64[stack + frame.tmp_a] = t0
							a0 = curp
							invoke _cur_scan_ident
							if r1 >u 0 then
								mem64[stack + frame.key_p] = r0
								mem64[stack + frame.key_l] = r1
								a0 := r0
								a1 := r1
								addr @a2, s_kw_axis_x
								a3 = 1
								invoke _span_eq_lit
								if r0 ~= 0 then
									addr_stack @a1, frame.desc
									t0 = 0
									mem32[a1 + cad_ops.RadialDesc.axis] = t0:32
								else
									a0 = mem64[stack + frame.key_p]
									a1 = mem64[stack + frame.key_l]
									addr @a2, s_kw_axis_y
									a3 = 1
									invoke _span_eq_lit
									if r0 ~= 0 then
										addr_stack @a1, frame.desc
										t0 = 1
										mem32[a1 + cad_ops.RadialDesc.axis] = t0:32
									else
										a0 = mem64[stack + frame.key_p]
										a1 = mem64[stack + frame.key_l]
										addr @a2, s_kw_axis_z
										a3 = 1
										invoke _span_eq_lit
										if r0 ~= 0 then
											addr_stack @a1, frame.desc
											t0 = 2
											mem32[a1 + cad_ops.RadialDesc.axis] = t0:32
										else
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
										end
									end
								end
							else
								t0 = mem64[stack + frame.tmp_a]
								mem64[curp + EvalCur.pos] = t0
								a0 = sess
								a1 = curp
								invoke _eval_expr_dimless
								if r1 ~= 0 then
									mem64[stack + frame.status] = r1
								else
									t0 = r0
									movi @t1, 0x7FF0000000000000
									t0 &= t1
									if t0 == t1 then
										t0 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.status] = t0
									else
										a0 := r0
										invoke fm.to_i64_trunc
										if r0 <s 0 then
											t0 = abi0.REGI_ERR_INVAL
											mem64[stack + frame.status] = t0
										elseif r0 >s 2 then
											t0 = abi0.REGI_ERR_INVAL
											mem64[stack + frame.status] = t0
										else
											addr_stack @a1, frame.desc
											t0 = r0
											mem32[a1 + cad_ops.RadialDesc.axis] = t0:32
										end
									end
								end
							end
							t0 = mem64[stack + frame.status]
							if t0 ~= 0 then
								break
							end
						else
							a0 = sess
							a1 = curp
							invoke _eval_expr_len
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							addr_stack @a1, frame.desc
							mem64[a1 + cad_ops.RadialDesc.radius] = r0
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
						t1 = mem8[a0 + t0]
						if t1 == ')' then
							break
						end
						if t1 ~= ',' then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.status] = t0
							break
						end
						t0 += 1
						mem64[curp + EvalCur.pos] = t0
					until curp == 0
				end
			end

			t0 = mem64[stack + frame.status]
			if t0 == 0 then
				a0 = mp
				addr_stack @a1, frame.desc
				addr_stack @a2, frame.tmp_mesh
				invoke cad_ops.mesh_radial
				if r0 ~= abi0.REGI_OK then
					mem64[stack + frame.status] = r0
					t0 = 2
					mem64[stack + frame.ekind] = t0
				else
					a0 = mp
					invoke em.free
					a0 = mp
					addr_stack @a1, frame.tmp_mesh
					a2 = abi0.EditMesh.SIZE
					invoke mem.copy
				end
			end
			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// _eval_make_stroke_pts(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
// Parses stroke_pts(x0,y0,z0,r0, x1,y1,z1,r1, ... [, closed:1, sides:8]) and calls drw.points_to_stroke_mesh.
align 4
_eval_make_stroke_pts:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(saved_pos: u64, key_p: u64, key_l: u64, closed_f: u64, sides_v: u64, status: i64, ekind: u64), align 16
			let sess @ abi.s0, curp @ abi.s1, mp @ abi.s2, buf @ abi.s3, vcnt @ abi.s4
			sess = a0
			curp = a1
			mp = a2
			vcnt = 0
			t0 = 0
			mem64[stack + frame.closed_f] = t0
			t0 = 8
			mem64[stack + frame.sides_v] = t0
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0

			movi @a0, 4096
			invoke vm.alloc_rw
			buf = r0
			if buf == 0 then
				t0 = abi0.REGI_ERR_OOM
				mem64[stack + frame.status] = t0
			else
				repeat
					a0 = curp
					a1 = ')'
					invoke _cur_consume_char
					if r0 ~= 0 then
						break
					end

					if vcnt >u 0 then
						// Comma already consumed after previous item unless first kwarg came right after
					end

					// Check optional named kwarg: closed: or sides:
					a0 = curp
					invoke _cur_skip_ws
					t0 = mem64[curp + EvalCur.pos]
					mem64[stack + frame.saved_pos] = t0
					a0 = curp
					invoke _cur_scan_ident
					t1 = 0
					if r1 >u 0 then
						mem64[stack + frame.key_p] = r0
						mem64[stack + frame.key_l] = r1
						a0 = curp
						a1 = ':'
						invoke _cur_consume_char
						t1 = r0
					end

					if t1 ~= 0 then
						a0 = mem64[stack + frame.key_p]
						a1 = mem64[stack + frame.key_l]
						addr @a2, s_kw_closed
						a3 = 6
						invoke _span_eq_lit
						if r0 ~= 0 then
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
								break
							end
							a0 := r0
							invoke fm.to_i64_trunc
							if r0 ~= 0 then
								r0 = 1
							end
							mem64[stack + frame.closed_f] = r0
						else
							a0 = mem64[stack + frame.key_p]
							a1 = mem64[stack + frame.key_l]
							addr @a2, s_kw_sides
							a3 = 5
							invoke _span_eq_lit
							if r0 ~= 0 then
								a0 = sess
								a1 = curp
								invoke _eval_expr_dimless
								if r1 ~= 0 then
									mem64[stack + frame.status] = r1
									break
								end
								a0 := r0
								invoke fm.to_i64_trunc
								if r0 <s 4 then
									r0 = 4
								elseif r0 >s 16 then
									r0 = 16
								end
								mem64[stack + frame.sides_v] = r0
							else
								t0 = abi0.REGI_ERR_PARSE
								mem64[stack + frame.status] = t0
								break
							end
						end
					else
						// Positional coordinate/radius (scaled by unit_scale)
						t0 = mem64[stack + frame.saved_pos]
						mem64[curp + EvalCur.pos] = t0
						if vcnt >=u 256 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.status] = t0
							t0 = 2
							mem64[stack + frame.ekind] = t0
							break
						end
						a0 = sess
						a1 = curp
						invoke _eval_expr_len
						if r1 ~= 0 then
							mem64[stack + frame.status] = r1
							break
						end
						t0 = vcnt
						t0 <<= 3
						mem64[buf + t0] = r0
						vcnt += 1
					end

					a0 = curp
					a1 = ','
					invoke _cur_consume_char
					if r0 == 0 then
						a0 = curp
						a1 = ')'
						invoke _cur_consume_char
						if r0 == 0 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.status] = t0
						end
						break
					else
						// Reject trailing comma before ')'
						a0 = curp
						a1 = ')'
						invoke _cur_consume_char
						if r0 ~= 0 then
							t0 = abi0.REGI_ERR_PARSE
							mem64[stack + frame.status] = t0
							break
						end
					end
				until curp == 0

				t0 = mem64[stack + frame.status]
				if t0 == 0 then
					t1 = vcnt
					t1 &= 3
					if vcnt <u 8 then
						t0 = abi0.REGI_ERR_INVAL
						mem64[stack + frame.status] = t0
						t0 = 2
						mem64[stack + frame.ekind] = t0
					elseif t1 ~= 0 then
						t0 = abi0.REGI_ERR_INVAL
						mem64[stack + frame.status] = t0
						t0 = 2
						mem64[stack + frame.ekind] = t0
					else
						a0 = buf
						a1 = vcnt
						a1 >>= 2
						a2 = mem64[stack + frame.closed_f]
						a3 = mem64[stack + frame.sides_v]
						a4 = mp
						invoke drw.points_to_stroke_mesh
						if r0 ~= abi0.REGI_OK then
							mem64[stack + frame.status] = r0
							t0 = 2
							mem64[stack + frame.ekind] = t0
						end
					end
				end

				a0 = buf
				movi @a1, 4096
				invoke vm.free
			end

			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// _eval_make_fluid_sim(arg0=*EvalSession, arg1=*EvalCur, arg2=*EditMesh mp) -> (ret0=status, ret1=ekind)
// Parses fluid_sim(dim [, steps [, iso]]), runs MAC Eulerian fluid solver, exports to BrickTree,
// and contours a smooth watertight Surface Nets mesh via sdf.enforce_manifold_q3 + sdf.build_dual_quads.
align 4
_eval_make_fluid_sim:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(fg: u8[96], tree: u8[320], dims: u64[3], dim: i64, steps: i64, iso: u64, dx: u64, nx: u64, vals_p: u64, vids_p: u64, grid_sz: u64, ix: u64, iy: u64, iz: u64, cx: u64, cy: u64, cz: u64, wx: u64, wy: u64, wz: u64, status: i64, ekind: u64), align 16
			let sess @ abi.s0, curp @ abi.s1, mp @ abi.s2, idx @ abi.s3, plane_s @ abi.s4
			sess = a0
			curp = a1
			mp = a2
			t0 = 0
			mem64[stack + frame.status] = t0
			mem64[stack + frame.ekind] = t0
			t0 = 8
			mem64[stack + frame.steps] = t0
			movi @t0, F64_0P1
			mem64[stack + frame.iso] = t0

			// Parse dim [, steps [, iso]] ')'
			a0 = sess
			a1 = curp
			invoke _eval_expr_dimless
			if r1 ~= 0 then
				mem64[stack + frame.status] = r1
			else
				a0 := r0
				invoke fm.to_i64_trunc
				mem64[stack + frame.dim] = r0
				a0 = curp
				a1 = ','
				invoke _cur_consume_char
				if r0 ~= 0 then
					a0 = sess
					a1 = curp
					invoke _eval_expr_dimless
					if r1 ~= 0 then
						mem64[stack + frame.status] = r1
					else
						a0 := r0
						invoke fm.to_i64_trunc
						mem64[stack + frame.steps] = r0
						a0 = curp
						a1 = ','
						invoke _cur_consume_char
						if r0 ~= 0 then
							a0 = sess
							a1 = curp
							invoke _eval_expr_dimless
							if r1 ~= 0 then
								mem64[stack + frame.status] = r1
							else
								mem64[stack + frame.iso] = r0
							end
						end
					end
				end
			end

			t0 = mem64[stack + frame.status]
			if t0 == 0 then
				a0 = curp
				a1 = ')'
				invoke _cur_consume_char
				if r0 == 0 then
					t0 = abi0.REGI_ERR_PARSE
					mem64[stack + frame.status] = t0
				else
					// Validate 8 <= dim <= 32, 0 <= steps <= 32, iso > 0
					t0 = mem64[stack + frame.dim]
					t1 = mem64[stack + frame.steps]
					if t0 <s 8 then
						t0 = abi0.REGI_ERR_INVAL
						mem64[stack + frame.status] = t0
						t0 = 2
						mem64[stack + frame.ekind] = t0
					elseif t0 >s 32 then
						t0 = abi0.REGI_ERR_INVAL
						mem64[stack + frame.status] = t0
						t0 = 2
						mem64[stack + frame.ekind] = t0
					elseif t1 <s 0 then
						t0 = abi0.REGI_ERR_INVAL
						mem64[stack + frame.status] = t0
						t0 = 2
						mem64[stack + frame.ekind] = t0
					elseif t1 >s 32 then
						t0 = abi0.REGI_ERR_INVAL
						mem64[stack + frame.status] = t0
						t0 = 2
						mem64[stack + frame.ekind] = t0
					else
						a0 = mem64[stack + frame.iso]
						a1 = 0
						invoke fm.cmp_gt
						if r0 == 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.status] = t0
							t0 = 2
							mem64[stack + frame.ekind] = t0
						end
					end
				end
			end

			t0 = mem64[stack + frame.status]
			if t0 == 0 then
				// dx = 1.0 / dim
				a0 = mem64[stack + frame.dim]
				invoke fm.from_i64
				a1 = r0
				movi @a0, fm.F64_ONE
				invoke fm.div
				mem64[stack + frame.dx] = r0

				// Initialize dynamic FluidGrid
				addr_stack @a0, frame.fg
				a1 = mem64[stack + frame.dim]
				a2 = a1
				a3 = a1
				a4 = mem64[stack + frame.dx]
				invoke fvol.init_dynamic
				if r0 ~= abi0.REGI_OK then
					mem64[stack + frame.status] = r0
					t0 = 2
					mem64[stack + frame.ekind] = t0
				else
					// Inject centered 3x3x3 buoyant source at (dim/2, dim/2, max(2, dim/4))
					t0 = mem64[stack + frame.dim]
					t1 = t0
					t1 >>= 1
					mem64[stack + frame.cx] = t1
					mem64[stack + frame.cy] = t1
					t1 = t0
					t1 >>= 2
					if t1 <u 2 then
						t1 = 2
					end
					mem64[stack + frame.cz] = t1

					t0 = 0
					mem64[stack + frame.iz] = t0
					while t0 <u 3 do
						t0 = 0
						mem64[stack + frame.iy] = t0
						while t0 <u 3 do
							t0 = 0
							mem64[stack + frame.ix] = t0
							while t0 <u 3 do
								addr_stack @a0, frame.fg
								a1 = mem64[stack + frame.cx]
								t0 = mem64[stack + frame.ix]
								a1 += t0
								a1 -= 1
								a2 = mem64[stack + frame.cy]
								t0 = mem64[stack + frame.iy]
								a2 += t0
								a2 -= 1
								a3 = mem64[stack + frame.cz]
								t0 = mem64[stack + frame.iz]
								a3 += t0
								a3 -= 1
								movi @a4, fm.F64_TWO
								invoke fvol.add_source
								t0 = mem64[stack + frame.ix]
								t0 += 1
								mem64[stack + frame.ix] = t0
							end
							t0 = mem64[stack + frame.iy]
							t0 += 1
							mem64[stack + frame.iy] = t0
						end
						t0 = mem64[stack + frame.iz]
						t0 += 1
						mem64[stack + frame.iz] = t0
					end

					// Step buoyant gas solver
					idx = 0
					t1 = mem64[stack + frame.steps]
					while idx <u t1 do
						addr_stack @a0, frame.fg
						movi @a1, F64_0P1
						movi @a2, F64_THREE
						a3 = 8
						invoke fvol.step_gas
						idx += 1
						t1 = mem64[stack + frame.steps]
					end

					// Export signed distance into temporary BrickTree
					addr_stack @a0, frame.tree
					a1 = mem64[stack + frame.dx]
					movi @a2, 4096
					invoke bt.init
					if r0 ~= abi0.REGI_OK then
						mem64[stack + frame.status] = r0
						t0 = 2
						mem64[stack + frame.ekind] = t0
					else
						addr_stack @a0, frame.fg
						addr_stack @a1, frame.tree
						a2 = mem64[stack + frame.iso]
						invoke fvol.export_brick_tree
						if r0 == 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.status] = t0
							t0 = 2
							mem64[stack + frame.ekind] = t0
						else
							// Allocate padded (dim+2)^3 Surface Nets grid (vals f64 + vids u32)
							t0 = mem64[stack + frame.dim]
							t0 += 2
							mem64[stack + frame.nx] = t0
							mem64[stack + frame.dims + 0] = t0
							mem64[stack + frame.dims + 8] = t0
							mem64[stack + frame.dims + 16] = t0
							plane_s = t0
							plane_s *= t0
							a0 = plane_s
							a0 *= t0                        // N = nx^3
							a1 = a0
							a1 <<= 3                        // vals_bytes
							mem64[stack + frame.cx] = a1
							a0 <<= 2                        // vids_bytes
							a0 += a1
							a0 += 4095
							movi @t1, 0xFFFFFFFFFFFFF000
							a0 &= t1
							mem64[stack + frame.grid_sz] = a0
							invoke vm.alloc_rw
							if r0 == 0 then
								t0 = abi0.REGI_ERR_OOM
								mem64[stack + frame.status] = t0
							else
								mem64[stack + frame.vals_p] = r0
								t0 = mem64[stack + frame.cx]
								r0 += t0
								mem64[stack + frame.vids_p] = r0

								// Fill padded SDF grid from BrickTree (+1.0 on 1-cell border so mesh is closed!)
								t0 = 0
								mem64[stack + frame.iz] = t0
								t1 = mem64[stack + frame.nx]
								while t0 <u t1 do
									t0 = 0
									mem64[stack + frame.iy] = t0
									t1 = mem64[stack + frame.nx]
									while t0 <u t1 do
										t0 = 0
										mem64[stack + frame.ix] = t0
										t1 = mem64[stack + frame.nx]
										while t0 <u t1 do
											a3 = mem64[stack + frame.nx]
											a3 -= 1
											a0 = mem64[stack + frame.ix]
											a1 = mem64[stack + frame.iy]
											a2 = mem64[stack + frame.iz]
											t0 = 0
											if a0 == 0 then
												t0 = 1
											elseif a1 == 0 then
												t0 = 1
											elseif a2 == 0 then
												t0 = 1
											elseif a0 == a3 then
												t0 = 1
											elseif a1 == a3 then
												t0 = 1
											elseif a2 == a3 then
												t0 = 1
											end
											if t0 ~= 0 then
												movi @r0, fm.F64_ONE
											else
												a1 = a0
												a1 -= 1
												a2 = mem64[stack + frame.iy]
												a2 -= 1
												a3 = mem64[stack + frame.iz]
												a3 -= 1
												addr_stack @a0, frame.tree
												invoke bt.get_sdf_f32
												if r1 ~= 0 then
													a0 := r0
													invoke fm.from_f32
												else
													movi @r0, fm.F64_ONE
												end
											end
											// idx = iz * plane_s + iy * nx + ix
											idx = mem64[stack + frame.iz]
											idx *= plane_s
											t0 = mem64[stack + frame.iy]
											t1 = mem64[stack + frame.nx]
											t0 *= t1
											idx += t0
											t0 = mem64[stack + frame.ix]
											idx += t0

											t0 = idx
											t0 <<= 3
											a1 = mem64[stack + frame.vals_p]
											mem64[a1 + t0] = r0
											t0 = idx
											t0 <<= 2
											a1 = mem64[stack + frame.vids_p]
											movi @t1, 0xFFFFFFFF
											mem32[a1 + t0] = t1:32

											t0 = mem64[stack + frame.ix]
											t0 += 1
											mem64[stack + frame.ix] = t0
											t1 = mem64[stack + frame.nx]
										end
										t0 = mem64[stack + frame.iy]
										t0 += 1
										mem64[stack + frame.iy] = t0
										t1 = mem64[stack + frame.nx]
									end
									t0 = mem64[stack + frame.iz]
									t0 += 1
									mem64[stack + frame.iz] = t0
									t1 = mem64[stack + frame.nx]
								end

								// Enforce Q3 manifold sign mask
								a0 = mem64[stack + frame.vals_p]
								addr_stack @a1, frame.dims
								invoke sdf.enforce_manifold_q3

								a0 = mp
								a1 = 256
								a2 = 512
								invoke em.init
								if r0 ~= abi0.REGI_OK then
									mem64[stack + frame.status] = r0
									t0 = 2
									mem64[stack + frame.ekind] = t0
								else
									// Emit Surface Nets vertex for each sign-change cell
									t0 = 0
									mem64[stack + frame.iz] = t0
									t1 = mem64[stack + frame.nx]
									t1 -= 1
									while t0 <u t1 do
										t0 = 0
										mem64[stack + frame.iy] = t0
										t1 = mem64[stack + frame.nx]
										t1 -= 1
										while t0 <u t1 do
											t0 = 0
											mem64[stack + frame.ix] = t0
											t1 = mem64[stack + frame.nx]
											t1 -= 1
											while t0 <u t1 do
												idx = mem64[stack + frame.iz]
												idx *= plane_s
												a0 = mem64[stack + frame.iy]
												a3 = mem64[stack + frame.nx]
												a0 *= a3
												idx += a0
												a0 = mem64[stack + frame.ix]
												idx += a0

												a1 = mem64[stack + frame.vals_p]
												a2 = 0
												// 8 corners
												a0 = idx
												a0 <<= 3
												t0 = mem64[a1 + a0]
												t0 >>= 63
												a2 += t0
												a0 = idx
												a0 += 1
												a0 <<= 3
												t0 = mem64[a1 + a0]
												t0 >>= 63
												a2 += t0
												a0 = idx
												a0 += a3
												a0 <<= 3
												t0 = mem64[a1 + a0]
												t0 >>= 63
												a2 += t0
												a0 = idx
												a0 += a3
												a0 += 1
												a0 <<= 3
												t0 = mem64[a1 + a0]
												t0 >>= 63
												a2 += t0
												a0 = idx
												a0 += plane_s
												a0 <<= 3
												t0 = mem64[a1 + a0]
												t0 >>= 63
												a2 += t0
												a0 = idx
												a0 += plane_s
												a0 += 1
												a0 <<= 3
												t0 = mem64[a1 + a0]
												t0 >>= 63
												a2 += t0
												a0 = idx
												a0 += plane_s
												a0 += a3
												a0 <<= 3
												t0 = mem64[a1 + a0]
												t0 >>= 63
												a2 += t0
												a0 = idx
												a0 += plane_s
												a0 += a3
												a0 += 1
												a0 <<= 3
												t0 = mem64[a1 + a0]
												t0 >>= 63
												a2 += t0

												if a2 >u 0 then
													if a2 <u 8 then
														// World coord = (i - 0.5) * dx - 0.5
														a0 = mem64[stack + frame.ix]
														invoke fm.from_i64
														a0 := r0
														movi @a1, fm.F64_HALF
														invoke fm.sub
														a0 := r0
														a1 = mem64[stack + frame.dx]
														invoke fm.mul
														a0 := r0
														movi @a1, fm.F64_HALF
														invoke fm.sub
														mem64[stack + frame.wx] = r0

														a0 = mem64[stack + frame.iy]
														invoke fm.from_i64
														a0 := r0
														movi @a1, fm.F64_HALF
														invoke fm.sub
														a0 := r0
														a1 = mem64[stack + frame.dx]
														invoke fm.mul
														a0 := r0
														movi @a1, fm.F64_HALF
														invoke fm.sub
														mem64[stack + frame.wy] = r0

														a0 = mem64[stack + frame.iz]
														invoke fm.from_i64
														a0 := r0
														movi @a1, fm.F64_HALF
														invoke fm.sub
														a0 := r0
														a1 = mem64[stack + frame.dx]
														invoke fm.mul
														a0 := r0
														movi @a1, fm.F64_HALF
														invoke fm.sub
														a3 = r0

														a0 = mp
														a1 = mem64[stack + frame.wx]
														a2 = mem64[stack + frame.wy]
														invoke em.add_vertex
														a1 = r0
														a0 = mem64[stack + frame.vids_p]
														t0 = idx
														t0 <<= 2
														mem32[a0 + t0] = a1:32
													end
												end

												t0 = mem64[stack + frame.ix]
												t0 += 1
												mem64[stack + frame.ix] = t0
												t1 = mem64[stack + frame.nx]
												t1 -= 1
											end
											t0 = mem64[stack + frame.iy]
											t0 += 1
											mem64[stack + frame.iy] = t0
											t1 = mem64[stack + frame.nx]
											t1 -= 1
										end
										t0 = mem64[stack + frame.iz]
										t0 += 1
										mem64[stack + frame.iz] = t0
										t1 = mem64[stack + frame.nx]
										t1 -= 1
									end

									a0 = mem64[stack + frame.vals_p]
									a1 = mem64[stack + frame.vids_p]
									addr_stack @a2, frame.dims
									a3 = mp
									a4 = abi0.FaceTag.SIDE
									invoke sdf.build_dual_quads
									if r0 ~= abi0.REGI_OK then
										mem64[stack + frame.status] = r0
										t0 = 2
										mem64[stack + frame.ekind] = t0
									else
										t0 = mem32[mp + abi0.EditMesh.tri_count]
										if t0 == 0 then
											a0 = mp
											invoke em.free
											t0 = abi0.REGI_ERR_INVAL
											mem64[stack + frame.status] = t0
											t0 = 2
											mem64[stack + frame.ekind] = t0
										end
									end
								end

								a0 = mem64[stack + frame.vals_p]
								a1 = mem64[stack + frame.grid_sz]
								invoke vm.free
							end
						end
						addr_stack @a0, frame.tree
						invoke bt.destroy
					end
					addr_stack @a0, frame.fg
					invoke fvol.destroy_dynamic
				end
			end

			r0 = mem64[stack + frame.status]
			r1 = mem64[stack + frame.ekind]
		end
		ret
	end

// _eval_rigid_sim_op(arg0=*EditMesh mp, arg1=steps, arg2=vx, arg3=vy, arg4=vz, arg5=dt) -> ret0=REGI_OK|err
// Simulates 6-DOF rotating rigid body collision against z=0 floor plane via phys.step_sdf_ccd_6dof
// and applies the resulting rigid translation + unit quaternion rotation to every vertex of mp.
align 4
_eval_rigid_sim_op:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(inv: u8[96], rb6: u8[192], df: u8[96], fop: u8[64], c0: u8[24], vel: u8[24], vl: u8[24], vr: u8[24], rad: u64, dt_v: u64, vcnt: u64), align 16
			let mp @ abi.s0, steps @ abi.s1, idx @ abi.s2, off @ abi.s3
			mp = a0
			steps = a1
			addr_stack @t0, frame.vel
			mem64[t0 + 0] = a2
			mem64[t0 + 8] = a3
			mem64[t0 + 16] = a4
			mem64[stack + frame.dt_v] = a5

			// Compute bounding center c0 and bounding radius = max(hx, hy, hz)
			a0 = mp
			addr_stack @a1, frame.inv
			invoke cad_ops.fast_compute_invariants

			// cx, hx
			addr_stack @t0, frame.inv
			a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
			a1 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
			invoke fm.add
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			addr_stack @t0, frame.c0
			mem64[t0 + 0] = r0
			addr_stack @t0, frame.inv
			a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_x]
			a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_x]
			invoke fm.sub
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			mem64[stack + frame.rad] = r0

			// cy, hy
			addr_stack @t0, frame.inv
			a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
			a1 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
			invoke fm.add
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			addr_stack @t0, frame.c0
			mem64[t0 + 8] = r0
			addr_stack @t0, frame.inv
			a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_y]
			a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_y]
			invoke fm.sub
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.rad]
			invoke fm.max
			mem64[stack + frame.rad] = r0

			// cz, hz
			addr_stack @t0, frame.inv
			a0 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
			a1 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
			invoke fm.add
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			addr_stack @t0, frame.c0
			mem64[t0 + 16] = r0
			addr_stack @t0, frame.inv
			a0 = mem64[t0 + abi0.MeshInvariants.bbox_max_z]
			a1 = mem64[t0 + abi0.MeshInvariants.bbox_min_z]
			invoke fm.sub
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.mul
			a0 := r0
			a1 = mem64[stack + frame.rad]
			invoke fm.max
			a0 := r0
			movi @a1, F64_0P01
			invoke fm.max
			mem64[stack + frame.rad] = r0

			// Initialize RigidBody6D
			addr_stack @a0, frame.rb6
			addr_stack @a1, frame.c0
			addr_stack @a2, frame.vel
			a3 = mem64[stack + frame.rad]
			movi @a4, phys.RB_F64_ONE
			invoke phys.init_6dof
			addr_stack @a0, frame.rb6
			movi @t0, F64_0P6
			mem64[a0 + phys.RigidBody6D.restitution] = t0
			movi @t0, fm.F64_HALF
			mem64[a0 + phys.RigidBody6D.friction] = t0

			// Build floor plane z = 0 DistanceField (PRIM_PLANE n=(0,0,1), d=0)
			addr_stack @a0, frame.df
			a1 = tv.DistanceField.SIZE
			invoke mem.zero
			addr_stack @a0, frame.fop
			a1 = tv.FieldOp.SIZE
			invoke mem.zero
			addr_stack @a0, frame.fop
			t0 = tv.FieldOpKind.PRIM_PLANE
			mem16[a0 + tv.FieldOp.opcode] = t0
			movi @t0, 0x3F800000                    // nz = 1.0f
			mem32[a0 + tv.FieldOp.p + 8] = t0:32
			addr_stack @a1, frame.df
			mem64[a1 + tv.DistanceField.op_tape_ptr] = a0
			t0 = 1
			mem32[a1 + tv.DistanceField.op_count] = t0:32
			movi @t0, 0x3F800000
			mem32[a1 + tv.DistanceField.lipschitz_global] = t0:32
			t0 = tv.DF_FLAG_ANALYTIC
			mem32[a1 + tv.DistanceField.flags] = t0:32

			// Step 6-DOF CCD physics
			idx = 0
			while idx <u steps do
				addr_stack @a0, frame.rb6
				addr_stack @a1, frame.df
				a2 = mem64[stack + frame.dt_v]
				movi @a3, F64_GRAVZ
				invoke phys.step_sdf_ccd_6dof
				idx += 1
			end

			// Transform every vertex: p' = rotate(rb6.q, p - c0) + rb6.p
			t0 = mem32[mp + abi0.EditMesh.vert_count]
			mem64[stack + frame.vcnt] = t0
			idx = 0
			while idx <u t0 do
				off = idx
				off <<= 3
				a2 = mem64[mp + abi0.EditMesh.verts_x]
				a0 = mem64[a2 + off]
				addr_stack @t1, frame.c0
				a1 = mem64[t1 + 0]
				invoke fm.sub
				addr_stack @t1, frame.vl
				mem64[t1 + 0] = r0

				a2 = mem64[mp + abi0.EditMesh.verts_y]
				a0 = mem64[a2 + off]
				addr_stack @t1, frame.c0
				a1 = mem64[t1 + 8]
				invoke fm.sub
				addr_stack @t1, frame.vl
				mem64[t1 + 8] = r0

				a2 = mem64[mp + abi0.EditMesh.verts_z]
				a0 = mem64[a2 + off]
				addr_stack @t1, frame.c0
				a1 = mem64[t1 + 16]
				invoke fm.sub
				addr_stack @t1, frame.vl
				mem64[t1 + 16] = r0

				addr_stack @a0, frame.rb6
				a0 += phys.RigidBody6D.qx
				addr_stack @a1, frame.vl
				addr_stack @a2, frame.vr
				invoke rig.quat_rotate_vec3

				addr_stack @t1, frame.vr
				a0 = mem64[t1 + 0]
				addr_stack @t1, frame.rb6
				a1 = mem64[t1 + phys.RigidBody6D.px]
				invoke fm.add
				a2 = mem64[mp + abi0.EditMesh.verts_x]
				mem64[a2 + off] = r0

				addr_stack @t1, frame.vr
				a0 = mem64[t1 + 8]
				addr_stack @t1, frame.rb6
				a1 = mem64[t1 + phys.RigidBody6D.py]
				invoke fm.add
				a2 = mem64[mp + abi0.EditMesh.verts_y]
				mem64[a2 + off] = r0

				addr_stack @t1, frame.vr
				a0 = mem64[t1 + 16]
				addr_stack @t1, frame.rb6
				a1 = mem64[t1 + phys.RigidBody6D.pz]
				invoke fm.add
				a2 = mem64[mp + abi0.EditMesh.verts_z]
				mem64[a2 + off] = r0

				idx += 1
				t0 = mem64[stack + frame.vcnt]
			end

			r0 = abi0.REGI_OK
		end
		ret
	end

// _eval_rig_pose_op(arg0=*EvalSession, arg1=*EditMesh mp, arg2=frame_f64) -> ret0=REGI_OK|err
// Evaluates persistent meta.keys via anim.fcurve_eval at frame_f64 across meta.bones, runs FK,
// auto-weights & Dual-Quaternion skins mp!
align 4
_eval_rig_pose_op:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(rest_m: u8[96], fc: u8[48], kidx: u32[32], ang: u64[3], frame_v: u64, bcnt: u64, kcnt: u64, kf_p: u64, sv_p: u64, sv_sz: u64, ch: u64, n_k: u64, status: i64), align 16
			let meta @ abi.s0, mp @ abi.s1, b_i @ abi.s2, k_i @ abi.s3, j_i @ abi.s4
			mp = a1
			mem64[stack + frame.frame_v] = a2
			t0 = abi0.REGI_OK
			mem64[stack + frame.status] = t0

			invoke get_scene_meta
			meta = r0
			if meta == 0 then
				t0 = abi0.REGI_ERR_INVAL
				mem64[stack + frame.status] = t0
			else
				t0 = mem32[meta + EvalSceneMeta.bone_count]
				mem64[stack + frame.bcnt] = t0
				t1 = mem32[meta + EvalSceneMeta.key_count]
				mem64[stack + frame.kcnt] = t1
				if t0 == 0 then
					t0 = abi0.REGI_ERR_INVAL
					mem64[stack + frame.status] = t0
				else
					// Allocate 4096 B scratch for up to 32 anim.Keyframes (32 * 64 = 2048 B)
					movi @a0, 4096
					invoke vm.alloc_rw
					if r0 == 0 then
						t0 = abi0.REGI_ERR_OOM
						mem64[stack + frame.status] = t0
					else
						mem64[stack + frame.kf_p] = r0

						// For each bone, evaluate anim.fcurve_eval across its keys if any exist
						b_i = 0
						t0 = mem64[stack + frame.bcnt]
						while b_i <u t0 do
							t1 = 0
							mem64[stack + frame.n_k] = t1
							k_i = 0
							a3 = mem64[stack + frame.kcnt]
							while k_i <u a3 do
								a0 = k_i
								a0 <<= 5
								a0 += meta
								movi @t0, EvalSceneMeta.keys
								a0 += t0
								a1 = mem32[a0 + EvalRigKey.bone_idx]
								if a1 == b_i then
									// Insertion-sort k_i into kidx[0..n_k] by key.frame ascending
									a2 = mem32[a0 + EvalRigKey.frame]
									j_i = mem64[stack + frame.n_k]
									while j_i >u 0 do
										t0 = j_i
										t0 -= 1
										t0 <<= 2
										addr_stack @t1, frame.kidx
										t0 = mem32[t1 + t0]
										t0 <<= 5
										t0 += meta
										movi @a1, EvalSceneMeta.keys
										t0 += a1
										t0 = mem32[t0 + EvalRigKey.frame]
										if t0 <=u a2 then
											break
										end
										// shift kidx[j_i - 1] -> kidx[j_i]
										t0 = j_i
										t0 -= 1
										t0 <<= 2
										t0 = mem32[t1 + t0]
										a1 = j_i
										a1 <<= 2
										mem32[t1 + a1] = t0:32
										j_i -= 1
									end
									addr_stack @t1, frame.kidx
									a1 = j_i
									a1 <<= 2
									mem32[t1 + a1] = k_i:32
									t0 = mem64[stack + frame.n_k]
									t0 += 1
									mem64[stack + frame.n_k] = t0
								end
								k_i += 1
								a3 = mem64[stack + frame.kcnt]
							end

							t1 = mem64[stack + frame.n_k]
							if t1 >u 0 then
								// Evaluate rx (ch=0), ry (ch=1), rz (ch=2) via anim.fcurve_eval!
								t0 = 0
								mem64[stack + frame.ch] = t0
								while t0 <u 3 do
									k_i = 0
									t1 = mem64[stack + frame.n_k]
									while k_i <u t1 do
										addr_stack @a0, frame.kidx
										a1 = k_i
										a1 <<= 2
										a1 = mem32[a0 + a1]
										a1 <<= 5
										a1 += meta
										movi @t0, EvalSceneMeta.keys
										a1 += t0
										j_i = a1                // *EvalRigKey

										a0 = k_i
										a0 <<= 6                // * 64 B anim.Keyframe
										t0 = mem64[stack + frame.kf_p]
										a0 += t0
										a1 = anim.Keyframe.SIZE
										invoke mem.zero

										a0 = mem32[j_i + EvalRigKey.frame]
										invoke fm.from_i64
										a2 = k_i
										a2 <<= 6
										t0 = mem64[stack + frame.kf_p]
										a2 += t0
										mem64[a2 + anim.Keyframe.frame] = r0

										t0 = mem64[stack + frame.ch]
										if t0 == 0 then
											t1 = mem64[j_i + EvalRigKey.rx_rad]
										elseif t0 == 1 then
											t1 = mem64[j_i + EvalRigKey.ry_rad]
										else
											t1 = mem64[j_i + EvalRigKey.rz_rad]
										end
										mem64[a2 + anim.Keyframe.value] = t1
										t1 = anim.Interp.LINEAR
										mem16[a2 + anim.Keyframe.interp] = t1
										t1 = anim.Ease.AUTO
										mem16[a2 + anim.Keyframe.easing] = t1

										k_i += 1
										t1 = mem64[stack + frame.n_k]
									end

									addr_stack @a0, frame.fc
									a1 = anim.FCurve.SIZE
									invoke mem.zero
									addr_stack @a0, frame.fc
									t0 = mem64[stack + frame.kf_p]
									mem64[a0 + anim.FCurve.keys_ptr] = t0
									t0 = mem64[stack + frame.n_k]
									mem32[a0 + anim.FCurve.key_count] = t0:32
									t0 = anim.EXTRAP_CONSTANT
									mem32[a0 + anim.FCurve.extrap] = t0:32
									a1 = mem64[stack + frame.frame_v]
									invoke anim.fcurve_eval

									t0 = mem64[stack + frame.ch]
									t1 = t0
									t1 <<= 3
									addr_stack @a1, frame.ang
									mem64[a1 + t1] = r0
									t0 += 1
									mem64[stack + frame.ch] = t0
								end

								// Write interpolated quaternion into meta.bones[b_i].pose_rot
								a3 = b_i
								t1 = rig.Bone.SIZE
								a3 *= t1
								a3 += meta
								a3 += EvalSceneMeta.bones
								a3 += rig.Bone.pose_rot
								a0 = mem64[stack + frame.ang + 0]
								a1 = mem64[stack + frame.ang + 8]
								a2 = mem64[stack + frame.ang + 16]
								invoke _euler_xyz_to_quat
							end

							b_i += 1
							t0 = mem64[stack + frame.bcnt]
						end

						a0 = mem64[stack + frame.kf_p]
						movi @a1, 4096
						invoke vm.free

						// Evaluate FK across persistent bones & DQ-skin mp
						a0 = meta
						a0 += EvalSceneMeta.bones
						a1 = mem64[stack + frame.bcnt]
						invoke rig.armature_eval_fk

						addr_stack @a0, frame.rest_m
						a1 = mp
						invoke em.clone
						if r0 ~= abi0.REGI_OK then
							mem64[stack + frame.status] = r0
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
							invoke vm.alloc_rw
							if r0 == 0 then
								addr_stack @a0, frame.rest_m
								invoke em.free
								t0 = abi0.REGI_ERR_OOM
								mem64[stack + frame.status] = t0
							else
								mem64[stack + frame.sv_p] = r0
								a3 = r0
								addr_stack @a0, frame.rest_m
								a1 = meta
								a1 += EvalSceneMeta.bones
								a2 = mem64[stack + frame.bcnt]
								invoke rig.skin_auto_weights

								addr_stack @a0, frame.rest_m
								a1 = mp
								a2 = meta
								a2 += EvalSceneMeta.bones
								a3 = mem64[stack + frame.sv_p]
								a4 = rig.SKIN_MODE_DQ
								invoke rig.skin_deform_mesh

								a0 = mem64[stack + frame.sv_p]
								a1 = mem64[stack + frame.sv_sz]
								invoke vm.free
								addr_stack @a0, frame.rest_m
								invoke em.free
							end
						end
					end
				end
			end

			r0 = mem64[stack + frame.status]
		end
		ret
	end

// _eval_try_w9_op(arg0=*EvalSession, arg1=*StoreTx, arg2=*EvalCur, arg3=*EditMesh mp, arg4=kw_p, arg5=kw_l) -> ret0=0 OK | 1 unknown | err (<0)
// Handles Track 9B pipeline ops (after '(' consumed, before ')'):
//   cloth_drape(pin_z, sph_r [, wind_x, steps])
//   geo_field(axis_str, amp, freq)
//   scatter(inst_id, count [, seed])
//   draw_fx("wave"|"swirl"|"flip"|"pixelate"|"rim"|"shadow"|"colorize"|"blur"|"glow", p0 [, p1])
//   rigid_sim(steps [, vx, vy, vz, dt])
//   rig.pose([frame])
align 4
_eval_try_w9_op:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(tmp_mesh: u8[96], kw_p: u64, kw_l: u64, str_p: u64, str_l: u64, v0: u64, v1: u64, v2: u64, v3: u64, v4: u64, i0: i64, i1: i64, grp: u64), align 16
			let sess @ abi.s0, tx @ abi.s1, curp @ abi.s2, mp @ abi.s3, matched @ abi.s4
			sess = a0
			tx = a1
			curp = a2
			mp = a3
			mem64[stack + frame.kw_p] = a4
			mem64[stack + frame.kw_l] = a5
			matched = 1

			// 1. cloth_drape(pin_z, sph_r [, wind_x [, steps]])
			a0 = mem64[stack + frame.kw_p]
			a1 = mem64[stack + frame.kw_l]
			addr @a2, s_kw_cloth_drape
			a3 = 11
			invoke _span_eq_lit
			if r0 ~= 0 then
				a0 = sess
				a1 = curp
				invoke _eval_expr_len
				if r1 ~= 0 then
					matched = r1
				else
					mem64[stack + frame.v0] = r0
					a0 = curp
					a1 = ','
					invoke _cur_consume_char
					if r0 == 0 then
						matched = abi0.REGI_ERR_PARSE
					else
						a0 = sess
						a1 = curp
						invoke _eval_expr_len
						if r1 ~= 0 then
							matched = r1
						else
							mem64[stack + frame.v1] = r0
							t0 = 0
							mem64[stack + frame.v2] = t0    // wind_x = 0.0
							t0 = 20
							mem64[stack + frame.i0] = t0    // steps = 20
							matched = 0
							a0 = curp
							a1 = ','
							invoke _cur_consume_char
							if r0 ~= 0 then
								a0 = sess
								a1 = curp
								invoke _eval_expr_dimless
								if r1 ~= 0 then
									matched = r1
								else
									mem64[stack + frame.v2] = r0
									a0 = curp
									a1 = ','
									invoke _cur_consume_char
									if r0 ~= 0 then
										a0 = sess
										a1 = curp
										invoke _eval_expr_dimless
										if r1 ~= 0 then
											matched = r1
										else
											a0 := r0
											invoke fm.to_i64_trunc
											if r0 <s 1 then
												matched = abi0.REGI_ERR_INVAL
											elseif r0 >s 500 then
												matched = abi0.REGI_ERR_INVAL
											else
												mem64[stack + frame.i0] = r0
											end
										end
									end
								end
							end
							if matched == 0 then
								a0 = mp
								a1 = mem64[stack + frame.v0]
								a2 = mem64[stack + frame.v1]
								a3 = mem64[stack + frame.v2]
								a4 = mem64[stack + frame.i0]
								invoke cloth.drape_mesh
								matched = r0
							end
						end
					end
				end
			else
				// 2. geo_field(axis_str, amp, freq)
				a0 = mem64[stack + frame.kw_p]
				a1 = mem64[stack + frame.kw_l]
				addr @a2, s_kw_geo_field
				a3 = 9
				invoke _span_eq_lit
				if r0 ~= 0 then
					a0 = curp
					invoke _cur_scan_str
					if r0 == 0 then
						matched = abi0.REGI_ERR_PARSE
					else
						mem64[stack + frame.str_p] = r0
						mem64[stack + frame.str_l] = r1
						if r1 == 1 then
							t0 = mem8[r0]
							if t0 == 'x' then
								t1 = 0
							elseif t0 == 'y' then
								t1 = 1
							elseif t0 == 'z' then
								t1 = 2
							else
								t1 = 99
							end
						else
							a0 := r0
							a1 := r1
							addr @a2, s_kw_normal
							a3 = 6
							invoke _span_eq_lit
							if r0 ~= 0 then
								t1 = 3
							else
								t1 = 99
							end
						end
						if t1 == 99 then
							matched = abi0.REGI_ERR_INVAL
						else
							mem64[stack + frame.i0] = t1
							a0 = curp
							a1 = ','
							invoke _cur_consume_char
							if r0 == 0 then
								matched = abi0.REGI_ERR_PARSE
							else
								a0 = sess
								a1 = curp
								invoke _eval_expr_len
								if r1 ~= 0 then
									matched = r1
								else
									mem64[stack + frame.v0] = r0    // amp
									a0 = curp
									a1 = ','
									invoke _cur_consume_char
									if r0 == 0 then
										matched = abi0.REGI_ERR_PARSE
									else
										a0 = sess
										a1 = curp
										invoke _eval_expr_dimless
										if r1 ~= 0 then
											matched = r1
										else
											mem64[stack + frame.v1] = r0    // freq
											movi @a0, 8192
											invoke vm.alloc_rw
											if r0 == 0 then
												matched = abi0.REGI_ERR_OOM
											else
												mem64[stack + frame.grp] = r0
												// Build NodeGraph: INPUT(0 or 3) -> MUL(freq) -> SIN -> MUL(amp) -> OUTPUT
												a0 := r0
												a1 = ng.Domain.GEO
												invoke ng.init
												// Node 0: INPUT (p0 = 3 for normal, else 0)
												a0 = mem64[stack + frame.grp]
												a1 = ng.NodeOp.INPUT
												a2 = 0
												t0 = mem64[stack + frame.i0]
												if t0 == 3 then
													a2 = 3
												end
												a3 = 0
												invoke ng.add_node
												// Node 1: CONST freq
												a0 = mem64[stack + frame.grp]
												a1 = ng.NodeOp.CONST
												a2 = mem64[stack + frame.v1]
												a3 = 0
												invoke ng.add_node
												// Node 2: MUL(0, 1)
												a0 = mem64[stack + frame.grp]
												a1 = ng.NodeOp.MUL
												a2 = 0
												a3 = 0
												invoke ng.add_node
												// Node 3: SIN(2)
												a0 = mem64[stack + frame.grp]
												a1 = ng.NodeOp.SIN
												a2 = 0
												a3 = 0
												invoke ng.add_node
												// Node 4: CONST amp
												a0 = mem64[stack + frame.grp]
												a1 = ng.NodeOp.CONST
												a2 = mem64[stack + frame.v0]
												a3 = 0
												invoke ng.add_node
												// Node 5: MUL(3, 4)
												a0 = mem64[stack + frame.grp]
												a1 = ng.NodeOp.MUL
												a2 = 0
												a3 = 0
												invoke ng.add_node
												// Node 6: OUTPUT(5)
												a0 = mem64[stack + frame.grp]
												a1 = ng.NodeOp.OUTPUT
												a2 = 0
												a3 = 0
												invoke ng.add_node

												a0 = mem64[stack + frame.grp]
												a1 = 0
												a2 = 2
												a3 = 0
												invoke ng.link
												a0 = mem64[stack + frame.grp]
												a1 = 1
												a2 = 2
												a3 = 1
												invoke ng.link
												a0 = mem64[stack + frame.grp]
												a1 = 2
												a2 = 3
												a3 = 0
												invoke ng.link
												a0 = mem64[stack + frame.grp]
												a1 = 3
												a2 = 5
												a3 = 0
												invoke ng.link
												a0 = mem64[stack + frame.grp]
												a1 = 4
												a2 = 5
												a3 = 1
												invoke ng.link
												a0 = mem64[stack + frame.grp]
												a1 = 5
												a2 = 6
												a3 = 0
												invoke ng.link

												a0 = mem64[stack + frame.grp]
												a1 = mp
												a2 = mem64[stack + frame.i0]
												invoke ng.eval_mesh_field
												matched = r0

												a0 = mem64[stack + frame.grp]
												movi @a1, 8192
												invoke vm.free
											end
										end
									end
								end
							end
						end
					end
				else
					// 3. scatter(inst_id, count [, seed])
					a0 = mem64[stack + frame.kw_p]
					a1 = mem64[stack + frame.kw_l]
					addr @a2, s_kw_scatter
					a3 = 7
					invoke _span_eq_lit
					if r0 ~= 0 then
						a0 = curp
						invoke _cur_skip_ws
						a0 = curp
						invoke _cur_scan_ident
						if r1 == 0 then
							matched = abi0.REGI_ERR_PARSE
						else
							mem64[stack + frame.str_p] = r0
							mem64[stack + frame.str_l] = r1
							a0 = curp
							a1 = ','
							invoke _cur_consume_char
							if r0 == 0 then
								matched = abi0.REGI_ERR_PARSE
							else
								a0 = sess
								a1 = curp
								invoke _eval_expr_dimless
								if r1 ~= 0 then
									matched = r1
								else
									a0 := r0
									invoke fm.to_i64_trunc
									mem64[stack + frame.i0] = r0    // count
									t0 = 1
									mem64[stack + frame.i1] = t0    // default seed = 1
									matched = 0
									a0 = curp
									a1 = ','
									invoke _cur_consume_char
									if r0 ~= 0 then
										a0 = sess
										a1 = curp
										invoke _eval_expr_dimless
										if r1 ~= 0 then
											matched = r1
										else
											a0 := r0
											invoke fm.to_i64_trunc
											mem64[stack + frame.i1] = r0
										end
									end
									if matched == 0 then
										t0 = mem64[stack + frame.i0]
										movi @t1, 10000
										if t0 <s 1 then
											matched = abi0.REGI_ERR_INVAL
										elseif t0 >s t1 then
											matched = abi0.REGI_ERR_INVAL
										else
											a0 = sess
											a1 = tx
											a2 = mem64[stack + frame.str_p]
											a3 = mem64[stack + frame.str_l]
											invoke _eval_find_mesh
											if r0 == 0 then
												matched = abi0.REGI_ERR_INVAL
											else
												a1 = r0
												a0 = mp
												a2 = mem64[stack + frame.i0]
												a3 = mem64[stack + frame.i1]
												addr_stack @a4, frame.tmp_mesh
												invoke ng.geo_scatter_instances
												matched = r0
												if matched == abi0.REGI_OK then
													// Free previous owned, unshared, uncommitted MeshExtra before overwriting mp
													t0 = mem32[mp + abi0.EditMesh.flags]
													t1 = t0
													t1 &= abi0.MESH_FLAG_HAS_EXTRA
													if t1 ~= 0 then
														t1 = t0
														t1 &= (abi0.MESH_FLAG_BORROWED_EXTRA | abi0.MESH_FLAG_COMMITTED)
														if t1 == 0 then
															a3 = mem64[mp + abi0.EditMesh.name_off]
															if a3 ~= 0 then
																t1 = mem32[sess + EvalSession.alloc_count]
																a0 = mem64[sess + EvalSession.alloc_ptr]
																if a0 ~= 0 then
																	t0 = 0
																	while t0 <u t1 do
																		a1 = t0
																		a1 <<= 3
																		a1 = mem64[a0 + a1]
																		if a1 ~= 0 then
																			if a1 ~= mp then
																				a2 = mem32[a1 + abi0.EditMesh.flags]
																				a2 &= abi0.MESH_FLAG_HAS_EXTRA
																				if a2 ~= 0 then
																					a2 = mem64[a1 + abi0.EditMesh.name_off]
																					if a2 == a3 then
																						a3 = 0
																						break
																					end
																				end
																			end
																		end
																		t0 += 1
																	end
																end
																if a3 ~= 0 then
																	a0 = a3
																	invoke _eval_free_extra
																end
															end
														end
													end

													a0 = mp
													invoke em.free
													a0 = mp
													addr_stack @a1, frame.tmp_mesh
													a2 = abi0.EditMesh.SIZE
													invoke mem.copy
												end
											end
										end
									end
								end
							end
						end
					else
						// 4. draw_fx("wave"|"swirl"|"flip"|"pixelate"|"rim"|"shadow"|"colorize"|"blur"|"glow", p0 [, p1])
						a0 = mem64[stack + frame.kw_p]
						a1 = mem64[stack + frame.kw_l]
						addr @a2, s_kw_draw_fx
						a3 = 7
						invoke _span_eq_lit
						if r0 ~= 0 then
							a0 = curp
							invoke _cur_scan_str
							if r0 == 0 then
								matched = abi0.REGI_ERR_PARSE
							else
								mem64[stack + frame.str_p] = r0
								mem64[stack + frame.str_l] = r1
								a0 = mem64[stack + frame.str_p]
								a1 = mem64[stack + frame.str_l]
								addr @a2, s_kw_blur
								a3 = 4
								invoke _span_eq_lit
								if r0 ~= 0 then
									t1 = drw.FxKind.BLUR
								else
									a0 = mem64[stack + frame.str_p]
									a1 = mem64[stack + frame.str_l]
									addr @a2, s_kw_colorize
									a3 = 8
									invoke _span_eq_lit
									if r0 ~= 0 then
										t1 = drw.FxKind.COLORIZE
									else
										a0 = mem64[stack + frame.str_p]
										a1 = mem64[stack + frame.str_l]
										addr @a2, s_kw_flip
										a3 = 4
										invoke _span_eq_lit
										if r0 ~= 0 then
											t1 = drw.FxKind.FLIP
										else
											a0 = mem64[stack + frame.str_p]
											a1 = mem64[stack + frame.str_l]
											addr @a2, s_kw_glow
											a3 = 4
											invoke _span_eq_lit
											if r0 ~= 0 then
												t1 = drw.FxKind.GLOW
											else
												a0 = mem64[stack + frame.str_p]
												a1 = mem64[stack + frame.str_l]
												addr @a2, s_kw_pixelate
												a3 = 8
												invoke _span_eq_lit
												if r0 ~= 0 then
													t1 = drw.FxKind.PIXELATE
												else
													a0 = mem64[stack + frame.str_p]
													a1 = mem64[stack + frame.str_l]
													addr @a2, s_kw_rim
													a3 = 3
													invoke _span_eq_lit
													if r0 ~= 0 then
														t1 = drw.FxKind.RIM
													else
														a0 = mem64[stack + frame.str_p]
														a1 = mem64[stack + frame.str_l]
														addr @a2, s_kw_shadow
														a3 = 6
														invoke _span_eq_lit
														if r0 ~= 0 then
															t1 = drw.FxKind.SHADOW
														else
															a0 = mem64[stack + frame.str_p]
															a1 = mem64[stack + frame.str_l]
															addr @a2, s_kw_swirl
															a3 = 5
															invoke _span_eq_lit
															if r0 ~= 0 then
																t1 = drw.FxKind.SWIRL
															else
																a0 = mem64[stack + frame.str_p]
																a1 = mem64[stack + frame.str_l]
																addr @a2, s_kw_wave
																a3 = 4
																invoke _span_eq_lit
																if r0 ~= 0 then
																	t1 = drw.FxKind.WAVE
																else
																	t1 = 0
																end
															end
														end
													end
												end
											end
										end
									end
								end
								if t1 == 0 then
									matched = abi0.REGI_ERR_UNSUP
								else
									mem64[stack + frame.i0] = t1
									a0 = curp
									a1 = ','
									invoke _cur_consume_char
									if r0 == 0 then
										matched = abi0.REGI_ERR_PARSE
									else
										a0 = sess
										a1 = curp
										invoke _eval_expr_dimless
										if r1 ~= 0 then
											matched = r1
										else
											mem64[stack + frame.v0] = r0
											t0 = 0
											mem64[stack + frame.v1] = t0
											matched = 0
											a0 = curp
											a1 = ','
											invoke _cur_consume_char
											if r0 ~= 0 then
												a0 = sess
												a1 = curp
												invoke _eval_expr_dimless
												if r1 ~= 0 then
													matched = r1
												else
													mem64[stack + frame.v1] = r0
												end
											end
											if matched == 0 then
												a0 = mp
												a1 = mem64[stack + frame.i0]
												a2 = mem64[stack + frame.v0]
												a3 = mem64[stack + frame.v1]
												invoke drw.apply_fx
												matched = r0
											end
										end
									end
								end
							end
						else
							// 5. rigid_sim(steps [, vx [, vy [, vz [, dt]]]])
							a0 = mem64[stack + frame.kw_p]
							a1 = mem64[stack + frame.kw_l]
							addr @a2, s_kw_rigid_sim
							a3 = 9
							invoke _span_eq_lit
							if r0 ~= 0 then
								a0 = sess
								a1 = curp
								invoke _eval_expr_dimless
								if r1 ~= 0 then
									matched = r1
								else
									a0 := r0
									invoke fm.to_i64_trunc
									mem64[stack + frame.i0] = r0
									t0 = 0
									mem64[stack + frame.v0] = t0
									mem64[stack + frame.v1] = t0
									mem64[stack + frame.v2] = t0
									movi @t0, F64_0P02
									mem64[stack + frame.v3] = t0
									matched = 0
									a0 = curp
									a1 = ','
									invoke _cur_consume_char
									if r0 ~= 0 then
										a0 = sess
										a1 = curp
										invoke _eval_expr_dimless
										if r1 ~= 0 then
											matched = r1
										else
											mem64[stack + frame.v0] = r0
											a0 = curp
											a1 = ','
											invoke _cur_consume_char
											if r0 ~= 0 then
												a0 = sess
												a1 = curp
												invoke _eval_expr_dimless
												if r1 ~= 0 then
													matched = r1
												else
													mem64[stack + frame.v1] = r0
													a0 = curp
													a1 = ','
													invoke _cur_consume_char
													if r0 ~= 0 then
														a0 = sess
														a1 = curp
														invoke _eval_expr_dimless
														if r1 ~= 0 then
															matched = r1
														else
															mem64[stack + frame.v2] = r0
															a0 = curp
															a1 = ','
															invoke _cur_consume_char
															if r0 ~= 0 then
																a0 = sess
																a1 = curp
																invoke _eval_expr_dimless
																if r1 ~= 0 then
																	matched = r1
																else
																	mem64[stack + frame.v3] = r0
																end
															end
														end
													end
												end
											end
										end
									end
									if matched == 0 then
										t0 = mem64[stack + frame.i0]
										if t0 <s 1 then
											matched = abi0.REGI_ERR_INVAL
										elseif t0 >s 500 then
											matched = abi0.REGI_ERR_INVAL
										else
											a0 = mem64[stack + frame.v3]
											a1 = 0
											invoke fm.cmp_gt
											if r0 == 0 then
												matched = abi0.REGI_ERR_INVAL
											else
												a0 = mp
												a1 = mem64[stack + frame.i0]
												a2 = mem64[stack + frame.v0]
												a3 = mem64[stack + frame.v1]
												a4 = mem64[stack + frame.v2]
												a5 = mem64[stack + frame.v3]
												invoke _eval_rigid_sim_op
												matched = r0
											end
										end
									end
								end
							else
								// 6. rig.pose([frame])
								a0 = mem64[stack + frame.kw_p]
								a1 = mem64[stack + frame.kw_l]
								addr @a2, s_kw_rig_pose
								a3 = 8
								invoke _span_eq_lit
								if r0 ~= 0 then
									t0 = 0
									mem64[stack + frame.v0] = t0    // default frame 0.0
									matched = 0
									a0 = curp
									invoke _cur_skip_ws
									t0 = mem64[curp + EvalCur.pos]
									t1 = mem64[curp + EvalCur.len]
									a1 = 0
									if t0 <u t1 then
										a0 = mem64[curp + EvalCur.src]
										a1 = mem8[a0 + t0]
									end
									if a1 ~= ')' then
										a0 = sess
										a1 = curp
										invoke _eval_expr_dimless
										if r1 ~= 0 then
											matched = r1
										else
											mem64[stack + frame.v0] = r0
										end
									end
									if matched == 0 then
										a0 = sess
										a1 = mp
										a2 = mem64[stack + frame.v0]
										invoke _eval_rig_pose_op
										matched = r0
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

// ---- Main Transactional Regigigas Script Evaluator ----

// eval_script(arg0=*EvalSession, arg1=*StoreTx, arg2=src_ptr, arg3=src_len, arg4=*ByteBuf out_bb) -> ret0=REGI_OK / error
align 4
run_script:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cur: u8[32], sub_cur: u8[32], spv: u8[24], ua: u8[80], inv_a: u8[96], tmp_rev: u8[128], h_geo: u8[16], h_mat: u8[16], mvals: u64[8], muks: u8[8], lhs_p: u64, lhs_l: u64, kw_p: u64, kw_l: u64, arg_v0: u64, arg_v1: u64, arg_cnt: u64, cur_mesh: u64, cur_intent: u64, status: i64, err_kind: u64, tmp_a: u64, tmp_b: u64, snap_unit_scale: u64, snap_var_count: u64, snap_vars_p: u64, snap_vars_sz: u64, snap_alloc_count: u64, snap_macro_cnt: u64, snap_macros_p: u64, snap_macros_sz: u64, snap_scene_p: u64, snap_scene_had: u64, mac_p: u64, var_uk: u64), align 16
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
			mem64[stack + frame.err_kind] = t0
			mem64[stack + frame.cur_mesh] = t0
			mem64[stack + frame.snap_vars_p] = t0
			mem64[stack + frame.snap_vars_sz] = t0
			mem64[stack + frame.snap_macro_cnt] = t0
			mem64[stack + frame.snap_macros_p] = t0
			mem64[stack + frame.snap_macros_sz] = t0
			mem64[stack + frame.snap_scene_p] = t0
			mem64[stack + frame.snap_scene_had] = t0
			a0 = sess
			invoke get_scene_meta
			if r0 ~= 0 then
				t0 = 1
				mem64[stack + frame.snap_scene_had] = t0
				mem64[stack + frame.tmp_a] = r0
				movi @a0, EVAL_SCENE_META_SZ
				invoke vm.alloc_rw
				if r0 == 0 then
					t0 = abi0.REGI_ERR_OOM
					mem64[stack + frame.status] = t0
				else
					mem64[stack + frame.snap_scene_p] = r0
					a0 := r0
					a1 = mem64[stack + frame.tmp_a]
					movi @a2, EvalSceneMeta.SIZE
					invoke mem.copy
				end
			end
			t0 = mem64[sess + EvalSession.macros_ptr]
			if t0 ~= 0 then
				t1 = mem64[t0 + EvalMacroTable.count]
				mem64[stack + frame.snap_macro_cnt] = t1
				if t1 >u 0 then
					a2 = t1
					a1 = EvalMacro.SIZE
					a2 *= a1
					a0 = a2
					a0 += 4095
					movi @t1, 0xFFFFFFFFFFFFF000
					a0 &= t1
					mem64[stack + frame.snap_macros_sz] = a0
					invoke vm.alloc_rw
					if r0 == 0 then
						t0 = abi0.REGI_ERR_OOM
						mem64[stack + frame.status] = t0
					else
						mem64[stack + frame.snap_macros_p] = r0
						a0 := r0
						t0 = mem64[sess + EvalSession.macros_ptr]
						a1 = mem64[t0 + EvalMacroTable.entries_ptr]
						a2 = mem64[stack + frame.snap_macro_cnt]
						t1 = EvalMacro.SIZE
						a2 *= t1
						invoke mem.copy
					end
				end
			end

			// Snapshot unit_scale, let variables (separate dynamic mmap so session_snapshot stays intact!), and alloc_count
			t0 = mem64[sess + EvalSession.unit_scale]
			mem64[stack + frame.snap_unit_scale] = t0
			t0 = mem32[sess + EvalSession.var_count]
			mem64[stack + frame.snap_var_count] = t0
			if t0 >u 0 then
				a2 = t0
				a2 <<= 5
				a1 = t0
				a1 <<= 4
				a2 += a1                        // snap_var_count * 48
				a0 = a2
				a0 += 4095
				movi @t1, 0xFFFFFFFFFFFFF000
				a0 &= t1
				mem64[stack + frame.snap_vars_sz] = a0
				invoke vm.alloc_rw
				if r0 == 0 then
					t0 = abi0.REGI_ERR_OOM
					mem64[stack + frame.status] = t0
				else
					mem64[stack + frame.snap_vars_p] = r0
					a0 := r0
					a1 = mem64[sess + EvalSession.vars_ptr]
					t0 = mem64[stack + frame.snap_var_count]
					a2 = t0
					a2 <<= 5
					t0 <<= 4
					a2 += t0
					invoke mem.copy
				end
			end
			t0 = mem32[sess + EvalSession.alloc_count]
			mem64[stack + frame.snap_alloc_count] = t0

			// Take O(1) StoreSavepoint so any failing statement leaves tx completely clean!
			a0 = tx
			addr_stack @a1, frame.spv
			invoke store.tx_savepoint

			// Main statement loop (skipped if snapshot OOM occurred)
			t0 = mem64[stack + frame.status]
			if t0 == 0 then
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
					match t1
						when ';' then
							t0 += 1
							mem64[curp + EvalCur.pos] = t0
						when '?' then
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
								invoke observe_revision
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
									invoke observe_revision
								else
									a0 = mem64[stack + frame.kw_p]
									a1 = mem64[stack + frame.kw_l]
									addr @a2, s_kw_clearance
									a3 = 9
									invoke _span_eq_lit
									if r0 ~= 0 then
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
											t0 = 1
											mem64[stack + frame.err_kind] = t0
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
											t0 = 1
											mem64[stack + frame.err_kind] = t0
											break
										end
										mem64[stack + frame.tmp_b] = r0

										a0 = mem64[stack + frame.tmp_a]
										a1 = mem64[stack + frame.tmp_b]
										movi @a2, 0x3EB0C6F7A0B5ED8D
										invoke em.check_contact_meshes
										mem64[stack + frame.arg_v0] = r0
										mem64[stack + frame.arg_v1] = r1

										a0 = outb
										a1 = mem64[stack + frame.lhs_p]
										a2 = mem64[stack + frame.lhs_l]
										invoke bb.push_bytes
										a0 = outb
										addr @a1, s_obs_arrow
										a2 = 5
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.kw_p]
										a2 = mem64[stack + frame.kw_l]
										invoke bb.push_bytes
										t0 = mem64[stack + frame.arg_v0]
										a0 = outb
										match t0
											when em.ContactKind.TOUCHING then
												addr @a1, s_obs_touch
												a2 = 15
											when em.ContactKind.OVERLAPPING then
												addr @a1, s_obs_over
												a2 = 18
											else
												addr @a1, s_obs_sep
												a2 = 16
										end
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.arg_v1]
										invoke iou.push_f64_short
										a0 = outb
										a1 = 10
										invoke bb.push_u8
									else
										// Check ?section(Part, z)
										a0 = mem64[stack + frame.kw_p]
										a1 = mem64[stack + frame.kw_l]
										addr @a2, s_kw_section
										a3 = 7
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
												t0 = 1
												mem64[stack + frame.err_kind] = t0
												break
											end
											mem64[stack + frame.tmp_a] = r0

											a0 = curp
											invoke _cur_skip_ws
											t0 = mem64[curp + EvalCur.pos]
											t1 = mem64[curp + EvalCur.len]
											a1 = 0
											if t0 <u t1 then
												a0 = mem64[curp + EvalCur.src]
												a1 = mem8[a0 + t0]
											end
											if a1 ~= ',' then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.status] = t0
												break
											end
											t0 += 1
											mem64[curp + EvalCur.pos] = t0

											a0 = sess
											a1 = curp
											invoke _eval_expr_len
											if r1 ~= 0 then
												mem64[stack + frame.status] = r1
												t0 = abi0.REGI_ERR_INVAL
												if r1 == t0 then
													t0 = 1
													mem64[stack + frame.err_kind] = t0
												end
												break
											end
											a3 = r0
											a0 = mem64[stack + frame.tmp_a]
											a1 = mem64[stack + frame.lhs_p]
											a2 = mem64[stack + frame.lhs_l]
											a4 = outb
											invoke _eval_query_section
											if r0 ~= abi0.REGI_OK then
												mem64[stack + frame.status] = r0
												t0 = 2
												mem64[stack + frame.err_kind] = t0
												break
											end
										else
											// Check ?features(Part)
											a0 = mem64[stack + frame.kw_p]
											a1 = mem64[stack + frame.kw_l]
											addr @a2, s_kw_features
											a3 = 8
											invoke _span_eq_lit
											if r0 == 0 then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.status] = t0
												break
											end
											a0 = curp
											invoke _cur_skip_ws
											a0 = curp
											invoke _cur_scan_ident
											if r1 == 0 then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.status] = t0
												break
											end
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
												t0 = 1
												mem64[stack + frame.err_kind] = t0
												break
											end
											a0 := r0
											a1 = mem64[stack + frame.lhs_p]
											a2 = mem64[stack + frame.lhs_l]
											a3 = outb
											invoke _eval_query_features
											if r0 ~= abi0.REGI_OK then
												mem64[stack + frame.status] = r0
												t0 = 2
												mem64[stack + frame.err_kind] = t0
												break
											end
										end
									end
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
							a0 := r0
							a1 := r1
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
								a0 := r0
								a1 := r1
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
												a0 = mem64[stack + frame.kw_p]
												a1 = mem64[stack + frame.kw_l]
												addr @a2, s_kw_um
												a3 = 2
												invoke _span_eq_lit
												if r0 ~= 0 then
													movi @t0, UNIT_UM_F64
													mem64[sess + EvalSession.unit_scale] = t0
												else
													a0 = mem64[stack + frame.kw_p]
													a1 = mem64[stack + frame.kw_l]
													addr @a2, s_kw_ft
													a3 = 2
													invoke _span_eq_lit
													if r0 ~= 0 then
														movi @t0, UNIT_FT_F64
														mem64[sess + EvalSession.unit_scale] = t0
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
									if r1 <s 0 then
										mem64[stack + frame.status] = r1
										t0 = abi0.REGI_ERR_INVAL
										if r1 == t0 then
											t0 = 1
											mem64[stack + frame.err_kind] = t0
										end
										break
									end
									mem64[stack + frame.arg_v0] = r0
									mem64[stack + frame.var_uk] = r1

									// Store or overwrite variable in dynamically growable sess.vars_ptr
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
										a1 = mem64[stack + frame.var_uk]
										mem8[a0 + EvalVar.unit_kind] = a1
									else
										t0 = mem32[sess + EvalSession.var_count]
										t1 = mem64[sess + EvalSession.var_cap]
										if t0 >=u t1 then
											a0 = sess
											invoke _eval_grow_vars
											if r0 ~= abi0.REGI_OK then
												mem64[stack + frame.status] = r0
												t0 = 2
												mem64[stack + frame.err_kind] = t0
												break
											end
										end
										t0 = mem32[sess + EvalSession.var_count]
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
										a1 = mem64[stack + frame.var_uk]
										mem8[a0 + EvalVar.unit_kind] = a1
										t0 = mem32[sess + EvalSession.var_count]
										t0 += 1
										mem32[sess + EvalSession.var_count] = t0:32
									end
								else
									// Check 'def name(p1, p2) = <body>'
									a0 = mem64[stack + frame.lhs_p]
									a1 = mem64[stack + frame.lhs_l]
									addr @a2, s_kw_def
									a3 = 3
									invoke _span_eq_lit
									if r0 ~= 0 then
										a0 = sess
										a1 = curp
										invoke _eval_parse_def
										if r0 ~= abi0.REGI_OK then
											mem64[stack + frame.status] = r0
											break
										end
									else
									// Check 'del(Name)' or 'del("Name")'
									a0 = mem64[stack + frame.lhs_p]
									a1 = mem64[stack + frame.lhs_l]
									addr @a2, s_kw_del
									a3 = 3
									invoke _span_eq_lit
									if r0 ~= 0 then
										a0 = curp
										invoke _cur_skip_ws
										t0 = mem64[curp + EvalCur.pos]
										t1 = mem64[curp + EvalCur.len]
										a1 = 0
										if t0 <u t1 then
											a0 = mem64[curp + EvalCur.src]
											a1 = mem8[a0 + t0]
										end
										if a1 ~= '(' then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
											break
										end
										t0 += 1
										mem64[curp + EvalCur.pos] = t0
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
											a2 = a0
											a2 += t0
											mem64[stack + frame.kw_p] = a2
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
											mem64[stack + frame.kw_l] = a2
											t0 += 1
											mem64[curp + EvalCur.pos] = t0
										else
											a0 = curp
											invoke _cur_scan_ident
											mem64[stack + frame.kw_p] = r0
											mem64[stack + frame.kw_l] = r1
										end
										t0 = mem64[stack + frame.kw_l]
										if t0 == 0 then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
											break
										end
										a0 = curp
										invoke _cur_skip_ws
										t0 = mem64[curp + EvalCur.pos]
										t1 = mem64[curp + EvalCur.len]
										a1 = 0
										if t0 <u t1 then
											a0 = mem64[curp + EvalCur.src]
											a1 = mem8[a0 + t0]
										end
										if a1 ~= ')' then
											t0 = abi0.REGI_ERR_PARSE
											mem64[stack + frame.status] = t0
											break
										end
										t0 += 1
										mem64[curp + EvalCur.pos] = t0

										// Find record by name in open StoreTx working trie and call store.tx_delete
										addr_stack @a0, frame.tmp_rev
										t0 = mem64[tx + store.StoreTx.work_root_trie]
										mem64[a0 + abi0.Revision.root_trie_ptr] = t0
										a1 = mem64[stack + frame.kw_p]
										a2 = mem64[stack + frame.kw_l]
										invoke store.find_by_name
										if r0 == 0 then
											t0 = abi0.REGI_ERR_NOTFOUND
											mem64[stack + frame.status] = t0
											t0 = 1
											mem64[stack + frame.err_kind] = t0
											break
										end
										a1 = mem64[r0 + store.RecordChunk.rec + abi0.Record.handle]
										a0 = tx
										invoke store.tx_delete
										if r0 ~= abi0.REGI_OK then
											mem64[stack + frame.status] = r0
											t0 = 2
											mem64[stack + frame.err_kind] = t0
											break
										end
									else
										// Check Track 9B top-level scene/timeline/rig statements:
										//   camera(...), light(...), comp(...), seq.strip(...), rig.bone(...), rig.key(...), rig.constrain(...)
										a0 = sess
										a1 = curp
										a2 = mem64[stack + frame.lhs_p]
										a3 = mem64[stack + frame.lhs_l]
										invoke _eval_try_scene_stmt
										if r0 ~= 0 then
											if r1 ~= abi0.REGI_OK then
												mem64[stack + frame.status] = r1
												t0 = abi0.REGI_ERR_PARSE
												if r1 ~= t0 then
													t0 = 2
													mem64[stack + frame.err_kind] = t0
												end
												break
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

										// Allocate fresh EditMesh struct from dynamically grown chained MeshChunk pool
										a0 = sess
										invoke _eval_alloc_mesh
										if r1 ~= 0 then
											mem64[stack + frame.status] = r1
											break
										end
										mp = r0
										mem64[stack + frame.cur_mesh] = mp
										t0 = abi0.MeshIntent.SOLID
										mem64[stack + frame.cur_intent] = t0

										// Evaluate mesh RHS: check `def` mesh macro call first, else full pipeline!
										a0 = curp
										invoke _cur_skip_ws
										t0 = mem64[curp + EvalCur.pos]
										mem64[stack + frame.tmp_a] = t0
										t0 = 0
										mem64[stack + frame.mac_p] = t0
										a0 = curp
										invoke _cur_scan_ident
										if r1 >u 0 then
											a2 := r1
											a1 = r0
											a0 = sess
											invoke _eval_macro_lookup
											if r0 ~= 0 then
												mem64[stack + frame.mac_p] = r0
												a0 = curp
												invoke _cur_skip_ws
												t0 = mem64[curp + EvalCur.pos]
												t1 = mem64[curp + EvalCur.len]
												a1 = 0
												if t0 <u t1 then
													a0 = mem64[curp + EvalCur.src]
													a1 = mem8[a0 + t0]
												end
												if a1 ~= '(' then
													t0 = 0
													mem64[stack + frame.mac_p] = t0
												else
													t0 += 1
													mem64[curp + EvalCur.pos] = t0
												end
											end
										end

										t0 = mem64[stack + frame.mac_p]
										if t0 ~= 0 then
											// Evaluate top-level `def` mesh macro args (0..8)
											t0 = 0
											mem64[stack + frame.arg_cnt] = t0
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
												a1 = mem8[a0 + t0]
												if a1 == ')' then
													t0 += 1
													mem64[curp + EvalCur.pos] = t0
													break
												end
												if a1 == ',' then
													t0 += 1
													mem64[curp + EvalCur.pos] = t0
												end
												t0 = mem64[stack + frame.arg_cnt]
												if t0 >=u EVAL_MAX_MACRO_ARGS then
													t0 = abi0.REGI_ERR_PARSE
													mem64[stack + frame.status] = t0
													break
												end
												a0 = sess
												a1 = curp
												invoke _eval_expr
												if r1 <s 0 then
													mem64[stack + frame.status] = r1
													t0 = abi0.REGI_ERR_INVAL
													if r1 == t0 then
														t0 = 1
														mem64[stack + frame.err_kind] = t0
													end
													break
												end
												t0 = mem64[stack + frame.arg_cnt]
												addr_stack @a3, frame.mvals
												t1 = t0
												t1 <<= 3
												mem64[a3 + t1] = r0
												addr_stack @a3, frame.muks
												mem8[a3 + t0] = r1
												t0 += 1
												mem64[stack + frame.arg_cnt] = t0
											until curp == 0
											t0 = mem64[stack + frame.status]
											if t0 ~= 0 then
												break
											end
											a1 = mem64[stack + frame.mac_p]
											t0 = mem32[a1 + EvalMacro.param_count]
											t1 = mem64[stack + frame.arg_cnt]
											if t0 ~= t1 then
												t0 = abi0.REGI_ERR_PARSE
												mem64[stack + frame.status] = t0
												break
											end
											a4 = mem64[sess + EvalSession.macros_ptr]
											a4 += MACRO_MESH_SAVE_OFF
											a0 = sess
											addr_stack @a2, frame.mvals
											addr_stack @a3, frame.muks
											invoke _eval_save_bind_params
											if r0 ~= abi0.REGI_OK then
												mem64[stack + frame.status] = r0
												break
											end
											addr_stack @a2, frame.sub_cur
											a0 = mem64[sess + EvalSession.macros_ptr]
											a1 = mem64[a0 + EvalMacroTable.arena_ptr]
											a3 = mem64[stack + frame.mac_p]
											t0 = mem64[a3 + EvalMacro.body_off]
											a1 += t0
											mem64[a2 + EvalCur.src] = a1
											t0 = mem64[a3 + EvalMacro.body_len]
											mem64[a2 + EvalCur.len] = t0
											t0 = 0
											mem64[a2 + EvalCur.pos] = t0

											a0 = sess
											a1 = tx
											a3 = mp
											addr_stack @a4, frame.cur_intent
											a5 = 0
											invoke _eval_full_pipe
											mem64[stack + frame.status] = r0
											mem64[stack + frame.err_kind] = r1

											a2 = mem64[sess + EvalSession.macros_ptr]
											a2 += MACRO_MESH_SAVE_OFF
											a0 = sess
											a1 = mem64[stack + frame.mac_p]
											invoke _eval_restore_params

											t0 = mem64[stack + frame.status]
											if t0 ~= 0 then
												break
											end
											// Apply any outer trailing '| op(...)' after macro call!
											a0 = sess
											a1 = tx
											a2 = curp
											a3 = mp
											addr_stack @a4, frame.cur_intent
											a5 = 1
											invoke _eval_full_pipe
											if r0 ~= 0 then
												mem64[stack + frame.status] = r0
												mem64[stack + frame.err_kind] = r1
												break
											end
										else
											t0 = mem64[stack + frame.tmp_a]
											mem64[curp + EvalCur.pos] = t0
											a0 = sess
											a1 = tx
											a2 = curp
											a3 = mp
											addr_stack @a4, frame.cur_intent
											a5 = 0
											invoke _eval_full_pipe
											if r0 ~= 0 then
												mem64[stack + frame.status] = r0
												mem64[stack + frame.err_kind] = r1
												break
											end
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
												// Reclaim old _tmp EditMesh slot before overwriting!
												a1 = mem64[a0 + EvalLocal.mesh_ptr]
												if a1 ~= 0 then
													if a1 ~= mp then
														a0 = sess
														invoke _eval_reclaim_mesh
													end
												end
												a0 = mem64[stack + frame.tmp_a]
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
											invoke cad_ops.fast_compute_invariants
											addr_stack @a0, frame.inv_a
											a1 = mem64[stack + frame.cur_intent]
											invoke em.check_intent
											if r0 ~= 0 then
												mem64[stack + frame.status] = r0
												break
											end

											// Compute BLAKE3-128 geo_hash & mat_hash
											a0 = mp
											addr_stack @a1, frame.h_geo
											invoke em.hash_geometry

											a0 = mp
											a0 += abi0.EditMesh.mat_rgba
											a1 = 8
											addr_stack @a2, frame.h_mat
											invoke store.hash_128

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
											t1 = abi0.Kind.MESH
											mem32[t0 + store.UpsertArgs.kind] = t1:32
											t1 = mem64[stack + frame.cur_intent]
											mem16[t0 + store.UpsertArgs.mesh_intent] = t1
											t1 = abi0.DIRTY_GEO | abi0.DIRTY_MAT | abi0.DIRTY_XFORM
											mem16[t0 + store.UpsertArgs.dirty_mask] = t1

											a0 = mem64[sess + EvalSession.store_ptr]
											a1 = tx
											addr_stack @a2, frame.ua
											invoke store.tx_upsert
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
								end
							end
					end
				until curp == 0
			end

			// Check final status -> rollback savepoint, let vars, unit_scale, scene meta & uncommitted meshes atomically on ANY error!
			t0 = mem64[stack + frame.status]
			if t0 ~= 0 then
				// Restore or free EvalSceneMeta atomically!
				a1 = mem64[stack + frame.snap_scene_p]
				if a1 ~= 0 then
					a0 = sess
					invoke get_scene_meta
					if r0 ~= 0 then
						a0 := r0
						a1 = mem64[stack + frame.snap_scene_p]
						movi @a2, EvalSceneMeta.SIZE
						invoke mem.copy
					end
					a0 = mem64[stack + frame.snap_scene_p]
					movi @a1, EVAL_SCENE_META_SZ
					invoke vm.free
				else
					t0 = mem64[stack + frame.snap_scene_had]
					if t0 == 0 then
						t0 = mem64[sess + EvalSession.macros_ptr]
						if t0 ~= 0 then
							a0 = mem64[t0 + MACRO_SCENE_META_OFF]
							if a0 ~= 0 then
								movi @a1, EVAL_SCENE_META_SZ
								invoke vm.free
								t0 = mem64[sess + EvalSession.macros_ptr]
								t1 = 0
								mem64[t0 + MACRO_SCENE_META_OFF] = t1
							end
						end
					end
				end
				// Reclaim ALL EditMesh structs allocated during this failed run_script (from alloc_count down to snap_alloc_count)
				t0 = mem32[sess + EvalSession.alloc_count]
				t1 = mem64[stack + frame.snap_alloc_count]
				while t0 >u t1 do
					t0 -= 1
					a0 = mem64[sess + EvalSession.alloc_ptr]
					a1 = t0
					a1 <<= 3
					a1 = mem64[a0 + a1]
					a0 = sess
					invoke _eval_reclaim_mesh
					t0 = mem32[sess + EvalSession.alloc_count]
					t1 = mem64[stack + frame.snap_alloc_count]
				end
				t0 = 0
				mem64[stack + frame.cur_mesh] = t0
				mem32[sess + EvalSession.local_count] = t0:32

				// Restore snapshotted unit_scale, let variables, and macros (count + entries) atomically!
				t0 = mem64[sess + EvalSession.macros_ptr]
				if t0 ~= 0 then
					t1 = mem64[stack + frame.snap_macro_cnt]
					mem64[t0 + EvalMacroTable.count] = t1
					if t1 >u 0 then
						a1 = mem64[stack + frame.snap_macros_p]
						if a1 ~= 0 then
							a0 = mem64[t0 + EvalMacroTable.entries_ptr]
							a2 = t1
							t1 = EvalMacro.SIZE
							a2 *= t1
							invoke mem.copy
						end
					end
				end
				a0 = mem64[stack + frame.snap_macros_p]
				if a0 ~= 0 then
					a1 = mem64[stack + frame.snap_macros_sz]
					invoke vm.free
				end
				t0 = mem64[stack + frame.snap_unit_scale]
				mem64[sess + EvalSession.unit_scale] = t0
				t0 = mem64[stack + frame.snap_var_count]
				mem32[sess + EvalSession.var_count] = t0:32
				if t0 >u 0 then
					a1 = mem64[stack + frame.snap_vars_p]
					if a1 ~= 0 then
						a2 = t0
						a2 <<= 5
						t1 = t0
						t1 <<= 4
						a2 += t1                // snap_var_count * 48
						a0 = mem64[sess + EvalSession.vars_ptr]
						invoke mem.copy
					end
				end
				a0 = mem64[stack + frame.snap_vars_p]
				if a0 ~= 0 then
					a1 = mem64[stack + frame.snap_vars_sz]
					invoke vm.free
				end

				a0 = mem64[sess + EvalSession.store_ptr]
				a1 = tx
				addr_stack @a2, frame.spv
				invoke store.tx_rollback

				a0 = outb
				invoke bb.reset
				t0 = mem64[stack + frame.status]
				t1 = abi0.REGI_ERR_STRICT
				if t0 == t1 then
					a0 = outb
					addr @a1, s_err_strict
					addr @a2, s_err_strict_end
					a2 -= a1
					invoke bb.push_bytes
				else
					t1 = mem64[stack + frame.err_kind]
					if t1 == 1 then
						a0 = outb
						addr @a1, s_err_undef
						addr @a2, s_err_undef_end
						a2 -= a1
						invoke bb.push_bytes
					elseif t1 == 2 then
						a0 = outb
						addr @a1, s_err_geom
						addr @a2, s_err_geom_end
						a2 -= a1
						invoke bb.push_bytes
					else
						a0 = outb
						addr @a1, s_err_parse
						a2 = 30
						invoke bb.push_bytes
						a0 = outb
						a1 = mem32[curp + EvalCur.line]
						invoke bb.push_u64_dec
						a0 = outb
						a1 = 10
						invoke bb.push_u8
					end
				end
				r0 = mem64[stack + frame.status]
			else
				// Drop live StoreSavepoint strong reference now that script succeeded
				a0 = mem64[sess + EvalSession.store_ptr]
				addr_stack @a1, frame.spv
				invoke store.tx_savepoint_drop

				// Free per-script vars, macros & scene snapshot mmaps
				a0 = mem64[stack + frame.snap_vars_p]
				if a0 ~= 0 then
					a1 = mem64[stack + frame.snap_vars_sz]
					invoke vm.free
				end
				a0 = mem64[stack + frame.snap_macros_p]
				if a0 ~= 0 then
					a1 = mem64[stack + frame.snap_macros_sz]
					invoke vm.free
				end
				a0 = mem64[stack + frame.snap_scene_p]
				if a0 ~= 0 then
					movi @a1, EVAL_SCENE_META_SZ
					invoke vm.free
				end

				// Reclaim transaction-local _tmp meshes now that script succeeded (persistent clones own their own buffers)
				t0 = 0
				mem64[stack + frame.tmp_b] = t0
				t1 = mem32[sess + EvalSession.local_count]
				while t0 <u t1 do
					a0 = t0
					a0 <<= 5
					a1 = t0
					a1 <<= 4
					a0 += a1
					a1 = mem64[sess + EvalSession.locals_ptr]
					a0 += a1
					a1 = mem64[a0 + EvalLocal.mesh_ptr]
					if a1 ~= 0 then
						a0 = sess
						invoke _eval_reclaim_mesh
					end
					t0 = mem64[stack + frame.tmp_b]
					t0 += 1
					mem64[stack + frame.tmp_b] = t0
					t1 = mem32[sess + EvalSession.local_count]
				end
				t0 = 0
				mem32[sess + EvalSession.local_count] = t0:32

				a0 = outb
				invoke bb.len
				if r0 == 0 then
					a0 = outb
					addr @a1, s_eval_ok
					a2 = 3
					invoke bb.push_bytes
				end
				r0 = abi0.REGI_OK
			end
		end
		ret
	end

end
