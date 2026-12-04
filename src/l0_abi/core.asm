// src/l0_abi/core.asm — Layer 0: Regigigas ABI Constants, Error Codes & Cache-Aligned Structs
// Dependencies: none (0 bytes emitted on import; dual-arch sysv_x64 & aapcs64)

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

// ---- All 39 Registered Blender 5.4.0 Alpha ID Kinds ----
ID_NONE = 0
ID_SC   = 1     // Scene
ID_LI   = 2     // Library
ID_OB   = 3     // Object
ID_GR   = 4     // Collection
ID_ME   = 5     // Mesh
ID_CU   = 6     // Legacy Curve / Surface / 3D Text
ID_MB   = 7     // MetaBall
ID_LT   = 8     // Lattice
ID_KE   = 9     // Shape Key
ID_AR   = 10    // Armature
ID_CV   = 11    // Curves (modern)
ID_PT   = 12    // Point Cloud / GSplat
ID_VO   = 13    // Volume (OpenVDB)
ID_GP   = 14    // Grease Pencil v3
ID_GD   = 15    // Legacy Grease Pencil
ID_MA   = 16    // Material
ID_TE   = 17    // Legacy Texture
ID_IM   = 18    // Image
ID_LA   = 19    // Light
ID_WO   = 20    // World
ID_NT   = 21    // Node Tree (Geo / Shader / Comp / Tex)
ID_LS   = 22    // Freestyle Line Style
ID_LP   = 23    // Light Probe
ID_CA   = 24    // Camera
ID_VF   = 25    // Vector Font
ID_TX   = 26    // Text Document
ID_SK   = 27    // Speaker
ID_SO   = 28    // Sound
ID_MC   = 29    // Movie Clip
ID_MS   = 30    // Mask
ID_CF   = 31    // Cache File
ID_AC   = 32    // Action (Slotted)
ID_PA   = 33    // Particle Settings
ID_BR   = 34    // Brush
ID_PL   = 35    // Palette
ID_PC   = 36    // Paint Curve
ID_SR   = 37    // Screen (compat metadata)
ID_WM   = 38    // Window Manager (compat metadata)
ID_WS   = 39    // Workspace (compat metadata)

// ---- Composable Commit Validation Profile Bitmasks ----
PROF_PERMISSIVE = 0
PROF_SOLID      = (1 << 0)
PROF_SURFACE    = (1 << 1)
PROF_CURVE      = (1 << 2)
PROF_RIG        = (1 << 3)
PROF_SIM        = (1 << 4)
PROF_NODEGRAPH  = (1 << 5)
PROF_TIMELINE   = (1 << 6)

// ---- Depsgraph Dirty Propagation Bitmasks ----
DIRTY_GEO       = (1 << 0)
DIRTY_MAT       = (1 << 1)
DIRTY_XFORM     = (1 << 2)
DIRTY_NODE      = (1 << 3)
DIRTY_ANIM      = (1 << 4)
DIRTY_SIM       = (1 << 5)
DIRTY_SCENE     = (1 << 6)

// ---- CowChunk Flags ----
CHUNK_FLAG_TX_PRIVATE = (1 << 0)    // Exclusively owned by open transaction (in-place write OK)
CHUNK_FLAG_PUBLISHED  = (1 << 1)    // Strictly immutable forever once committed
CHUNK_FLAG_COMPRESSED = (1 << 2)
CHUNK_FLAG_HAS_HASH   = (1 << 3)

// ---- SlabPool Constants ----
SLAB_NULL_SLOT        = 0xffffffff
SLAB_FLAG_GUARD_PAGES = (1 << 0)
SLAB_FLAG_ZERO_ALLOC  = (1 << 1)

// ---- Telemetry Event Kinds (Out-of-Band Live Preview, 0 MCP Tokens) ----
EV_REVISION_COMMITTED = 1
EV_AGENT_OP_BEGIN     = 2
EV_AGENT_OP_END       = 3
EV_RENDER_TILE_READY  = 4
EV_JOB_PROGRESS       = 5
EV_PREVIEW_CUE        = 6
EV_LINT_WARNING       = 7

// ---- 1. Pinned Runtime/Thread Context (256 bytes = 4 cache lines) ----
// Pinned in r15 (sysv_x64) / x28 (aapcs64).
struct RuntimeCtx
    global_ctx:      u64            // +0   *GlobalCtx
    scratch_base:    u64            // +8   guard-paged scratch base
    scratch_ptr:     u64            // +16  bump cursor
    scratch_end:     u64            // +24  hard end of scratch
    slab_tls:        u64            // +32  *TlsSlabCache
    worker_id:       u32            // +40  0 = main/MCP thread
    cpu_features:    u32            // +44  std/simd/cpu.asm bitmask
    active_epoch:    u64            // +48  current pinned epoch ID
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
    _pad_cacheline:  u8[128]        // +128..255
end
assert RuntimeCtx.SIZE == 256

// ---- 2. Stable Packed Data-Block Handle (8 bytes) ----
// Layout: [63:32] generation (32b) | [31:24] id_kind (8b) | [23:0] slot_index (24b)
struct IdHandle
    raw: u64
end
assert IdHandle.SIZE == 8

// ---- 3. Persistent O(1) Epoch Snapshot Descriptor (128 bytes = 2 cache lines) ----
struct EpochTable
    epoch_id:         u64           // +0   monotonic r0, r1, r2...
    parent_epoch:     u64           // +8
    root_trie_ptr:    u64           // +16  *CowChunk (64-way persistent radix trie)
    name_hamt_ptr:    u64           // +24  *CowChunk (persistent HAMT)
    catalog_root_ptr: u64           // +32  *CatalogRoot (artifact provenance)
    id_count:         u32           // +40
    refcount:         u32           // +44  atomic refcount
    timestamp_ns:     u64           // +48
    flags:            u64           // +56
    scene_hash:       u8[32]        // +64..95   full BLAKE3-256 scene Merkle root
    _reserved:        u8[32]        // +96..127
end
assert EpochTable.SIZE == 128

// ---- 4. Per-ID Epoch Entry with 6 Orthogonal BLAKE3-256 Hashes (256 bytes = 4 cache lines) ----
struct EpochEntry
    id_handle:          u64         // +0
    flags:              u32         // +8
    strict_profile:     u32         // +12  PROF_*
    dirty_mask:         u32         // +16  DIRTY_*
    _pad0:              u32         // +20
    payload_ptr:        u64         // +24  *CowChunk payload root
    prev_epoch_id:      u64         // +32
    dep_projection_ptr: u64         // +40
    name_hash:          u64         // +48
    _reserved:          u64         // +56
    geo_hash:           u8[32]      // +64..95
    mat_hash:           u8[32]      // +96..127
    xform_hash:         u8[32]      // +128..159
    node_hash:          u8[32]      // +160..191
    anim_hash:          u8[32]      // +192..223
    sim_hash:           u8[32]      // +224..255
end
assert EpochEntry.SIZE == 256

// ---- 5. Immutable Refcounted CoW Page Header (64 bytes = 1 cache line) ----
struct CowChunk
    refcount:     u32               // +0   atomic u32
    chunk_class:  u16               // +4   0 = 4 KiB, 1 = 64 KiB
    flags:        u16               // +6   CHUNK_FLAG_*
    byte_len:     u32               // +8
    elem_count:   u32               // +12
    slab_owner:   u64               // +16
    content_hash: u8[32]            // +24..55  BLAKE3-256
    _reserved:    u64               // +56..63
end
assert CowChunk.SIZE == 64

// ---- 6. ABA-Safe Guard-Paged Slab Pool Descriptor (64 bytes = 1 cache line) ----
// free_head packs (aba_gen:32 << 32) | (slot_idx:32) — zero virtual-pointer bit tagging (LA57/TBI safe!).
struct SlabPool
    base_addr:   u64                // +0   usable slot memory base (bracketed by 4 KiB PROT_NONE guards)
    mmap_base:   u64                // +8   raw mmap base (for munmap)
    mmap_bytes:  u64                // +16  raw mmap length (including guard pages)
    free_head:   u64                // +24  atomic (aba_gen:32 << 32 | free_slot_idx:32)
    alloc_count: u64                // +32  atomic live slot count
    high_water:  u64                // +40  atomic peak slot count
    slot_size:   u32                // +48  aligned slot size in bytes (>= 8)
    slot_count:  u32                // +52  total slots in pool
    pool_flags:  u32                // +56  SLAB_FLAG_*
    _pad0:       u32                // +60
end
assert SlabPool.SIZE == 64

// ---- 7. Lock-Free Out-of-Band Live Preview Event (64 bytes = 1 cache line) ----
// Carries epoch_id by VALUE only (never owns refcount; viewers hold bounded leases).
struct TelemetryEvent
    kind:         u16               // +0   EV_*
    flags:        u16               // +2
    seq_no:       u32               // +4   monotonic sequence for gap detection
    epoch_id:     u64               // +8   value ID only
    timestamp_ns: u64               // +16
    payload0:     u64               // +24
    payload1:     u64               // +32
    label:        u8[24]            // +40..63 inline truncated label
end
assert TelemetryEvent.SIZE == 64
