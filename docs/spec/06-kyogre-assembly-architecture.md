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
| **L0** | `src/l0_abi/` | Constants, all 39 `KIND_*` record codes, `RegiErr` codes, cache-aligned structs (`ThreadCtx` 256 B, `Handle` 8 B, `Revision` 128 B, `Record` 128 B, `Chunk` 64 B, `SlabPool` 64 B, `OutputRoot`, `PreviewEvent` 64 B). Zero emitted bytes. |
| **L1** | `lib/kstd/` | Local dual-arch polyfills bridging verified `kyogre/std/` gaps (`os_ext_linux`, `alloc_slab`, `thread_linux`, `json_ext`, `math3d_ext`, `png`, `http_ws`, `zstd`, `window_a64`). |
| **L2** | `src/l2_core/` | `ThreadCtx`, `store.asm` (`Store` DB), `revision.asm` (persistent 64-way radix trie `Revision`), `chunk.asm` (immutable `Chunk` store + epoch-based reclamation), `outputs.asm` (`OutputRoot` + `.regigigas/intent.wal`), `eval_graph.asm` (parallel `EvalGraph`), `Geometry` (7 components, 14 attr types), `edit_mesh.asm` (`EditMesh`), SAH `BVH2/BVH4`, and **one unified 2-level sparse `BrickTree`** (`brick_tree.asm` backing `DistanceField`, `VoxelGrid`, and OpenVDB volumes). |
| **L3** | `src/l3_domain/` | Modeling/CSG (`Float`/`Exact`/`Manifold`), all 85 Modifiers, **1 unified `graph/` engine** (demand evaluation + batch SIMD kernels + blocks for Geo/Shader/Comp/Tex), **2 flat verified tapes** (`tape_verify.asm`: W^X Driver VM + `FieldOp`), `sdf/` (`DistanceField`, `WarpCage`, `to_mesh.asm` 2:1 Balanced Adaptive MDC), `sculpt/` (`brush_tree`, `adaptive_topology`, `levels`), `uv/` (`ABF`/`LSCM`/`SLIM`/`MikkTSpace`), `animation/` (`rig`, `clip`, `key_curve`, `clip_tracks`, IK, 29 Constraints), `physics/` (Bullet+SDF/Cloth/Soft/FLIP-Gas/Forces/Particles), `drawing/` (Grease Pencil v3), `compositor/` (87 nodes + drawing FX), `media/` (`sequence.asm`, motion tracking, masks). |
| **L4** | `src/l4_render/` | `core/` (**Shared Render Core**: `bsdf_core`, `ocio_lut`, `light_tree`, `tile_sched`, `denoise_atrous`, `contours`); `studio/` (**Studio** CPU SIMD rasterizer + SVG/Line Art); `path_trace/` (**Path Trace** Unified Mixed-Scene Wavefront CPU + Adreno-safe GPU + **Fast GI** preset); optional `gpu_raster/` (`FEAT_GPU_RASTER`) & `FEAT_GPU_RDNA64`. |
| **L5** | `src/l5_lang/` | Regigigas script `parse.asm`, `model_ir.asm`, `eval.asm` (yielding I/O & preview effects up to L6/L7!), `tools/gen_registry`-compiled 18-domain (+ `root`) LZ4 topics, `gen_gbnf.asm`, `gen_ops.asm`, `gen_properties.asm`, automatic invariants + 3 mesh intents, `lint.asm`, `findings.asm`, `contacts.asm`, `observe.asm`. |
| **L6** | `src/l6_io/` | Workspace-jailed (`openat2(RESOLVE_BENEATH)`) codecs under `codec/` (`blend.asm` SDNA 504.13, `gltf.asm`, `usd.asm`, `vdb.asm`, `vox.asm`, `alembic.asm`, `fbx.asm`, `mesh.asm`, `media.asm`), plus isolated external bridges under `worker/` (FFmpeg, Hydra, OSL, B-Rep STEP). |
| **L7** | `src/l7_runtime/` | CLI, `mcp.asm` (strict stdio MCP `<= 950` cold tokens, live 648), `jobs.asm` (work-stealing async scheduler), `preview/events.asm` (`PreviewEvent` ring), optional `preview/window.asm` (`FEAT_WINDOW`) & `preview/browser.asm` (`FEAT_HTTP_PREVIEW`). |

---

## 3. Memory Architecture, ABA Safety, Reclamation & Cross-Arch Determinism

Every hot struct is cache-line aligned with compile-time `assert` layout proofs. **Terminology invariant:** `Revision` always refers to authored scene history (`r0, r1, ...`); **epoch** refers strictly to memory reclamation epochs (EBR).

### 3.1 `Handle` (8 B) & ABA-Safe `SlabPool` (64 B)
- **`Handle` (8 B):** `[63:32] generation (32b) | [31:24] kind (8b, 1..39; 0 = KIND_NONE) | [23:0] slot_index (24b)` — supports **16.7 million live Records** per `Store` and **4.29 billion generations** before a slot tombstones.
- **ABA-Safe `SlabPool` (64 B):** Never packs ABA tags into virtual address bits (100% safe under x86-64 LA57 5-level paging and AArch64 TBI!). `free_head` packs **`(aba_gen:32 | free_slot_idx:32)`**. Guard pages use runtime `AT_PAGESZ` (4 KiB / 16 KiB / 64 KiB on AArch64 Linux) via `os_mprotect(PROT_NONE)` and atomic byte budgets (`ERR_OOM` triggers clean transaction rollback — zero kernel OOM kills, zero panics).

### 3.2 Immutable Published `Chunk`, 128 B `Revision` & 128 B `Record`
- **Strict Immutability & Safe Reclamation:** Once linked into a committed `Revision`, a `Chunk` is **strictly immutable forever**. Readers acquire `head_revision_ptr` through a 1-instruction seqlock/EBR guard (`ThreadCtx.reclaim_epoch`) to eliminate pointer-acquisition UAF races; when `Revision.refcount` drops to `0`, roots enter a deferred iterative reclamation worklist (`<= 64` chunks/tick, zero recursion, zero GC pauses; bounded by `--max-history`).
- **True O(1) `Revision` (128 B = 2 cache lines):** Holds `revision_id`, `parent_revision`, `root_trie_ptr` (64-way persistent radix trie), `name_hamt_ptr`, `output_root_ptr`, full **256-bit `scene_hash`** (32 B BLAKE3-256), `record_count`, `refcount`, `timestamp_ns`.
- **Compact 128 B `Record` (2 cache lines — 2× cache density):**
  - Header (32 B): `handle (8)`, `payload_ptr (8)`, `dep_projection_ptr (8)`, `flags (2)`, `mesh_intent (2)`, `dirty_mask (2)`, `_pad (2)`.
  - Change hashes (96 B): **6 orthogonal 128-bit BLAKE3 change hashes** (`geo_hash`, `mat_hash`, `xform_hash`, `node_hash`, `anim_hash`, `sim_hash` — 16 B each, $2^{-64}$ birthday bound), while every `Chunk.content_hash`, `Revision.scene_hash`, and `OutputRoot` provenance record keeps **full 256-bit BLAKE3**!
  - *(M1 ABI Cutover Note: Phase-0 `src/l0_abi/core.asm` keeps the scaffold struct names `RuntimeCtx`/`EpochTable`/`EpochEntry` (256 B)/`PROF_*` so existing `tests/test_kstd_smoke.asm` stays green; M1 cuts over to `ThreadCtx`/`Revision`/`Record` (128 B)/`KIND_*`/`mesh_intent` in one atomic ABI update.)*

### 3.3 W^X Bytecode Tape Verifier, Determinism & Security
- **Zero JIT:** Driver expressions and `SdfOpNode` tapes pass one shared `tape_verify.asm` (static max stack `<= 16`, no backward jumps, step bound `<= 4096`, finite-float checks), preserving strict W^X ELF64 security forever.
- **Cross-Arch Determinism (`sysv_x64` vs `aapcs64`):** No silent FMA contraction in hashed geometry/SDF/physics kernels (matching `std/simd/SPEC.md`), `-0.0 -> +0.0` canonicalization before BLAKE3 hashing, and fixed index-order parallel reductions.
- **Zero-Panic ABI & Security:** Every fallible function returns `(abi.ret0 = val_or_ptr, abi.ret1 = err_code)` (`0 = REGI_OK`, `< 0 = REGI_ERR_*`). All file/archive/network inputs obey `openat2` path confinement and streaming decompression-bomb caps ([`10` §2.1](10-simplicity-and-complexity-budget.md)).
