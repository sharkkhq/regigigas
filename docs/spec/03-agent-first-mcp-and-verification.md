# 03 — Agent-First MCP Protocol, Progressive Disclosure, Transactions & Verification

> **Baseline:** Full functional coverage of Blender `5.4.0 alpha` (SDNA `504.13`, [`01-blender-complete-inventory.md`](01-blender-complete-inventory.md)) delivered through a Forma-minimal agent interface ([`02-forma-agent-first-findings.md`](02-forma-agent-first-findings.md)). Reconciled across **GPT-6.2 Sol** and **Gemini 4 Neon**.

---

## 1. Minimal 4-Tool MCP Surface (`regigigas mcp`)

`regigigas mcp` serves newline-delimited UTF-8 JSON-RPC 2.0 over stdio (`initialize`, `notifications/initialized`, `ping`, `tools/list`, `tools/call`). It advertises a fixed 4-tool catalog with no `listChanged`, resources, prompts, or unsolicited progress chatter.

### 1.1 Exact Tool Schemas

| Tool | Properties (`additionalProperties: false`) | Purpose |
| :--- | :--- | :--- |
| **`eval`** | `src` *(required, string)*, `tx?` *(string)*, `base?` *(string)*, `out?` *(string[])*, `inline?` *(bool, default `true`)* | Execute a `Regi-Pipe` script transactionally (auto-rollback on commit-gate failure). Without `tx`, atomically commits against head (or asserted `base`) and executes optional fused `out[]` recipes in 1 turn. With `tx`, executes as a savepoint inside an explicit transaction (`base`/`out` forbidden). |
| **`inspect`** | `oneOf`: `topic` \| `id` \| `job` \| `since` \| `query`; optional `page?`, `rev?`, `tx?` | Read-only inspection: load progressive-disclosure topic pages (`topic:"root"` for index), drill into one ID (`id`), poll an async job (`job`), fetch a delta (`since`), or evaluate a pure query (`query`, e.g. `observe()`, `lint()`, `clearance(a,b)`). Mutates nothing. |
| **`tx`** | `action` *(required: `"begin"\|"commit"\|"abort"\|"restore"\|"cancel"`)*, `tx?`, `rev?`, `job?`, `out?`, `inline?` | Explicit O(1) CoW transaction control, history restore (undo/redo by creating a new revision pointing to a historical root), and cooperative async job cancellation. |
| **`export`** | `spec` *(required, string)*, `rev?` *(string)*, `inline?` *(bool, default `true`)* | Run a single `save(...)` or `run(...)` recipe against head or pinned `rev`. Fast recipes complete inline; heavy renders/bakes/remeshes return a durable `job` handle immediately. Never mutates authored scene state. |

### 1.2 Cold Token Budget & CI Byte-Artifact Gate
- **Total cold `tools/list` response ceiling:** `<= 950` `o200k_base` tokens (exact serialized JSON-RPC line + LF for `{"jsonrpc":"2.0","id":0,"method":"tools/list"}`).
- **Decoded `eval.description` budget:** Target **380–420 tokens** (hard ceiling **480 tokens**) — dense enough for agents to zero-shot standard `Regi-Pipe` modeling, selectors, queries, basic graphs, and `out[]` on turn 1 without paying a mandatory cold `inspect(topic:"root")` round-trip, while keeping the entire `tools/list` response ~760–820 tokens (comfortably below 950).
- **CI Gate:** Launch the compiled `./regigigas` binary on each target ABI (`sysv_x64`, `aapcs64`), send `initialize` -> `notifications/initialized` -> `tools/list`, capture `tools-list.ndjson`, verify exact byte match with the normative fixture, and verify `len(o200k_base.encode_ordinary(raw)) <= 950` and `eval.description <= 480` using pinned `tiktoken==0.8.0` (SHA-256 `446a9538cb6c348e3516120d7c08b09f57c36495e2acfffe59a5bf8b0cfb1a2d`).

### 1.3 Response Envelope & Inline Multimodal Image Blocks
- Protocol errors use JSON-RPC `error`; semantic/validation/execution failures return MCP `isError: true`.
- `content[0]` is always one compact UTF-8 JSON `text` item containing `{rev, rev_hash, observation, outputs?, job?, error?}` (zero duplicate `structuredContent`).
- When an `eval(out:[...])`, `tx(action:"commit", out:[...])`, or `export` produces a preview image (`png`/`webp`/`jpg`, `<= 512 KiB`) and `inline != false`, Regigigas appends inline MCP `image` blocks (`content[1..N]`, `{"type":"image","mimeType":"image/png","data":"<base64>"}`), streamed directly into the stdout write buffer via `std/enc/codec.asm` (`base64_encode`) with zero intermediate heap copy. Heavy formats (EXR, video, multi-frame sequences) default `inline: false` and return artifact keys/paths.

---

## 2. Atomic 5-Step Transaction, Output Publication & Async Jobs

Authored state lives in immutable O(1) `EpochTable` snapshots over persistent 64-way radix tries and refcounted `CowChunk` pages ([`06-kyogre-assembly-architecture.md`](06-kyogre-assembly-architecture.md)).

1. **Validate:** Parse & type-check `src` and every `out[]` recipe. Resolve affected dependency closure (including unchanged consumers). Evaluate all active commit validation profiles (§4). A failed implicit `eval` discards its private candidate in O(1); a failed explicit `tx` savepoint rolls back only that call while keeping the transaction open.
2. **Commit:** CAS head against expected `base`/`rev` (never silently rebases; explicit `base` enables idempotent retry after lost responses). Atomically publish the new `EpochTable` root + durable output intent record.
3. **Stage & Execute Outputs (`out[]`):**
   - *Workspace-relative keys (default for 1-turn `out: ["preview.png", "part.glb"]`):* Write content-addressed blobs into `.regigigas/stage/<tx_id>/`, verify digests & formats, atomically publish one `CatalogRoot` covering all keys and provenance, then materialize same-filesystem workspace paths via `renameat2` backed by the durable intent log for crash replay.
   - *External / cross-filesystem paths:* Allowed in batched `out[]` with explicit per-artifact `status: "ok"|"failed"` provenance unless the caller asserts `atomic_paths: true` (in which case cross-FS multi-path batches are rejected at admission).
4. **Record Provenance:** Update the per-artifact catalog atomically. A late export failure leaves the committed scene (`committed: true`, `rev`, `rev_hash`) and prior catalog intact and reports the split outcome unambiguously.
5. **Observe:** Compute the final delta-first `observation` *after* output publication from the pinned `(rev, CatalogRoot)` pair so `sync:` reflects the exact published state (fixing Forma's pre-export stale-line bug).

### 2.1 Asynchronous Job Lifecycle
Heavy compute recipes (`cycles` high-spp renders, Mantaflow/VDB bakes, QuadriFlow remesh, VSE video encodes, or any recipe exceeding the interactive latency/memory budget) automatically return a durable `job` handle:
- States: `queued -> running -> publishing -> succeeded | failed | cancelled`.
- Workers **refcount-pin** their committed read-only `EpochTable` snapshot at admission and run lock-free while the agent continues editing subsequent revisions.
- Poll via `inspect(job:"j_42")` (returns `job`, pinned `rev`/`rev_hash`, state, phase, `{done, total}`, and terminal `outputs` or `error`); cancel via `tx(action:"cancel", job:"j_42")`.
- Cancellation accepted before the atomic catalog swap revokes staging access and prevents stalled workers from publishing; after publication, cancel returns the terminal published result.
- Jobs (`run(bake(...))`, `run(remesh(...))`) never silently mutate the live scene; an agent installs outputs explicitly via `result("j_42")` with source-hash verification.

---

## 3. Hierarchical Progressive Disclosure Tree (62 Topics, 100% Blender 5.4 Coverage)

All 62 topics, their GBNF grammar slices, and static `op()`/RNA lookup tables are compiled from **one canonical capability registry** into a single **LZ4-compressed `.rodata` blob** (~45 KiB via `std/compress/lz4.asm`) indexed by sorted `(u64 topic_hash, u32 off, u32 clen, u32 rlen)`. Calling `inspect(topic:"...")` decompresses only the requested page into thread-local scratch.

Every page is a compact JSON object (`{topic, page, next, ...}`) bounded by the exact `o200k_base` token cap below, split cleanly at record boundaries with zero truncation or ellipses:

| Domain Group | Topics & Per-Page Token Caps | Inventory Coverage (`01`) |
| :--- | :--- | :--- |
| **Root & Core** | `root` (360), `core` (440), `core.ids` (520), `core.runtime` (520), `core.reflect` (520) | Index, language basics, all 39 IDs, SDNA/CoW/Undo, RNA/Ops/Session mapping |
| **Scene & Assets** | `scene` (460), `scene.layers` (480), `scene.library` (520) | Objects, parenting, instancing, Collections, View Layers, Light Linking, Linking/Overrides/Assets |
| **Geometry** | `geo` (420), `geo.mesh` (600), `geo.curve` (540), `geo.points` (460), `geo.volume` (560), `geo.gp` (560), `geo.objects` (420) | 7 GeometrySet components, 7 domains, 14 attr types, BMesh ~90 BMOs, Booleans, Curves/NURBS/Metaball/Text, Points/GSplat/SPZ, OpenVDB grids, GP v3 + 9 FX, Lattice/Light/Cam/Speaker/Probe/Armature |
| **Modifiers** | `mod` (400), `mod.generate` (540), `mod.deform` (540), `mod.modify` (520), `mod.physics` (480) | All 85 registered modifiers (31 Generate, 26 Deform, 17 Modify, 10 Physics Bridge, `None` sentinel) |
| **Procedural Graphs** | `graph` (520), `graph.flow` (580), `graph.geo` (560), `graph.curve` (520), `graph.mesh` (560), `graph.spatial` (550), `graph.util` (540) | Unified `graph` syntax, Fields, Repeat/Sim/ForEach/Closure/Bake/Bundles/Lists/XPBD, all 291 Geometry Nodes + shared Function/Shader nodes |
| **Sculpt, Paint, UV** | `sculpt` (560), `sculpt.paint` (480), `sculpt.retopo` (520), `uv` (560) | 32+ Mesh/Curves/GP brushes, PBVH/Multires/Dyntopo/Masks/FaceSets, Vertex/Weight/Tex paint, Voxel/QuadriFlow/Dualcon/Decimate/PolyBuild, ABF/LSCM/SLIM/Pack/UDIM/MikkTSpace |
| **Shading & Color** | `shader` (530), `shader.nodes` (560), `shader.tex` (450), `shader.color` (520) | Principled v2, OpenPBR, Hair, Volumes, all 101 Shader Nodes, OSL, 23 Legacy Texture Nodes, OCIO v2.5 (`AgX`/Filmic/ACES 1.3 & 2.0/PBR Neutral) |
| **Rendering** | `render` (470), `render.cycles` (580), `render.raster` (560), `render.stylized` (460), `render.hydra` (420), `render.optics` (520), `render.passes` (520) | Cycles (Wavefront, MIS, Light Tree, Guiding, MNEE, Denoise), EEVEE Next & Workbench (+ GSplat), Freestyle & GP render, Hydra delegates, Lights/Sky/IES/Cameras/DOF/MB, AOVs/Cryptomatte/Baking |
| **Rigging & Anim** | `rig` (560), `rig.constraints` (580), `anim` (520), `anim.curves` (540), `anim.nla` (480) | Armatures, Bone Collections, B-Bones, LBS/DQ/Heat weights, DLS/iTaSC IK, all 29 active Constraints, Slotted Actions, F-Curves (13 interps, 8 F-Mods), Drivers, NLA, Shape Keys |
| **Physics & Sim** | `sim` (480), `sim.rigid` (540), `sim.deform` (530), `sim.fluid` (580), `sim.fields` (530), `sim.paint` (500) | Clocks/Seeds/`.bphys`, Bullet Rigid Body (8 shapes, 8 joints), Cloth & Soft Body, Mantaflow Gas & FLIP/APIC Liquid, 13 Force Fields, Colliders, Dynamic Paint, Particles & Hair |
| **Post & VFX** | `comp` (590), `vse` (560), `vse.fx` (520), `track` (560) | All 87 Compositor nodes + Repeat/Closure/Bundle zones, 128-ch VSE + 13 transitions + 12 modifiers + Retiming + Audaspace + OTIO, libmv 2D/Planar/SfM Tracking + 4 Lens models + Bezier Masks |
| **I/O & Verification** | `io` (440), `io.scene` (560), `io.image` (550), `io.media` (550), `verify` (550) | `.blend` 504.13, USD, glTF/GLB, Alembic, FBX, OBJ/STL/PLY/SPZ/CSV/VDB/BVH/OTIO/SVG/PDF, all 16+ Image formats, FFmpeg Video/Audio, Profiles/Lint/Contact Graph/Hashes/Sync |
| **Native SDF & Voxel** *(see [`08`](08-sdf-voxel-toolkit-and-pipeline.md), [`09`](09-sdf-language-and-kyogre-runtime.md))* | `geo.sdf` (560), `geo.voxel` (480), `render.sdf` (480) | All 24 MagicaCSG SDF features (`SDF-01`–`SDF-24`), MagicaVoxel `.vox` indexed grids (`VOX-01`), Mesh↔SDF↔Voxel coexistence (textures/wraps/rigs/collision), Interactive SDF Path Tracer & exit-bounded scattering (**0 cold tokens added**). |

---

## 4. Composable Domain-Specific Commit Validation Profiles

All commits satisfy a **common gate** (valid types/indices, finite floats, resolvable IDs, acyclic parent/collection/Depsgraph relations). Additional profiles compose by conjunction per ID/component (`profile(id, ["solid", "rig"])`):

| Profile | Enforced Commit Invariants |
| :--- | :--- |
| **`solid`** | Closed embedded oriented 2-manifold shells; zero loose elements; nonzero edge lengths & triangle areas; exactly 2 opposite half-edges per edge; single-cycle vertex links; no self-intersections; $\chi = V - E + F = 2 - 2g$ ($g \ge 0$); consistent nesting orientation & positive material volume. |
| **`surface`** | Open/disconnected 2-manifold surfaces allowed; 1 or 2 face uses per edge; vertex links are one cycle or one path; boundary edges form closed loops; positive triangle areas & consistent interior orientation. |
| **`curve`** | Minimum control counts met; finite handles/radii ($\ge 0$); defined tangents where frames are consumed; rational NURBS axes satisfy $1 \le k \le n$, nondecreasing canonical knot vector of length $n+k$, positive weights $w_i > 0$. |
| **`rig`** | Acyclic bone hierarchy; invertible rest matrices; positive head-to-tail length; positive B-Bone segment counts; connected child head == parent tail; deforming weights $0 \le w_i \le 1$ with $\|\sum w_i - 1\| \le 2^{-20}$ (binary64 in bone-ID order); acyclic same-tick graph after collapsing IK/iTaSC solve groups. |
| **`sim`** | Positive rational tick & integer substeps; positive masses & positive-definite dynamic inertia; invertible domain transforms & budgeted grid dimensions; identical initial/feedback schemas with strict time advance; mounted caches match dependency hash, clock, and solver version. |
| **`nodegraph`** | Typed directed links; acyclic residual DAG (nonrecursive group/closure expansion); valid field domains; closed typed zone boundaries (`repeat`/`sim`/`foreach`) with matching state schemas; active nodes supported by execution context. |
| **`timeline`** | Positive rational FPS; nonempty half-open ranges; strictly increasing scalar F-Curve keys; valid animatable target paths; VSE channels in `1..128`; acyclic effect dependencies; explicit transitions for overlapping exclusive video strips. |
| **`permissive`** | Common gate only (allows wireframes, point clouds, rough imports, WIP assets without relaxing storage safety). |
| **`sdf` / `voxel`** | Native SDF & Voxel gates (`PROF_SDF`, `PROF_VOXEL` — see [`08`](08-sdf-voxel-toolkit-and-pipeline.md), [`09`](09-sdf-language-and-kyogre-runtime.md)): verifier-backed Lipschitz bounds, valid bounds/trims, certified non-folding tetrahedral cage warps, seam-safe UV provenance, brick budgets, and `.vox` occupancy/palette coherence. |

---

## 5. Six-Hash Delta-First `observe()` & Per-Artifact Provenance (`sync:`)

To eliminate Forma's summary-diff blindness and global `sync:` collisions:

- **Six Orthogonal Per-ID BLAKE3-256 Hashes (256 B `EpochEntry`):** Every ID carries `geo_hash`, `mat_hash`, `xform_hash`, `node_hash`, `anim_hash`, and `sim_hash` (192 B) alongside a 64 B header. Global scene/view-layer/world/render state rolls into the 256-bit Merkle `scene_hash` in `EpochTable`/`CatalogRoot`.
- **Delta-First `observe()`:** Compares immutable Merkle tries between `(prev_cursor, cur_epoch)` in $O(k \log_{64} N)$. Reports exact added/removed/changed IDs and *which* hash categories changed (catching material-only, transform-only, node-only, and keyframe-only edits with 0 false negatives), collapsing unchanged healthy parts automatically.
- **Per-Artifact Provenance (`sync:`):** Each artifact record tracks `(key, target, view_frame, engine, rev, rev_hash, basis_hash, artifact_hash, bytes, status)`. `sync:` is `fresh` iff the published blob matches the requested `basis_hash` (transitive dependency projection + recipe + codec/OCIO settings + pinned external asset digests); otherwise `stale`, `missing`, or `pending(job)`. Rendering part A never marks assembly B fresh.

---

## 6. Deterministic Layer A Lint & Pairwise Contact Graph

Read-only (`inspect(query:"lint()")` or `--critique`), emitting **0 extra tokens** on clean default observations:
- **Geometry / CAD:** Sliver triangles ($2A/L_{\max}^2$), thin-wall witnesses, self-intersections, floating shells, enclosed inaccessible voids, configured overhang/gap checks.
- **Pairwise Contact Graph:** Broad-phase AABB + narrow-phase exact witnesses classifying instance pairs in priority order: `INTERSECTING` > `CONTACT` ($d \le d_c$) > `NEAR_GAP` ($d_c < d \le d_n$) > `DISJOINT` (omitted), supporting policy assertions (`require_contact`, `forbid_intersect`).
- **Rig:** Unnormalized/negative weights, zero-length bones, cyclic constraint/driver SCCs, unbound targets.
- **Shader / Render:** Disconnected outputs, missing textures/UDIMs/LUTs/OSL assets, unsupported engine passes, constant-folded or sampled NaN/Inf colors.
- **Animation / VSE / Physics / Tracking / I/O:** Invalid ranges, unresolved animation paths, unapproved exclusive strip overlaps, uncovered required lanes, missing/stale sim caches for final renders, high tracking residuals, lossy interchange property warnings.
