# 02 — Forma Agent-First Findings & Scaling Axioms for Regigigas

> **Provenance:** Source-verified audit of the local `forma/` reference repository by **GPT-6.2 Sol**, synthesized with Regigigas's full-Blender-parity requirements.

---

## 1. Why Forma Beats `bpy` for AI Agents (Measured Evidence)

Forma replaces Blender's desktop-centric `bpy` scripting loop with four compounding mechanisms:

1. **Intent over UI state & brittle indices:** `name = primitive(...) | op(...)` eliminates object/edit-mode switching, active-object context bugs, and fragile integer vertex/edge indices. Semantic selectors (`vertical`, `top_rim`, `sharp`, `"tag:top"`, `max_z`) resolve dynamically against current geometry. Batching (`cut(cyl(...), at=[...])`) lets the kernel partition disjoint cutters automatically.
2. **Fail-fast invariant gate at the mutation boundary:** `eval(strict=true)` validates every named part on commit (half-edge manifoldness, winding consistency, vertex manifoldness, finite coords, compactness, self-intersection) and auto-rolls back the entire script + scalars + units on failure. Invalid intermediate geometry never corrupts the scene.
3. **Dense, deterministic evidence instead of blind edits:** Compact text observations (`~85–166` tokens) return `V`, `F`, `WT`, `NM`, `B`, Euler genus `g`, `vol`, `bbox`, `size`, semantic tags, and explicit query answers (`section()`, `clearance()`). Deterministic Layer A craftsmanship lint + pairwise assembly contact graph (`INTERSECTING`, `CONTACT`, `NEAR_GAP`, `DISJOINT`) catches structural mistakes with zero extra tokens on clean builds.
4. **Batched 1-turn loop & minimal cold schema:** Only **4 MCP tools** (`eval`, `inspect`, `tx`, `export`), fused `eval(out=[...])` (build + render + export in one call), on-demand progressive disclosure (`inspect(topic=...)`), and a ~2.8 ms zero-GPU 4-view (`quad`) studio PNG rasterizer + 1200×900 SVG drafter.

**Measured benchmark takeaways from `forma/`:**
- **3.49× fewer completion tokens** (up to **15.5×** on single tasks) and **2.30× fewer total API tokens** vs. stock headless Blender 5.3 `bpy` across 12 models / 9 labs.
- **100/100 pass rate** on Forma's 100-scene stress matrix with **52.2% fewer MCP response tokens** (delta-first `observe()` saves **77.8%** on incremental edits; single-part `inspect(part=...)` saves **82.4%**).
- **6.0 → 1.0 median MCP tool turns** via fused `eval(out=[...])` (7 → 4 on complex >=3-part assemblies).

---

## 2. Sharp Engineering Lessons (Edge Cases Found in Forma's Implementation)

Auditing Forma's actual Rust & JS code uncovered six subtle traps that **Regigigas must fix by design**:

| Finding in Forma | Root Cause | Regigigas Design Fix |
| :--- | :--- | :--- |
| **Schema budget drift** | Live serialized `tools/list` measured **808 `o200k` tokens** (2,433 B) vs. documented `<800` gate. | CI-gate the exact byte-serialized `tools/list` JSON emitted by the compiled `./regigigas mcp` binary under `o200k` tokenization. |
| **Global `sync:` staleness bit** | One `last_rendered_rev` and one `last_exported_rev` for the whole scene; rendering part A marks assembly B "fresh". | Track **per-artifact provenance** `(artifact_key, target, view/frame, engine, rev_hash)` so staleness is exact. |
| **Summary-only diff blindness** | `observe()` compares `{V, F, components, vol, bbox}` tolerances, so material-only or subtle normal/UV edits can appear "unchanged". | Track **6 orthogonal per-ID BLAKE3 dirty-diff hashes** (`geo`, `mat`, `xform`, `node`, `anim`, `sim`) directly from Regigigas's CoW Depsgraph. |
| **Non-atomic fused `eval(out=[...])`** | `observe()` runs *before* `out[]`, and state commits *before* export, so stale flags appear alongside fresh exports and export failures leave partial files. | Commit scene + output intent -> stage blobs -> atomically publish `CatalogRoot` -> compute final `observe()` *after* publication (reporting split outcome cleanly if export fails). |
| **O(N) snapshot metadata cloning** | `Arc<PolyMesh>` buffers are shared, but `BTreeMap` & undo stack are cloned per transaction. | Use persistent 64-way radix trie `EpochTable` & immutable `CowChunk` pages in Kyogre assembly for true O(1) snapshots. |
| **Solid-only strictness** | Watertight manifold solid validation rejects valid non-solid Blender assets (cloth sheets, hair curves, Grease Pencil strokes, point clouds, open architectural shells). | **Automatic mandatory type/operation invariants** + **3 explicit mesh topology intents (`general`, `surface`, `solid`)** ([`10`](10-simplicity-and-complexity-budget.md)). |

---

## 3. Scaling Forma's Minimality to 100% of Blender

Forma covers static polyhedral CAD/mesh modeling, leaving out Sculpt, Geometry Nodes, Shader Nodes, Cycles/EEVEE, Armatures/Animation/NLA/Drivers, Physics/Simulations, Volumes/VDB, Grease Pencil, Compositor, VSE, Tracking, SDF/Voxels, and Live Preview.

Regigigas bridges the entire gap **without bloating the agent's cold context window** via five scaling laws:

1. **Preserve exactly 4 core MCP verbs** (`eval`, `inspect`, `tx`, `export`), keeping `tools/list` strictly **`<= 950 o200k` tokens cold** (live scaffold baseline: **648 tokens / 2,315 B**).
2. **Flat 1-Hop Progressive Disclosure (`inspect(topic=..., page=...)`):** Keep only the universal core language & modeling grammar in `eval`'s cold description (**272 tokens** live, ceiling `<= 480`). Load all **18 domain topics** (+ `root`, `<= 560` tokens/page) strictly on demand — zero base-prompt tax!
3. **One Unified Procedural Graph IR:** Geometry Nodes, Shader Nodes, Texture Nodes, and Compositor Nodes share ONE compact textual graph syntax (`graph <kind> <name> { ... }`) and ONE typed binary DAG/field engine — eliminating 4× syntax duplication for agents.
4. **Explicit Budgets for Heavy Jobs:** Long path-traced Cycles renders, Mantaflow fluid bakes, and QuadriFlow remeshes run as bounded, revision-tagged jobs with progress/cancellation and fast low-sample draft previews before final quality.
5. **Out-of-Band Live Preview Channel:** Humans watch the agent work in real time via a dedicated native Wayland/X11 window OR local WebSocket/HTTP viewport server subscribed to committed scene revisions & active render tiles — adding **0 tokens** to the agent's MCP stream!
