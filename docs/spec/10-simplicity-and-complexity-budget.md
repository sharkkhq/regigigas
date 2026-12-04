# 10 — Signature Simplicity, Complexity Ledger & Production Hardening Contracts

> **Purpose:** The governing Occam's Razor document for **Regigigas**. Co-authored after a full-suite adversarial simplification & completeness pass over [`README.md`](README.md) and [`01`](01-blender-complete-inventory.md)–[`09`](09-sdf-language-and-kyogre-runtime.md) by **GPT-6.2 Sol** and **Gemini 4 Neon**.
>
> **Guiding Rule:** *Give every operation one name, every effect one owner, every data domain one canonical substrate, and every guarantee a testable boundary.*

---

## 1. Complexity Classification Ledger (External & Internal)

### 1.1 Eliminated / Collapsed Complexity (Cut Without Losing Capability)

| Surface | Previous Spec Complexity | Simplified Signature Design | Concrete Payoff |
| :--- | :--- | :--- | :--- |
| **MCP Discovery Topics** | 65 dotted micro-topics across 3 hierarchy levels | **18 top-level domain topics (+ `root` = 19)** with direct `page:"<record>"` lookup, uniform `<= 560 o200k` page cap | 3.6× simpler discovery; 1-hop reach to any Blender or SDF feature; **0 cold tokens added** (648 baseline). |
| **Validation Profiles** | 10 caller-selected bitflags (`solid`, `surface`, `curve`, `rig`, `sim`, `nodegraph`, `timeline`, `permissive`, `sdf`, `voxel`) + duplicate lint codes | **Automatic mandatory type/operation invariants** + **3 mesh topology intents (`general`, `surface`, `solid`)** + **1 unified finding registry** | Zero caller-memorized profile bitmasks; automatic domain checks at eval/export; zero duplicate error/lint codes. |
| **SDF / Cone / Blend API** | Separate `SdfProfile` type; 6 mutually-exclusive cone modes; `avoid_mode:"clip_and_limit"`; duplicate `sdf.trace`/`implicit:"native"`; 2-slot vs N-slot material APIs; conversion-side `keep` & `storage`; `uniform:false` | One dimension-typed `Sdf<D>` (`2D`/`3D`); one orthogonal `sdf.cone(...)`; pure Avoid limiter (compose `cut` before `avoid`); unified `union`/`cut`/`intersect`/`instance`/`array`/`mirror`; automatic mixed-scene render dispatch; one N-slot material mix; export-side `require:[...]` + always-returned fidelity report | Half the external SDF API surface, strictly more composable (e.g. hollow curved rounded cone), shorter agent scripts. |
| **Sparse 3D Grid Engines** | 3 separate L2 engines: `OpenVDB 5-4-3` + `SdfBrickTree` + `VoxelBrick8x8x8` | **1 Unified 2-Level Sparse `BrickTree`** (`Root sparse spatial index -> BrickTile4x4x4 (32³) -> Typed 8³ LeafBrick` in 64 KiB `CowChunk`s); `.vdb` & `.vox` are strictly L6 I/O codecs | Eliminates ~10,000 LoC of duplicated CoW tree, DDA, and GPU upload assembly; fixes dense macro-grid blowup on sparse scenes. |
| **Rendering Pipelines** | 7 pipelines (Studio, 5-pass RGBA8 Vis-Buffer EEVEE, Cycles, Interactive SDF Tracer, Freestyle, GP Engine, Hydra) + dual day-1 GPU profiles (31-vreg & 64-vreg) | **2 Core Engines + 1 Shared Render Core** (`bsdf_core`, `ocio_lut`, `light_tree`, `tile_sched`, `denoise_atrous`, `contours`): **Studio** CPU SIMD rasterizer + SVG/Line Art and **Path Trace** Unified Mixed-Scene Wavefront (CPU SIMD + **1 Adreno-safe `<= 31` vreg GPU profile** + **Fast GI** preset). **Drawing** renders via Studio/Path Trace + Compositor FX. Optional **GPU Raster** (`FEAT_GPU_RASTER`) & RDNA-64 demoted post-M8. | Eliminates ~25,000+ LoC of fragile GPU assembly and multi-shader drift; still delivers `<= 3 ms` CPU preview, 60 FPS interactive PBR/SDF preview, and photoreal output. |
| **Graph & Tape Evaluators** | 6 separate evaluators (Geometry, Shader, Compositor, Legacy Texture, Driver VM, SDF Op-Tape) | **1 Unified `graph/` Engine** (demand eval + batch SIMD kernels + blocks for Geo/Shader/Comp/Tex) + **2 Flat Verified Tapes** (W^X Driver VM + `FieldOp` sharing `tape_verify.asm`) | ~60% of node kernels written and contract-proved once; flat tapes stay lean for GPU/120 FPS animation. |
| **Hashing & Struct Bloat** | 256 B `EpochEntry` + 4 redundant interior SDF/brick hashes + duplicate aux brick pointers | **128 B `Record`** (`32 B` header + `6 × 16 B` 128-bit BLAKE3 **change hashes**; full 256-bit BLAKE3 on `Chunk` & `Revision.scene_hash`), zero duplicate interior hashes, single aux brick table | 2× L1/L2 cache density; single source of truth for content digests. |
| **Internal Naming & Legacy Jargon** | Inherited `Main`/`Depsgraph`/`BMesh`/`RNA`/`PBVH`/`Grease Pencil`/`VSE`/`Layer A Lint`/`EpochTable` | **Project → Store → Revision → Record → Chunk**, `OutputRoot`, `EvalGraph`, `EditMesh`, `Properties`, `Brush tree`, `Drawing`, `Sequence`, `Clips`/`key curves`/`clip tracks`, `Studio`/`Path Trace`/`GPU Raster`, `Lint`/`Findings`/`Contacts`; legacy spellings normalize cleanly via Compatibility Crosswalk (`01` §12) with 0 cold token cost | Self-evident internals for systems engineers who never read Blender's C++ or Forma's papers. |

---

### 1.2 Irreducible Complexity (Essential & Isolated Behind Acyclic L0–L7 Boundaries)

These capabilities **cannot** be simplified away without breaking Blender 5.4 parity, MagicaCSG/MagicaVoxel mathematical soundness, agent token efficiency, or zero-libc bare-metal safety:

- **External Irreducible Core:**
  - The 4 MCP verbs (`eval`, `inspect`, `tx`, `export`) with closed JSON schemas, inline preview images, durable async jobs, structured error-recovery payloads, and CI-gated cold discovery (`<= 950 o200k` tokens; live scaffold baseline **648 tokens / 2,315 B**).
  - Project vs. Scene identity (`Main` holding multiple `Scene` IDs per project), workspace file-authority grants, CAS commits + atomic catalog publication + per-artifact `basis_hash` provenance, and explicit loss/fidelity reporting at format boundaries.
  - Unified `Regi-Pipe` + `graph geo|shader|comp|tex` + canonical `op()`/`get()`/`set()` reflection over a single build-time registry (`tools/gen_registry`), with deterministic Layer A craftsmanship lint + pairwise contact graph.
  - Explicit `Mesh <-> SDF <-> Voxel` coexistence boundaries (exact corner-UV/weight provenance, certified tetrahedral cage warps, rest vs. posed bind export, native SDF collision).
- **Internal Irreducible Core (`< 8 MiB` stripped W^X ELF64 per ABI, `< 5 ms` cold start):**
  - Dual-arch `sysv_x64` + `aapcs64` portable `do ... end` + `kyogre check --contracts` (with host page-size agnostic 4K/16K/64K alignment on AArch64 and SSE2 baseline + optional AVX2/FMA3 on x86-64).
  - ABA-safe `(aba_gen:32 | slot_idx:32)` `SlabPool`, immutable `CowChunk` pages, 64-way persistent radix trie `EpochTable`, EBR/seqlock epoch acquisition + iterative deferred reclamation, `.regigigas/intent.wal` crash recovery, and parallel `Depsgraph`.
  - Exact `f64` BMesh + Exact/Manifold CSG, unified `BrickTree`, exact Lipschitz-verified SDF primitives/blends (Ellipsoid, Bezier, Tapered Helix, Bishop RMF Sweep, Avoid, Exit-Bounded Woodcock Scattering, Certified Tet-Cage Warps), 2:1 balanced Adaptive Manifold Dual Contouring (`Givens QR + 3×3 SVD`), Armature/IK/29 Constraints/NLA/Slotted Actions, Bullet+SDF/Cloth/Soft/Fluid physics, Compositor (87 nodes), VSE/Tracking, Shared Render Core + Tier 0 + Tier 2 Wavefront, and native I/O (`.blend 504.13` SDNA, glTF/GLB, OBJ/STL/PLY/SPZ/VDB/VOX/3MF/PNG/EXR/QOI/SVG).

---

### 1.3 Optional / Modular Complexity (Zero Cold Cost, Opt-In Build or External Workers)

- **Progressive Warm Help & GBNF:** All 18 domain topics (LZ4-packed in RX `.rodata`, loaded only via `inspect`) and modular GBNF grammars (`inspect(query:"spec.grammar(...)")` / `regigigas spec --gbnf`).
- **Build-Time Opt-In Runtime Features:**
  - `FEAT_GPU_RASTER`: Optional GPU rasterizer (`src/l4_render/gpu_raster/`, post-M8, gated on [`sharkkhq/kyogre#13`](https://github.com/sharkkhq/kyogre/issues/13) native `R32U`/multi-MRT; `engine:"eevee"` keeps its stable alias to **Path Trace Fast GI**!).
  - `FEAT_GPU_RDNA64`: Fused 64-vreg RDNA-wide BVH4 kernels (Adreno-safe `<= 31` vreg profile already runs natively on all GPUs!).
  - `FEAT_WINDOW` / `FEAT_HTTP_PREVIEW`: Native Wayland/X11 live window (`preview/window.asm`) & embedded HTTP/WebSocket browser live viewer (`preview/browser.asm`).
- **Out-of-Process External Worker Bridges (Zero libc in core binary):**
  - FFmpeg H.264/HEVC/AV1 video/audio muxing, external USD Hydra delegates, OSL shader compilation, analytic B-Rep STEP CAD export, and optional external OIDN/OptiX denoisers — all isolated with least privilege, bounded IPC, timeouts, and explicit capability negotiation.

---

## 2. Production Hardening & Missing Foundations (Normative Contracts)

### 2.1 File Authority, Workspace Sandboxing & DoS Limits (P0)
- **Host-Granted Roots:** Each project owns a pinned read-only input root (`--workspace` / `--allow-read`) and writable artifact root, held as open Linux directory file descriptors (`dirfd`). Scripts address logical keys only.
- **Kernel-Enforced Path Confinement:** All file opens — including nested `.blend` libraries, USD arcs, glTF/OBJ/SVG/font references, UDIMs, and compositor File Output — resolve via Linux `openat2(root_dirfd, rel_path, RESOLVE_BENEATH | RESOLVE_NO_MAGICLINKS)` (with `O_NOFOLLOW` component-walk fallback). `..` escapes and symlink traversal out of root are hard errors. `run()` executes registered operations only (zero shell/network/arbitrary-script authority).
- **Streaming Resource & Decompression Caps:** Enforce hard admission & streaming limits before allocation: max script (`<= 1 MiB`), max JSON/AST/scene/SDF nesting (`<= 64` / `128` / `32`), max `out[]` batch (`<= 32`), streaming `max_uncompressed_bytes` (`<= 256 MiB` default) & expansion ratio (`<= 100x`) inside `deflate`/`lz4`/`zstd`, checked 64-bit `count * stride` multiplication against `RuntimeCtx.mem_limit_bytes`, and strict HTTP/WS preview limits (header `<= 8 KiB`, WS frame `<= 64 KiB`, `<= 8` clients, `Host`/`Origin` validation + constant-time bearer auth).

### 2.2 Structured Agent Error-Recovery Schema & MCP Lifecycle (P0)
- **Real MCP Lifecycle:** Pin MCP `2024-11-05` negotiation, echo exact caller request `id` (integer or string — never hardcoded `0` outside the CI discovery fixture), handle EOF/cancellation/backpressure cleanly, and default to one dedicated process per trust boundary.
- **Unified Tool Error Envelope (`isError: true`):**
  ```json
  {
    "rev": "r17", "rev_hash": "<hex>", "committed": false, "rollback": "savepoint", "tx": "t4",
    "error": {
      "code": "UNKNOWN_ARGUMENT", "phase": "typecheck",
      "message": "bevel() has no argument 'widht'.",
      "at": {"source": "src", "start": 29, "end": 34},
      "hint": "Use width:.", "suggestions": ["width"]
    }
  }
  ```
  - `rollback` is `"none" | "savepoint" | "transaction"`; `at.source` identifies `src`, `query`, `spec`, or `out[i]` with UTF-8 byte offsets; `suggestions` are ranked deterministically from the authorized registry (never silently applied). Late export failure returns `committed: true, rollback: "none"` plus `outputs[]`. Optional caller `idempotency_key` alongside `base` enables exact replay of lost responses.

### 2.3 Projects vs. Scenes & Authoring Affordances (P1)
- **Project vs. Scene:** One **Project** per MCP connection owns roots, `Main` IDs, revisions, catalog, and jobs. Inside a Project, **`Scene (SC)`** is a first-class value (`scene.use("Name")`, supporting Blender New / Copy Settings / Linked Copy / Full Copy, VSE scene strips, and MagicaCSG Multiple Projects). Queries, renders, jobs, and preview leases bind explicitly to `(project, scene, view_layer, frame)`.
- **MagicaCSG/MagicaVoxel Affordances:** Reusable camera orbit/turntable preset (`view: "quad|front|back|right|left|top|iso|turntable"`), pinned image reference planes (`empty(image:load(...), visible_render:false)`), group FK via ordinary parent/group transforms (no extra solver), and complete `.vox` `MATL` mapping (`diffuse`, `metal`, `glass`, `emit`, `cloud` -> Principled/OpenPBR + Scattering Medium) plus voxel edit selectors (attach/erase/fill/region/color/face/palette remap).

### 2.4 Bare-Metal Epoch Reclamation, WAL Crash Recovery & Cross-Arch Determinism
- **Safe Epoch Acquisition & Non-Recursive Reclamation:** Guard `acquire_head_epoch()` with a 1-instruction seqlock/rwlock (or QSBR/EBR via `RuntimeCtx.active_epoch`) to eliminate the load-then-`refcount++` UAF race. Bound undo history via `--max-history` (default 256) + explicit pinned bookmarks. When any `EpochTable.refcount` hits `0`, enqueue onto a deferred reclamation worklist drained iteratively (`<= 64` chunks/tick, zero recursion, zero GC pauses).
- **Crash-Durable `.regigigas/` Staging:** Acquire `flock` on `.regigigas/lock`. Journal batch outputs in `.regigigas/intent.wal` (`std/storage/wal.asm` + `crc32c`: `PREPARED -> COMMITTED -> APPLIED`) with strict durability ordering: `fsync(staged_blob) -> fsync(stage_dir) -> renameat2 -> fsync(target_dir)`. Startup truncates torn tails, deletes un-committed stages, and idempotently replays `COMMITTED` aliases.
- **Cross-Arch Determinism & Page Sizes (`sysv_x64` vs `aapcs64`):**
  - Forbid silent FMA contraction in all hashed geometry/SDF/physics kernels (matching `std/simd/SPEC.md`); reserve hardware FMA for non-hashed rendering/denoising.
  - Canonicalize `-0.0 -> +0.0` and reject NaN/Inf before BLAKE3 hashing; use fixed index-order parallel reductions everywhere.
  - Query `AT_PAGESZ` (4 KiB / 16 KiB / 64 KiB on AArch64 Linux) at `_start` for `SlabPool` guard pages instead of hardcoding `4096` for AArch64 hosts!
- **Single-Source Build-Time Registry Codegen (`tools/gen_registry`):** Compiles declarative `registry/*.toml` into (a) `src/l5_lang/gen_topics.asm` (LZ4 `.rodata` + 24 B stride / 8 B aligned index, CI-gated `<= 560` tokens/page), (b) `gen_gbnf.asm`, and (c) `gen_ops.asm` + `gen_properties.asm` + `REGISTRY_SHA256` — guaranteeing zero drift across docs, grammar, and compiled assembly.
