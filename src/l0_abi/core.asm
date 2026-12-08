// src/l0_abi/core.asm — Layer 0: Regigigas Canonical ABI Constants, Error Codes & Cache-Aligned Structs
// Dependencies: none (0 bytes emitted on import; dual-arch sysv_x64 & aapcs64)
// Hierarchy: Project -> Store -> Revision (128B) -> Record (128B) -> Chunk (64B header)

// ---- Deterministic Error Codes (Zero-Panic Convention) ----
REGI_OK             = 0
REGI_ERR_OOM        = -1
REGI_ERR_INVAL      = -2
REGI_ERR_PARSE      = -3
REGI_ERR_STRICT     = -4
REGI_ERR_CONFLICT   = -5
REGI_ERR_IO         = -6
REGI_ERR_CAP        = -7
REGI_ERR_UNSUP      = -8
REGI_ERR_CANCELLED  = -9
REGI_ERR_CYCLE      = -10
REGI_ERR_LIPSCHITZ  = -11

// ---- All 39 Record Kinds (1..39; 0 = KIND_NONE) ----
KIND_NONE           = 0
KIND_SCENE          = 1
KIND_LIBRARY        = 2
KIND_OBJECT         = 3
KIND_COLLECTION     = 4
KIND_MESH           = 5
KIND_CURVE_LEGACY   = 6
KIND_METABALL       = 7
KIND_LATTICE        = 8
KIND_SHAPE_KEY      = 9
KIND_ARMATURE       = 10
KIND_CURVES         = 11
KIND_POINT_CLOUD    = 12
KIND_VOLUME         = 13
KIND_DRAWING        = 14    // Grease Pencil v3
KIND_DRAWING_LEGACY = 15
KIND_MATERIAL       = 16
KIND_TEXTURE_LEGACY = 17
KIND_IMAGE          = 18
KIND_LIGHT          = 19
KIND_WORLD          = 20
KIND_GRAPH          = 21    // Node Tree (geo / shader / comp / tex)
KIND_LINE_STYLE     = 22
KIND_LIGHT_PROBE    = 23
KIND_CAMERA         = 24
KIND_FONT           = 25
KIND_TEXT_DOC       = 26
KIND_SPEAKER        = 27
KIND_SOUND          = 28
KIND_MOVIE_CLIP     = 29
KIND_MASK           = 30
KIND_CACHE_FILE     = 31
KIND_CLIP           = 32    // Slotted Action
KIND_PARTICLES      = 33
KIND_BRUSH          = 34
KIND_PALETTE        = 35
KIND_PAINT_CURVE    = 36
KIND_SCREEN         = 37
KIND_WINDOW_MGR     = 38
KIND_WORKSPACE      = 39

// ---- Mesh Topology Intents (3 explicit intents; domain checks run automatically) ----
MESH_INTENT_GENERAL = 0
MESH_INTENT_SURFACE = 1
MESH_INTENT_SOLID   = 2

// ---- EvalGraph Dirty Propagation Bitmasks ----
DIRTY_GEO           = (1 << 0)
DIRTY_MAT           = (1 << 1)
DIRTY_XFORM         = (1 << 2)
DIRTY_NODE          = (1 << 3)
DIRTY_ANIM          = (1 << 4)
DIRTY_SIM           = (1 << 5)
DIRTY_SCENE         = (1 << 6)

// ---- Chunk Flags ----
CHUNK_FLAG_TX_PRIVATE = (1 << 0)    // Exclusively owned by open tx (in-place write OK)
CHUNK_FLAG_PUBLISHED  = (1 << 1)    // Strictly immutable forever once committed
CHUNK_FLAG_COMPRESSED = (1 << 2)
CHUNK_FLAG_HAS_HASH   = (1 << 3)

// ---- VolumeRef Payload Kinds (tagged inside KIND_VOLUME = 13) ----
VOLUME_GRID         = 0
VOLUME_DISTANCE     = 1
VOLUME_VOXELS       = 2
VOLUME_HYBRID       = 3

// ---- Semantic Face Tags (EditMesh) ----
TAG_NONE            = 0
TAG_TOP             = 1
TAG_BOTTOM          = 2
TAG_FRONT           = 3
TAG_BACK            = 4
TAG_LEFT            = 5
TAG_RIGHT           = 6
TAG_SIDE            = 7
TAG_BEVEL           = 8
TAG_HOLE            = 9
TAG_CAP             = 10

// ---- Out-of-Band PreviewEvent Kinds (0 MCP Tokens) ----
EV_REVISION_COMMITTED = 1
EV_AGENT_OP_BEGIN     = 2
EV_AGENT_OP_END       = 3
EV_RENDER_TILE_READY  = 4
EV_JOB_PROGRESS       = 5
EV_PREVIEW_CUE        = 6
EV_LINT_WARNING       = 7

// ---- 1. Pinned Thread Context (256 bytes = 4 cache lines) ----
// Pinned in r15 (sysv_x64) / x28 (aapcs64).
struct ThreadCtx, layout=c
    store_ptr:       u64            // +0   *Store (shared project state)
    scratch_base:    u64            // +8   guard-paged scratch base
    scratch_ptr:     u64            // +16  bump cursor
    scratch_end:     u64            // +24  hard end of scratch
    slab_tls:        u64            // +32  *TlsSlabCache
    worker_id:       u32            // +40  0 = main/MCP thread
    cpu_features:    u32            // +44  std/simd/cpu.asm bitmask
    reclaim_epoch:   u64            // +48  EBR memory reclamation epoch (NOT Revision ID!)
    rng_state0:      u64            // +56  xoshiro256**
    rng_state1:      u64            // +64
    rng_state2:      u64            // +72
    rng_state3:      u64            // +80
    mem_used_bytes:  u64            // +88
    mem_limit_bytes: u64            // +96
    err_detail_ptr:  u64            // +104
    err_detail_len:  u32            // +112
    err_code:        i32            // +116
    cancel_flag_ptr: u64            // +120
    page_size:       u64            // +128 runtime AT_PAGESZ (4K/16K/64K)
    _pad_cacheline:  u8[120]        // +136..255
end
assert ThreadCtx.SIZE == 256
assert ThreadCtx.reclaim_epoch == 48
assert ThreadCtx.page_size == 128

// ---- 2. Stable Packed Record Handle (8 bytes) ----
// Layout: [63:32] generation (32b) | [31:24] kind (8b, 1..39) | [23:0] slot_index (24b)
struct Handle, layout=c
    raw: u64
end
assert Handle.SIZE == 8

// ---- 3. Persistent O(1) Revision Snapshot Root (128 bytes = 2 cache lines) ----
struct Revision, layout=c
    revision_id:     u64            // +0   monotonic r0, r1, r2...
    parent_revision: u64            // +8
    root_trie_ptr:   u64            // +16  *Chunk (64-way persistent radix trie)
    name_hamt_ptr:   u64            // +24  *Chunk (persistent name index)
    output_root_ptr: u64            // +32  *OutputRoot (published artifact provenance)
    record_count:    u32            // +40
    refcount:        u32            // +44  atomic refcount
    timestamp_ns:    u64            // +48
    flags:           u64            // +56
    scene_hash:      u8[32]         // +64..95   full BLAKE3-256 scene Merkle root
    _reserved:       u8[32]         // +96..127
end
assert Revision.SIZE == 128
assert Revision.output_root_ptr == 32
assert Revision.record_count == 40
assert Revision.scene_hash == 64

// ---- 4. Compact Per-Revision Record with 6 BLAKE3-128 Change Hashes (128 bytes = 2 cache lines) ----
struct Record, layout=c
    handle:             u64         // +0   Handle
    payload_ptr:        u64         // +8   *Chunk payload root
    dep_projection_ptr: u64         // +16  cached derived data (BVH / BrickTree)
    flags:              u16         // +24
    mesh_intent:        u16         // +26  MESH_INTENT_*
    dirty_mask:         u16         // +28  DIRTY_*
    _pad0:              u16         // +30
    geo_hash:           u8[16]      // +32..47   BLAKE3-128
    mat_hash:           u8[16]      // +48..63   BLAKE3-128
    xform_hash:         u8[16]      // +64..79   BLAKE3-128
    node_hash:          u8[16]      // +80..95   BLAKE3-128
    anim_hash:          u8[16]      // +96..111  BLAKE3-128
    sim_hash:           u8[16]      // +112..127 BLAKE3-128
end
assert Record.SIZE == 128
assert Record.flags == 24
assert Record.mesh_intent == 26
assert Record.dirty_mask == 28
assert Record.geo_hash == 32
assert Record.sim_hash == 112

// ---- 5. Immutable Refcounted Storage Chunk Header (64 bytes = 1 cache line) ----
struct Chunk, layout=c
    refcount:     u32               // +0   atomic u32
    chunk_class:  u16               // +4   0 = 4 KiB, 1 = 64 KiB
    flags:        u16               // +6   CHUNK_FLAG_*
    byte_len:     u32               // +8
    elem_count:   u32               // +12
    slab_owner:   u64               // +16
    content_hash: u8[32]            // +24..55  full BLAKE3-256
    _reserved:    u64               // +56..63
end
assert Chunk.SIZE == 64

// ---- 6. Tagged Volume Payload Reference (16 bytes, inside KIND_VOLUME = 13) ----
struct VolumeRef, layout=c
    kind:     u32                   // +0   VOLUME_*
    flags:    u32                   // +4
    body_ptr: u64                   // +8
end
assert VolumeRef.SIZE == 16

// ---- 7. Lock-Free Out-of-Band Live Preview Event (64 bytes = 1 cache line) ----
struct PreviewEvent, layout=c
    kind:         u16               // +0   EV_*
    flags:        u16               // +2
    seq_no:       u32               // +4   monotonic sequence for gap detection
    revision_id:  u64               // +8   value ID only (NOT an owned refcount!)
    timestamp_ns: u64               // +16
    payload0:     u64               // +24
    payload1:     u64               // +32
    label:        u8[24]            // +40..63 inline truncated label
end
assert PreviewEvent.SIZE == 64

// ---- 8. SoA f64 EditMesh Descriptor (96 bytes) ----
struct EditMesh, layout=c
    verts_x:    u64                 // +0   *u64[vert_cap] (IEEE-754 f64 bits)
    verts_y:    u64                 // +8   *u64[vert_cap]
    verts_z:    u64                 // +16  *u64[vert_cap]
    tris_i0:    u64                 // +24  *u32[tri_cap]
    tris_i1:    u64                 // +32  *u32[tri_cap]
    tris_i2:    u64                 // +40  *u32[tri_cap]
    tri_tags:   u64                 // +48  *u16[tri_cap] (TAG_*)
    vert_count: u32                 // +56
    vert_cap:   u32                 // +60
    tri_count:  u32                 // +64
    tri_cap:    u32                 // +68
    mat_rgba:   u32                 // +72  packed RGBA8 (default 0xffb8c0c8)
    mat_mr:     u32                 // +76  [15:0]=metallic_u16, [31:16]=roughness_u16
    flags:      u32                 // +80
    _pad0:      u32                 // +84
    name_off:   u64                 // +88
end
assert EditMesh.SIZE == 96

MESH_FLAG_HAS_EXTRA = 1

// ---- 8b. Optional Per-Mesh UV, Texture, glTF Skin, Live Anim & Bone-Socket Attachment (192 bytes) ----
struct MeshExtra, layout=c
    uv_u:            u64            // +0   *f32[vert_cap]
    uv_v:            u64            // +8   *f32[vert_cap]
    tex_rgba:        u64            // +16  *u32[tex_w * tex_h] RGBA8888 texture
    tex_w:           u32            // +24
    tex_h:           u32            // +28
    tex_map_sz:      u64            // +32
    rest_xyz:        u64            // +40  *f32[vert_count * 3] glTF Y-up rest positions
    joints:          u64            // +48  *u16[vert_count * 4] JOINTS_0
    weights:         u64            // +56  *f32[vert_count * 4] WEIGHTS_0
    ibms:            u64            // +64  *f32[joint_count * 16] column-major 4x4 inverseBindMatrices
    joint_count:     u32            // +72
    vert_count:      u32            // +76
    skin_map_p:      u64            // +80  single mmap base for MeshExtra + UV + skin + bone_names + world_mats
    skin_map_sz:     u64            // +88
    bone_names:      u64            // +96  *u8[joint_count * 32] null-terminated glTF joint names
    world_mats:      u64            // +104 *f64[joint_count * 16] live evaluated column-major world bone mats
    anim_buf:        u64            // +112 cached mmap of bound animation .glb
    anim_len:        u64            // +120
    anim_map_sz:     u64            // +128
    attach_parent:   u64            // +136 optional *EditMesh parent for bone-socket attachment
    attach_bone_idx: i32            // +144 bone index in attach_parent (-1 = none)
    anim_active:     u32            // +148 1 = live uncapped playback active
    post_rot_z:      u64            // +152 f64 radians post-skin Z rotation
    post_tx:         u64            // +160 f64 post-skin translation
    post_ty:         u64            // +168
    post_tz:         u64            // +176
    joint_map:       u64            // +184 *i32[joint_count] bone-name -> anim-node index mapping
    tex_extra:       u8[72]         // +192 3 extra material texture slots (slots 1..3, 24B each: +0 rgba, +8 w, +12 h, +16 map_sz)
    _pad_ex:         u64            // +264..271
end
assert MeshExtra.SIZE == 272

// ---- 9. Deterministic MeshInvariants Summary (96 bytes) ----
struct MeshInvariants, layout=c
    bbox_min_x: u64                 // +0   f64 bits
    bbox_min_y: u64                 // +8
    bbox_min_z: u64                 // +16
    bbox_max_x: u64                 // +24
    bbox_max_y: u64                 // +32
    bbox_max_z: u64                 // +40
    volume:     u64                 // +48  signed f64 volume
    area:       u64                 // +56  f64 surface area
    v_count:    u32                 // +64
    f_count:    u32                 // +68
    e_count:    u32                 // +72  unique undirected edges
    nm_edges:   u32                 // +76  non-manifold edges (must be 0 for solid)
    b_edges:    u32                 // +80  boundary edges (must be 0 for solid)
    comps:      u32                 // +84  connected components
    genus:      i32                 // +88  Euler genus g
    watertight: u32                 // +92  1 = WT=ok
end
assert MeshInvariants.SIZE == 96
