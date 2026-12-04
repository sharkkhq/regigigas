# Regigigas Master Specification

> **Full Blender 5.4.0 Alpha functionality — reimagined as an agent-first, minimal, token-efficient 3D creation runtime written 100% in portable Kyogre assembly.**

## Specification Index

| Document | Title | Summary |
| :--- | :--- | :--- |
| [`01-blender-complete-inventory.md`](01-blender-complete-inventory.md) | Exhaustive Blender 5.4.0 Inventory | Zero-omission source-verified catalog of all 39 IDs, 7 GeometrySet components, 85 modifiers, 291 Geometry Nodes, 101 Shader Nodes, 87 Compositor Nodes, Cycles/EEVEE/Workbench/Freestyle/Hydra, Rigging/Slotted Actions/29 Constraints/NLA, Physics/Sim, VSE, Tracking, and I/O. |
| [`02-forma-agent-first-findings.md`](02-forma-agent-first-findings.md) | Forma Agent-First Findings | Measured token/turn/pass-rate axioms from `forma/`, 6 implementation edge cases fixed by design in Regigigas, and scaling laws for full Blender parity. |
| [`03-agent-first-mcp-and-verification.md`](03-agent-first-mcp-and-verification.md) | MCP Protocol, Progressive Disclosure & Verification | Minimal 4-tool MCP server (`<= 950 o200k` CI-gated cold schema, live 648), 18 flat domain topics (+ `root`, `<= 560` tok/page), atomic CoW `Revision` + WAL + `OutputRoot` + jobs, automatic domain invariants + 3 mesh topology intents, 6-category delta-first `observe()`, per-artifact `sync:`, and unified `Lint` + `Contacts`. |
| [`04-regi-language-spec.md`](04-regi-language-spec.md) | Regigigas Script & Model IR Unified Language | Declarative pipe modeling, unified `graph geo\|shader\|comp\|tex` syntax (with `repeat`/`sim`/`foreach`/`closure`/`bundle`/`list`/`bake`), non-destructive modifiers, sculpt/UV/fields/drawing/sequence, rigging/animation/drivers, physics, I/O, alias crosswalk, and single-table modular GBNF constrained decoding. |
| [`05-rendering-and-live-preview.md`](05-rendering-and-live-preview.md) | Headless Rendering & Real-Time Live Preview | 2 core engines + 1 shared render core (`Studio` CPU SIMD + SVG/Line Art; `Path Trace` Unified Mixed-Scene Wavefront CPU + Adreno-safe GPU + Fast GI; optional `GPU Raster` & RDNA-64) + zero-token passive Live Preview (`preview/{events,window,browser}`). |
| [`06-kyogre-assembly-architecture.md`](06-kyogre-assembly-architecture.md) | Pure Kyogre Assembly Systems Architecture | Dual-arch `sysv_x64`+`aapcs64` W^X ELF64 spine, `pin rt` (`ThreadCtx`), acyclic Layers 0–7, ABA-safe `SlabPool`, `Project → Store → Revision (128 B) → Record (128 B) → Chunk`, `EvalGraph`, `EditMesh`, unified `BrickTree`, EBR reclamation, cross-arch determinism, and pure-core vs. optional external worker boundaries. |
| [`07-kyogre-stdlib-gaps-and-roadmap.md`](07-kyogre-stdlib-gaps-and-roadmap.md) | Kyogre `std/` Gap Matrix, `lib/kstd/` & M0–M10 Roadmap | Symbol-verified audit of `~/Projects/kyogre/std/`, local `lib/kstd/` polyfills, curated upstream `sharkkhq/kyogre#5`–`#20` stdlib feature issues, and M0–M10 phased build & oracle parity plan. |
| [`08-sdf-voxel-toolkit-and-pipeline.md`](08-sdf-voxel-toolkit-and-pipeline.md) | Native SDF & Voxel Toolkit & Authoring Coexistence | Complete MagicaCSG (24 SDF capabilities) + MagicaVoxel (`VOX-01`) contract, reconciled Lipschitz-verified mathematics, and full Mesh ↔ SDF ↔ Voxel coexistence preserving UVs/UDIMs, textures, wraps, Armatures/skinning/animations, modifiers, and native SDF physics collision. |
| [`09-sdf-language-and-kyogre-runtime.md`](09-sdf-language-and-kyogre-runtime.md) | SDF/Voxel Regigigas Script, Zero-Cold-Token MCP & Kyogre Runtime | End-to-end Regigigas script SDF/Voxel recipes, verified 648-token / 0-cold-token MCP integration, unified 2-level sparse `BrickTree` (`VolumeRef`, `DistanceField`, `FieldOp`, `WarpCage`, `SurfaceRef`, `SurfaceBrick`, `RayInstance`), `Path Trace` SDF + exit-bounded scattering, and `to_mesh.asm` 2:1 balanced MDC. |
| [`10-simplicity-and-complexity-budget.md`](10-simplicity-and-complexity-budget.md) | **Signature Simplicity & Complexity Ledger** | Master Occam's Razor ledger separating Eliminated/Collapsed, Irreducible, and Optional complexity + canonical rebranding + normative P0/P1 production contracts (file authority/sandboxing, structured error recovery, Project vs. Scene, EBR reclamation, WAL crash recovery, cross-arch determinism, registry codegen). |

---

## Core Design Budgets (Release Gates)

| Metric | Target Gate | Scope |
| :--- | :--- | :--- |
| **Cold MCP `tools/list` Budget** | `<= 950` `o200k_base` tokens (live x86-64 scaffold: **648 tokens / 2,315 B**) | Serialized JSON-RPC discovery envelope (`id:0`, 4 tools; **0 tokens added** by SDF/Voxel) |
| **Cold `eval.description` Budget** | `<= 480` `o200k_base` tokens (live x86-64 scaffold: **272 tokens**) | Decoded UTF-8 string |
| **Progressive Topic Page Budget** | `<= 560` `o200k_base` tokens per page (**18 domain topics + `root` = 19**, LZ4-packed in `.rodata`) | 1-hop reach (`page:"<record>"`), zero cold-prompt cost for specialist domains |
| **Passive Live Preview MCP Cost** | **0 tokens / 0 bytes** on MCP stdio | Out-of-band lock-free `PreviewEvent` ring + `eventfd2` (explicit `preview(...)` cue costs only its script tokens) |
| **Transaction Snapshot Overhead** | **O(1)** (`< 1 us`, **128 B `Revision`** + atomic refcount) | Zero map or geometry cloning |
| **Studio 512×512 Four-View PNG** | `<= 3.0 ms` (rasterize + SSAO-lite + PNG encode) | Zero-GPU CPU SIMD (SSE2 baseline + AVX2/FMA3 / NEON) |
| **Pure-Kyogre Core Binary Size** | `< 8 MiB` stripped W^X ELF64 per ABI (`sysv_x64`, `aapcs64`) | Zero libc, zero runtime dependencies |
| **Cold Process Startup** | `< 5.0 ms` to MCP `initialize` ready / CLI dispatch | Native Linux x86-64 / AArch64 |
| **Static Verification** | 100% `kyogre check --target sysv_x64,aapcs64 --contracts` `PROVEN` | Every module in `src/` and `lib/kstd/` |

---

## Multi-Model Co-Design & Cross-Review Synthesis

This specification was authored collaboratively by **GPT-6.2 Sol** and **Gemini 4 Neon** across four multi-model research, co-design, adversarial cross-review, Occam's-Razor simplification, and rebranding passes. Key design breakthroughs locked before implementation:

1. **Signature Simplicity & Native Naming ([`10`](10-simplicity-and-complexity-budget.md), [`01` §12](01-blender-complete-inventory.md)):** Collapsed 65 dotted micro-topics → **18 flat domain topics (+ `root`)**, 10 caller-selected validation profiles → **automatic domain invariants + 3 mesh intents**, 3 sparse 3D grid engines → **1 unified 2-level sparse `BrickTree`**, 7 renderers → **2 core engines (`Studio`, `Path Trace`) + 1 shared render core** (optional `GPU Raster` & RDNA-64 post-M8), and 6 graph evaluators → **1 unified `graph/` + 2 verified flat tapes** — all under crisp Regigigas-native internals (`Project → Store → Revision → Record → Chunk`, `EvalGraph`, `EditMesh`, `Properties`, `Drawing`, `Sequence`, `Clips`, `Lint`/`Contacts`) with full Blender/Forma/MagicaCSG alias compatibility.
2. **Multi-File 1-Turn `eval(out:[...])` + Inline MCP Images + WAL Crash Recovery:** Preserves Forma's 1-turn path shorthand (`out: ["preview.png", "part.glb"]`) alongside full `save()`/`run()` recipes, streams inline MCP `image` blocks (`<= 512 KiB`) with zero heap duplication, enforces `openat2(RESOLVE_BENEATH)` workspace confinement, and recovers `.regigigas/stage/` cleanly via `.regigigas/intent.wal` (`std/storage/wal.asm`).
3. **128 B `Record` + Full 256-Bit `Chunk` Merkle Roots:** Six orthogonal 128-bit BLAKE3 **change hashes** (`geo`, `mat`, `xform`, `node`, `anim`, `sim` = 96 B + 32 B header = **128 B**) give 2× cache density with zero duplicate interior hashes, while every `Chunk`, `Revision.scene_hash`, and `OutputRoot` keeps full 256-bit BLAKE3.
4. **Native MagicaCSG/MagicaVoxel Coexistence (`08`, `09`):** `DistanceField` and `VoxelGrid` live as tagged `VolumeRef` payloads inside `KIND_VOLUME` (keeping all 39 `Record` kinds untouched). Compact `8 B/voxel` `SurfaceRef` bricks (`15` × `SurfaceBrick` per 64 KiB `Chunk`) preserve razor-sharp corner UVs/UDIMs/weights across tri-mesh-to-SDF conversions; certified `WarpCage`s (~16 vregs on Adreno) enable animated Lattice/Shrinkwrap/Armature warps; exit-bounded Woodcock tracking eliminates air-gap tunneling in Scattering Materials.
5. **Memory, Reclamation, Determinism & Hardware Safety:** LA57/TBI-safe `(aba_gen:32 | slot_idx:32)` `SlabPool` with runtime `AT_PAGESZ` guards; EBR/seqlock safe `Revision` acquisition + non-recursive deferred reclamation; bounded viewer leases on the out-of-band `PreviewEvent` ring; cross-arch `sysv_x64`/`aapcs64` FP determinism; and isolated external workers (FFmpeg, Hydra, OSL, B-Rep STEP).
