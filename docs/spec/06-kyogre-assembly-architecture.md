# 06 — Pure Kyogre Assembly Systems Architecture

> **Core Invariant:** Regigigas is written **100% in portable Kyogre assembly** (`~/Projects/kyogre`) — zero libc, zero Python runtime, zero garbage collector, strict W^X ELF64 standalone binaries (`sysv_x64` and `aapcs64`), and 100% static contract proof (`kyogre check --target sysv_x64,aapcs64 --contracts`). Reconciled across **Gemini 4 Neon** and **GPT-6.2 Sol**.

---

## 1. Binary, Portability & Verification Contract

- **One Standalone W^X ELF64 Binary per ABI:** `regigigas-x64` (`--target sysv_x64`) and `regigigas-a64` (`--target aapcs64`), built directly from `std/abi/elf64.asm` (`elf.elf64_wx_header`: 232 B header, strictly `0x1000`-page-separated `PF_R|PF_X` code/rodata and `PF_R|PF_W` data/bss, non-executable `PT_GNU_STACK`). Zero `PT_INTERP`, zero shared libraries.
- **Pinned Thread Context Register:**
  ```kyogre
  pin rt @ sysv_x64:r15, aapcs64:x28
  ```
  Holds `*RuntimeCtx` (256 B) for the current thread (reserving `abi.s5` cleanly across both portable profiles; `x18` untouched on AArch64).
- **Portable vs. Native SIMD Boundary:**
  - **Portable `do ... end` (single source for both ABIs):** Control flow, MCP JSON-RPC, `Regi-Pipe` lexer/parser/IR compiler, persistent radix tries, BMesh topology, Depsgraph, Layer A lint, `observe()`, I/O framing, HTTP/WS server.
  - **Target-suffixed / `if_arch` SIMD/FP (`*_abisysv_x64.asm`, `*_abiaapcs64.asm`):** `std/simd/` vector kernels (SSE2 + runtime-dispatched AVX2/FMA3 on x86-64; NEON/ASIMD on AArch64) for math3d, BVH/ray intersection, Tier-0 rasterizer, BSDFs, physics, and denoiser.
  - **Portable GPU Shaders (`shader ... end`):** Lowered at assembly time to `amd_rdna2`, `amd_rdna3`, `adreno_a7xx`, and `spirv10`.
- **Pure-Kyogre Core vs. Optional External Worker Bridges:**
  - The **pure-Kyogre core** (`< 8 MiB` stripped per ABI, `< 5 ms` cold startup to MCP `initialize` ready) implements modeling, BMesh, CSG, modifiers, unified node engine, sculpt, UV, rigging/IK/animation, physics, Tier 0/1/2 renderers, OCIO LUTs, compositor, VSE/audio core, live preview, `.blend` SDNA, glTF/GLB, OBJ/STL/PLY/SPZ/VDB/SVG/PNG/EXR/QOI natively in assembly.
  - Massive third-party ecosystems whose wire specs span millions of lines of codec/SDK logic (**FFmpeg H.264/HEVC/AV1 muxing**, **external USD Hydra delegates**, **OSL compiler**) integrate cleanly as **optional out-of-process worker bridges** behind versioned capability contracts & conformance fixtures — never bloating or linking libc into the core ELF64 binary.

---

## 2. Acyclic Layered Module Layout

Strict DAG invariant: Layer $N$ imports only Layers $0 \dots N-1$ and `kyogre/std/`. Every library module emits **0 bytes on import** (code/rodata live in explicit `region` blocks emitted only by top-level binaries/tests).

| Layer | Directory | Responsibilities |
| :---: | :--- | :--- |
| **L0** | `src/l0_abi/` | Constants, all 39 Blender ID codes, `RegiErr` codes, cache-aligned structs (`RuntimeCtx`, `IdHandle`, `EpochTable`, `EpochEntry`, `CowChunk`, `SlabPool`, `CatalogRoot`, `TelemetryEvent`). Zero emitted bytes. |
| **L1** | `lib/kstd/` | Local dual-arch polyfills bridging verified `kyogre/std/` gaps (`os_ext_linux`, `alloc_slab`, `thread_linux`, `json_ext`, `math3d_ext`, `png`, `http_ws`, `zstd`, `window_a64`). |
| **L2** | `src/l2_core/` | `RuntimeCtx`, persistent 64-way radix trie (`EpochTable`), immutable `CowChunk` store, `CatalogRoot` provenance store, `Main` DB, BLAKE3-256 6-hash engine, parallel `Depsgraph`, SoA `GeometrySet` (7 components, 14 attr types), `BMesh` (~90 BMOs), SAH `BVH2/BVH4`, `OpenVDB` 5-4-3 sparse tree, and `ID_VO`-tagged `SdfField`/`SdfBrickTree`/`SdfSurfProvBrick`/`VoxelGrid` CoW storage ([`09`](09-sdf-language-and-kyogre-runtime.md)). |
| **L3** | `src/l3_domain/` | Modeling/CSG (`Float`/`Exact`/`Manifold`), all 85 Modifiers, unified `LazyFunction`/`MultiFunction`/Fields/Zones engine, PBVH Sculpt/Remesh, UV (`ABF`/`LSCM`/`SLIM`/`MikkTSpace`), Rigging/IK/29 Constraints/Slotted Actions/NLA/Bytecode Driver VM, Physics (Bullet-class/Cloth/Soft/FLIP-Gas/Forces/Particles), Grease Pencil v3, Compositor (87 nodes), VSE + Tracking/Masks. |
| **L4** | `src/l4_render/` | Tier 0 CPU SIMD Studio/Workbench + SVG drafter; Tier 1 Visibility-Buffer EEVEE-class GPU rasterizer; Tier 2 Wavefront CPU+GPU Cycles-class path tracer + À-Trous denoiser; OCIO 1D+3D LUT pipeline; Freestyle NPR. |
| **L5** | `src/l5_lang/` | `Regi-Pipe` lexer/parser/IR compiler, LZ4-compressed 62-topic & GBNF registry tables, transactional evaluator, 8 commit validation profiles, Layer A lint + contact graph, delta-first `observe()`. |
| **L6** | `src/l6_io/` | Native `.blend 504.13` SDNA, glTF/GLB, USD/USDA/USDC, Alembic, FBX, OBJ/STL/PLY/SPZ/VDB/BVH/OTIO, PNG/EXR/HDR/QOI/TGA/SVG/WAV, plus optional out-of-process FFmpeg/Hydra/OSL worker adapters. |
| **L7** | `src/l7_runtime/` | CLI, strict stdio MCP server (`<= 950` cold tokens), work-stealing async job scheduler, lock-free `TelemetryEvent` bus, Mode A native Wayland/X11 preview, Mode B HTTP/WebSocket browser preview. |

---

## 3. Memory Architecture, ABA Safety & True O(1) CoW Snapshots

Every hot struct is cache-line aligned with compile-time `assert` layout proofs:

### 3.1 `IdHandle` (8 B) & ABA-Safe `SlabPool` (64 B)
- **`IdHandle` (8 B):** `[63:32] generation (32b) | [31:24] id_kind (8b, 0..38) | [23:0] slot_index (24b)` — supports **16.7 million live IDs** per scene and **4.29 billion generations** before a slot tombstones.
- **ABA-Safe `SlabPool` (64 B):** Never packs ABA tags into virtual address bits (100% safe under x86-64 LA57 5-level paging and AArch64 TBI!). Instead, `free_head` is a single 64-bit atomic word packing **`(aba_gen:32 | free_slot_idx:32)`**, where `slot_addr = base_addr + (free_slot_idx * slot_size)` and `0xFFFFFFFF` is null. Every pool is bracketed by `PROT_NONE` guard pages (`os_mprotect`) and gated by atomic global byte budgets (`ERR_OOM` triggers clean transaction rollback — zero kernel OOM kills, zero panics).

### 3.2 Immutable Published `CowChunk` (64 B Header) & 256 B `EpochEntry`
- **Strict Immutability Invariant:** Once any `CowChunk` (4 KiB trie/metadata or 64 KiB SoA vertex/attribute/VDB payload) is linked into a committed `EpochTable`, it is **strictly immutable forever** until `atomic_fetch_sub_u32(refcount, 1) == 0`. In-place mutation is permitted **only** on chunks marked `CHUNK_FLAG_TX_PRIVATE` (allocated by and exclusively reachable from one open transaction before CAS commit).
- **True O(1) `EpochTable` (128 B = 2 cache lines):** Holds `epoch_id`, `parent_epoch`, `root_trie_ptr` (64-way persistent radix trie), `name_hamt_ptr`, `catalog_root_ptr`, full **256-bit `scene_hash`** (32 B BLAKE3-256), `id_count`, `refcount`, `timestamp_ns`. Taking a snapshot or pinning a background render job bumps one atomic refcount (`~4 ns`, zero map cloning).
- **256 B `EpochEntry` (4 cache lines):**
  - Cache line 0 (64 B): `id_handle`, `flags`, `strict_profile_mask`, `dirty_mask`, `payload_ptr`, `prev_epoch_id`, `dep_projection_ptr`, `name_hash`.
  - Cache lines 1–3 (192 B): **6 full BLAKE3-256 hashes** (`geo_hash`, `mat_hash`, `xform_hash`, `node_hash`, `anim_hash`, `sim_hash` — 32 B each) — zero 64-bit truncation collision risk!

### 3.3 W^X-Safe Bytecode Driver VM & Registry Compilation
- **Zero JIT:** Driver expressions and small procedural math expressions compile at parse time to a compact, bounded-step register/stack bytecode VM (`max_steps = 4096`, pure IEEE-754 `f64` math + static typed RNA field reads), preserving strict W^X ELF64 security forever.
- **Zero-Panic ABI Convention:** Matching `kyogre/std/`, every fallible function returns `(abi.ret0 = val_or_ptr, abi.ret1 = err_code)` where `0 = REGI_OK` and `< 0 = REGI_ERR_*`. No library function ever panics or calls `exit`.
