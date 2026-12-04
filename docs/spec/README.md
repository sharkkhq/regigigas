# Regigigas Master Specification

> **Full Blender 5.4.0 Alpha functionality — reimagined as an agent-first, minimal, token-efficient 3D creation runtime written 100% in portable Kyogre assembly.**

## Specification Index

| Document | Title | Summary |
| :--- | :--- | :--- |
| [`01-blender-complete-inventory.md`](01-blender-complete-inventory.md) | Exhaustive Blender 5.4.0 Inventory | Zero-omission source-verified catalog of all 39 IDs, 7 GeometrySet components, 85 modifiers, 291 Geometry Nodes, 101 Shader Nodes, 87 Compositor Nodes, Cycles/EEVEE/Workbench/Freestyle/Hydra, Rigging/Slotted Actions/29 Constraints/NLA, Physics/Sim, VSE, Tracking, and I/O. |
| [`02-forma-agent-first-findings.md`](02-forma-agent-first-findings.md) | Forma Agent-First Findings | Measured token/turn/pass-rate axioms from `forma/`, 6 implementation edge cases fixed by design in Regigigas, and scaling laws for full Blender parity. |
| [`03-agent-first-mcp-and-verification.md`](03-agent-first-mcp-and-verification.md) | MCP Protocol, Progressive Disclosure & Verification | Minimal 4-tool MCP server (`<= 950 o200k` CI-gated cold schema), 62 hierarchical progressive-disclosure topics, atomic transactions + jobs, 8 domain strictness profiles, 6-hash delta-first `observe()`, per-artifact `sync:`, and full-Blender Layer A lint + contact graph. |
| [`04-regi-language-spec.md`](04-regi-language-spec.md) | `Regi-Pipe` & `Regi-IR` Unified Language | Declarative pipe modeling, unified `graph geo\|shader\|comp\|tex` syntax (with `repeat`/`sim`/`foreach`/`closure`/`bundle`/`list`/`bake`), non-destructive modifiers, sculpt/UV/VDB/GP, rigging/animation/drivers, physics, scene/VSE/tracking/I/O, and single-table modular GBNF constrained decoding. |
| [`05-rendering-and-live-preview.md`](05-rendering-and-live-preview.md) | Headless Rendering & Real-Time Live Preview | Three-tier renderer (Tier 0 CPU SIMD Studio/Workbench, Tier 1 Visibility-Buffer EEVEE-class Kyogre GPU rasterizer, Tier 2 Adreno-safe & RDNA-wide Wavefront Cycles-class path tracer) + zero-token dual-mode Live Preview (native Wayland/X11 & pure-assembly HTTP/WebSocket browser viewport). |
| [`06-kyogre-assembly-architecture.md`](06-kyogre-assembly-architecture.md) | Pure Kyogre Assembly Systems Architecture | Dual-arch `sysv_x64`+`aapcs64` W^X ELF64 spine, `pin rt`, acyclic Layers 0–7, ABA-safe `SlabPool`, true O(1) persistent 64-way radix trie `EpochTable`, immutable `CowChunk` pages, 256 B `EpochEntry`, bytecode driver VM, and pure-core vs. optional external codec worker boundaries. |
| [`07-kyogre-stdlib-gaps-and-roadmap.md`](07-kyogre-stdlib-gaps-and-roadmap.md) | Kyogre `std/` Gap Matrix, `lib/kstd/` & M0–M10 Roadmap | Symbol-verified audit of `~/Projects/kyogre/std/`, local `lib/kstd/` polyfills, curated upstream `sharkkhq/kyogre` stdlib feature issues, and M0–M10 phased build & oracle parity plan. |
| [`08-sdf-voxel-toolkit-and-pipeline.md`](08-sdf-voxel-toolkit-and-pipeline.md) | Native SDF & Voxel Toolkit & Authoring Coexistence | Complete MagicaCSG (25 features incl. Multiple Projects) + MagicaVoxel (`VOX-01`) capability contract, reconciled Lipschitz-verified mathematics, and full Mesh ↔ SDF ↔ Voxel coexistence preserving UVs/UDIMs, textures, wraps, Armatures/skinning/animations, modifiers, and native SDF physics collision. |
| [`09-sdf-language-and-kyogre-runtime.md`](09-sdf-language-and-kyogre-runtime.md) | SDF/Voxel `Regi-Pipe`, Zero-Cold-Token MCP & Kyogre Runtime | End-to-end `Regi-Pipe` SDF/Voxel recipes, verified 648-token / 0-cold-token MCP integration, unified 2-level sparse `BrickTree` & 64 KiB `CowChunk` provenance structs, Interactive SDF Path Tracer + exit-bounded Woodcock scattering, and 2:1 balanced Adaptive Manifold Dual Contouring. |
| [`10-simplicity-and-complexity-budget.md`](10-simplicity-and-complexity-budget.md) | **Signature Simplicity & Complexity Ledger** | Master Occam's Razor ledger separating Eliminated/Collapsed, Irreducible, and Optional complexity + normative P0/P1 production contracts (file authority/sandboxing, structured error recovery, Project vs. Scene, EBR reclamation, WAL crash recovery, cross-arch determinism, registry codegen). |

---

## Core Design Budgets (Release Gates)

| Metric | Target Gate | Scope |
| :--- | :--- | :--- |
| **Cold MCP `tools/list` Budget** | `<= 950` `o200k_base` tokens (live x86-64 scaffold: **648 tokens / 2,315 B**) | Serialized JSON-RPC discovery envelope (`id:0`, 4 tools; **0 tokens added** by SDF/Voxel) |
| **Cold `eval.description` Budget** | `<= 480` `o200k_base` tokens (live x86-64 scaffold: **272 tokens**) | Decoded UTF-8 string |
| **Progressive Topic Page Budget** | `<= 560` `o200k_base` tokens per page (**18 domain topics + `root` = 19**, LZ4-packed in `.rodata`) | 1-hop reach (`page:"<record>"`), zero cold-prompt cost for specialist domains |
| **Passive Live Preview MCP Cost** | **0 tokens / 0 bytes** on MCP stdio | Out-of-band lock-free telemetry ring + `eventfd2` (explicit `preview(...)` cue costs only its script tokens) |
| **Transaction Snapshot Overhead** | **O(1)** (`< 1 us`, **128 B `EpochTable`** + atomic refcount) | Zero map or geometry cloning |
| **Tier-0 512×512 Quad Studio PNG** | `<= 3.0 ms` (rasterize + SSAO-lite + PNG encode) | Zero-GPU CPU SIMD (SSE2 baseline + AVX2/FMA3 / NEON) |
| **Pure-Kyogre Core Binary Size** | `< 8 MiB` stripped W^X ELF64 per ABI (`sysv_x64`, `aapcs64`) | Zero libc, zero runtime dependencies |
| **Cold Process Startup** | `< 5.0 ms` to MCP `initialize` ready / CLI dispatch | Native Linux x86-64 / AArch64 |
| **Static Verification** | 100% `kyogre check --target sysv_x64,aapcs64 --contracts` `PROVEN` | Every module in `src/` and `lib/kstd/` |

---

## Multi-Model Co-Design & Cross-Review Synthesis

This specification was authored collaboratively by **GPT-6.2 Sol** and **Gemini 4 Neon** across two parallel research passes, a parallel co-design pass, and an adversarial cross-review pass. Key design conflicts caught and resolved *before* implementation:

1. **Multi-file 1-turn `eval(out:[...])` + Atomic Catalog:** Preserved Forma's 1-turn `out: ["preview.png", "part.glb"]` ergonomics for workspace-relative keys via staging + atomic `CatalogRoot` swap + `renameat2` aliases backed by the durable intent log, while allowing explicit per-artifact status reporting for cross-filesystem destinations.
2. **Inline MCP `image` Blocks for Multimodal Agents:** `content[0]` carries the compact UTF-8 JSON text response; `content[1..N]` stream base64 MCP `image` blocks for preview PNGs (`<= 512 KiB`, `inline: true` default) directly via `std/enc/codec.asm` with zero heap duplication.
3. **6 Orthogonal Per-ID BLAKE3-256 Hashes (256 B Cache-Aligned `EpochEntry`):** Reconciled `geo_hash`, `mat_hash`, `xform_hash`, `node_hash`, `anim_hash`, `sim_hash` on every `EpochEntry` (`64 B header + 192 B hashes = 256 B`), moving `scene_hash` (256-bit Merkle root) to `EpochTable`/`CatalogRoot`.
4. **Tier 1 Visibility-Buffer Fixed for Kyogre `ShaderIr`:** Eliminated `u32 -> f32` precision loss on `RGBA8 UNORM` `MRT0` via bit-exact 4-byte channel packing + `draw_batch_id` remapping (no 65k triangle cap!), and moved deferred PBR texture sampling to a full-screen fragment pass (matching Kyogre's fragment-only `sample2d`).
5. **Tier 2 Wavefront LDS & Cancellation Safety:** Pinned workgroup size (`32`/`64` lanes) for the 32-entry LDS BVH2 stack (`4–8 KiB`), added global `buf2` spill fallback for BVH depth > 32, and enforced fence-gated GPU buffer reclamation on job cancel.
6. **Memory / ABA / Telemetry Safety:** Replaced pointer-bit ABA tagging (unsafe on LA57/TBI) with 64-bit `(aba_gen:32 | slot_idx:32)` pool indices; enforced strict immutability of published `CowChunk`s; decoupled Live Preview from ring-owned refcounts using bounded viewer leases with sequence-gap resync.
7. **Core Binary vs. Optional External Codec Workers:** Kept core Regigigas 100% pure Kyogre assembly while cleanly scoping optional out-of-process worker bridges (FFmpeg H.264/HEVC/AV1, external Hydra delegates, OSL compilation) behind versioned capability contracts.
