# 03 — Agent-First MCP Protocol, Progressive Disclosure, Transactions & Verification

> **Baseline:** Full functional coverage of Blender `5.4.0 alpha` (SDNA `504.13`, [`01-blender-complete-inventory.md`](01-blender-complete-inventory.md)) delivered through a Forma-minimal agent interface ([`02-forma-agent-first-findings.md`](02-forma-agent-first-findings.md)). Reconciled across **GPT-6.2 Sol** and **Gemini 4 Neon**.

---

## 1. Minimal 4-Tool MCP Surface (`regigigas mcp`)

`regigigas mcp` serves newline-delimited UTF-8 JSON-RPC 2.0 over stdio (`initialize`, `notifications/initialized`, `ping`, `tools/list`, `tools/call`). It advertises a fixed 4-tool catalog with no `listChanged`, resources, prompts, or unsolicited progress chatter.

### 1.1 Exact Tool Schemas

| Tool | Properties (`additionalProperties: false`) | Purpose |
| :--- | :--- | :--- |
| **`eval`** | `src` *(required, string)*, `tx?` *(string)*, `base?` *(string)*, `out?` *(string[])*, `inline?` *(bool, default `true`)* | Execute a `Regi-Pipe` script transactionally (auto-rollback on commit-gate failure). Without `tx`, atomically commits against head (or asserted `base`) and executes optional fused `out[]` recipes in 1 turn. With `tx`, executes as a savepoint inside an explicit transaction (`base`/`out` forbidden). |
| **`inspect`** | `{}` for the current scene summary, or `oneOf`: `topic` \| `id` \| `job` \| `since` \| `query`; optional `page?`, `rev?`, `tx?` | Read-only inspection: load progressive-disclosure topic pages (`topic:"root"` for index), drill into one ID (`id`), poll an async job (`job`), fetch a delta (`since`), or evaluate a pure query (`query`, e.g. `observe()`, `lint()`, `clearance(a,b)`). Mutates nothing. |
| **`tx`** | `action` *(required: `"begin"\|"commit"\|"abort"\|"restore"\|"cancel"`)*, `tx?`, `rev?`, `job?`, `out?`, `inline?` | Explicit O(1) CoW transaction control, history restore (undo/redo by creating a new revision pointing to a historical root), and cooperative async job cancellation. |
| **`export`** | `spec` *(required, string)*, `rev?` *(string)*, `inline?` *(bool, default `true`)* | Run a single `save(...)` or `run(...)` recipe against head or pinned `rev`. Fast recipes complete inline; heavy renders/bakes/remeshes return a durable `job` handle immediately. Never mutates authored scene state. |

### 1.2 Cold Token Budget & CI Byte-Artifact Gate
- **Total cold `tools/list` response ceiling:** `<= 950` `o200k_base` tokens (exact serialized JSON-RPC line + LF for `{"jsonrpc":"2.0","id":0,"method":"tools/list"}`). **Live x86-64 scaffold baseline:** **648 `o200k_base` tokens / 2,315 bytes** (302 tokens headroom; SHA-256 `7a5ef4af147a35f2a7e3380c6d8c8f87f1d2c8cf3b115376111572402a04f488`).
- **Decoded `eval.description` ceiling:** `<= 480` `o200k_base` tokens (**live scaffold baseline: 272 tokens**). *(M1 cutover note: refresh the scaffold's legacy `Regi-Pipe`/`profile`/`all 62` phrasing once in M1 to canonical count-free `Regigigas script` prose and echo caller request `id` on all non-`0` requests, then re-pin the fixture on both ABIs so all future registry additions add **0 cold bytes/tokens**.)*
- **CI Gate:** Launch the compiled `./regigigas` binary on each target ABI (`sysv_x64`, `aapcs64`), run `initialize` -> `notifications/initialized` -> `tools/list`, capture `tools-list.ndjson`, verify exact byte equality with the normative fixture, and verify `<= 950` / `<= 480` using pinned `tiktoken==0.8.0` (SHA-256 `446a9538cb6c348e3516120d7c08b09f57c36495e2acfffe59a5bf8b0cfb1a2d`).

### 1.3 Response Envelope, Structured Error Recovery & Inline Image Blocks
- Protocol errors use JSON-RPC `error`; semantic/validation/execution failures return MCP `isError: true` with the standardized error-recovery schema from [`10-simplicity-and-complexity-budget.md` §2.2](10-simplicity-and-complexity-budget.md) (`{rev, rev_hash, committed, rollback: "none"|"savepoint"|"transaction", tx?, outputs?, error: {code, phase, message, at, hint?, suggestions?, details?}}`).
- `content[0]` is always one compact UTF-8 JSON `text` item whose shape matches the tool (`eval`/`tx.commit` -> `{rev, rev_hash, observation, outputs?, job?}`; `inspect(topic)` -> `{topic, page, next, ...}`; `inspect(job)` -> job status; `tx.begin` -> `{tx, base_rev}`). Zero duplicate `structuredContent`.
- **Path Shorthand Sugar:** In `eval(out:[...])` and `tx(action:"commit", out:[...])`, plain workspace-relative keys like `out: ["preview.png", "part.glb"]` desugar to `save(scene, key:"preview.png", view:"four_views")` / `save(scene, key:"part.glb")` alongside full explicit `save(...)` / `run(...)` recipes (`view:"quad"` remains a normalized alias).
- When `eval(out:[...])`, `tx(action:"commit", out:[...])`, or `export` produces a preview image (`png`/`webp`/`jpg`, `<= 512 KiB`, aggregate inline cap `<= 2 MiB`) and `inline != false`, Regigigas appends inline MCP `image` blocks (`content[1..N]` with exact `image/png`, `image/webp`, or `image/jpeg` MIME type), streamed directly into the stdout write buffer via `std/enc/codec.asm` (`base64_encode`) with zero intermediate heap copy. Heavy formats (EXR, video, multi-frame sequences) default `inline: false`.

---

## 2. Atomic Transaction, Workspace File Authority, Output Publication & Async Jobs

Authored state lives in immutable O(1) **128 B `Revision`** snapshots over persistent 64-way radix tries and refcounted `Chunk` pages ([`06-kyogre-assembly-architecture.md`](06-kyogre-assembly-architecture.md)). All file I/O obeys kernel-enforced workspace confinement (`openat2(RESOLVE_BENEATH | RESOLVE_NO_MAGICLINKS)`, [`10` §2.1](10-simplicity-and-complexity-budget.md)):

1. **Validate:** Parse & type-check `src` and every `out[]` recipe. Resolve affected dependency closure in `EvalGraph` (including unchanged consumers). Evaluate mandatory type/operation invariants and declared mesh topology intents (§4). A failed implicit `eval` discards its private candidate in O(1); a failed explicit `tx` savepoint rolls back only that call while keeping prior staged writes open.
2. **Commit Revision + WAL Intent:** CAS head against expected `base`/`rev` (never silently rebases; optional `idempotency_key` alongside `base` supports exact replay of lost responses). Atomically publish the new `Revision` root and append `PREPARED` to `.regigigas/intent.wal` (`std/storage/wal.asm`).
3. **Stage, Publish `OutputRoot` & Materialize Aliases (`out[]`):** Stage content-addressed blobs under `.regigigas/stage/<tx_id>/`, `fsync` blobs + stage dir, atomically CAS-swap one `OutputRoot` covering all batch keys and provenance (`COMMITTED` in WAL), then materialize derived same-filesystem workspace aliases via `renameat2` + `fsync(target_dir)` (`APPLIED` in WAL). A late export failure leaves the committed revision (`committed: true`, `rollback: "none"`, `rev`, `rev_hash`) and prior `OutputRoot` intact and returns `outputs[]` unambiguously.
4. **Observe:** Compute the final delta-first `observation` *after* publication from the pinned `(Revision, OutputRoot)` pair so `sync:` reflects the exact published state.

### 2.1 Asynchronous Job Lifecycle
Heavy compute recipes (`path_trace` high-spp renders, fluid/brick bakes, QuadriFlow remesh, video encodes, or any recipe exceeding the interactive latency/memory budget) automatically return a durable `job` handle:
- States: `queued -> running -> publishing -> succeeded | failed | cancelled`.
- Workers **refcount-pin** their committed read-only `Revision` snapshot at admission (via safe seqlock/EBR acquisition, [`10` §2.4](10-simplicity-and-complexity-budget.md)) and run lock-free while the agent continues editing subsequent revisions.
- Poll via `inspect(job:"j_42")` (returns `job`, pinned `rev`/`rev_hash`, state, phase, `{done, total}`, and terminal `outputs` or `error`); cancel via `tx(action:"cancel", job:"j_42")`.
- Cancellation accepted before the atomic `OutputRoot` swap revokes staging access and prevents stalled workers from publishing; after publication, cancel returns the terminal published result.
- Jobs (`run(bake(...))`, `run(remesh(...))`) never silently mutate the live `Store`; an agent installs outputs explicitly via `result("j_42")` with source-hash verification.

---

## 3. Flat 1-Hop Progressive Disclosure (18 Domain Topics + `root` = 19)

All **18 domain topics** (plus `root` index), their GBNF grammar slices, and static `op()` / `Properties` lookup tables are compiled by `tools/gen_registry` from **one canonical capability registry** into a single **LZ4-compressed `.rodata` blob** indexed by sorted **24-byte stride / 8-byte aligned** entries `(u64 topic_hash, u32 off, u32 clen, u32 rlen, u32 _pad)` (with exact topic-name verification and `rlen <= 4096` guard before decompression into `ThreadCtx.scratch_ptr`).

`page` accepts either a page number (`"1"`, `"2"`) OR a **direct canonical-record selector** (e.g., `inspect(topic:"fields", page:"sdf.sweep")`) for 1-hop discovery. Every returned page JSON is strictly gated at **`<= 560` `o200k_base` tokens**, split cleanly at record boundaries with zero truncation:

| # | Topic ID | Unified Coverage (100% Blender 5.4 + MagicaCSG/MagicaVoxel) |
| :-: | :--- | :--- |
| 0 | **`root`** | Single-page index (`< 300` tokens) of all 18 domain topics + `page:"<record>"` usage |
| 1 | **`language`** | Regigigas script syntax, units, macros, selectors, queries, errors, recipes, all 39 `Record` kinds, CoW `Store`, `Properties`/`op()` reflection |
| 2 | **`scene`** | Projects vs. multi-`Scene` (`scene.use`), objects, parenting, instancing, Collections, View Layers, Light Linking, Linking/Overrides/Assets, image reference planes |
| 3 | **`mesh`** | `Geometry` (7 components, 7 domains, 14 attr types), `EditMesh` (~90 mesh edits), Exact/Manifold/Float booleans, primitives, Lattice/Empty/Light/Cam/Speaker/Probe |
| 4 | **`curves`** | Modern & legacy Curves, NURBS Surfaces, Metaballs, 3D Text, **Drawing** (Grease Pencil v3 layers/strokes/fills/effects) |
| 5 | **`fields`** | Point Clouds + `GSplat`/`.spz`, `BrickTree` fog/level-set grids, **all 24 MagicaCSG SDF capabilities** (`08`), **MagicaVoxel `.vox` indexed grids + editing**, Mesh↔SDF↔Voxel coexistence & QEF `to_mesh` |
| 6 | **`sculpt`** | 32+ Mesh/Curves/Drawing sculpt brushes, **Brush tree** / **adaptive topology** / **multilevel sculpt**, masks/face sets, Vertex/Weight/Texture paint, Voxel/QuadriFlow/Dualcon/Decimate/PolyBuild |
| 7 | **`uv`** | ABF/LSCM/SLIM unwrap, Smart/Lightmap/Quad projections, Pack Islands, UDIM tiles, seams/pins/stitch, UV sculpt, MikkTSpace tangents |
| 8 | **`modifiers`** | All 85 registered modifiers + `mod.to_sdf`/`to_voxel`/`to_mesh`/`sdf_warp` |
| 9 | **`graphs`** | Unified `graph geo\|shader\|comp\|tex` syntax, demand evaluation, batch kernels, Fields, Repeat/Sim/ForEach/Closure/Bake/Bundles/Lists/XPBD, all 291 Geometry Nodes |
| 10 | **`materials`** | Principled v2, OpenPBR, Hair, Volumes, all 101 Shader Nodes, 23 Legacy Texture Nodes, OSL, OCIO v2.5 (`AgX`/Filmic/ACES 1.3 & 2.0), N-slot SDF/Paint/Scattering materials |
| 11 | **`render`** | **Studio** CPU rasterizer + SVG/Line Art, **Path Trace** Unified Mixed-Scene Wavefront (Tri+SDF+Voxel+Volume + **Fast GI** preset), optional **GPU Raster** & Hydra, lights/sky/IES/cameras/DOF/MB/orbit presets, AOVs/Cryptomatte/Baking |
| 12 | **`animation`** | Armatures, Bone Collections, B-Bones, LBS/DQ/Heat weights, DLS/iTaSC IK, all 29 active Constraints, **Clips** (Slotted Actions), **key curves** (F-Curves + 8 modifiers), W^X Drivers, **clip tracks** (NLA), Shape Keys, FK/caged SDF rigs |
| 13 | **`simulation`** | Clocks/Seeds/`.bphys`, Bullet Rigid Body + native SDF collision/CCD, Cloth, Soft Body, Gas & FLIP/APIC Liquid on `BrickTree`, 13 Force Fields, Colliders, Dynamic Paint, Particles & Hair |
| 14 | **`compositor`** | All 87 Compositor nodes + Repeat/Closure/Bundle blocks, pixel-fusion, Glare, Keying/Cryptomatte, OCIO, Drawing 9 effects |
| 15 | **`media`** | 128-ch **Sequence** (VSE) + 13 transitions + 12 strip modifiers + Retiming + audio mixdown + OTIO, 2D/Planar/SfM Motion Tracking + 4 Lens models + Bezier Masks |
| 16 | **`io`** | `.blend 504.13` SDNA, USD, glTF/GLB, Alembic, FBX, OBJ/STL/PLY/SPZ/CSV/VDB/VOX/3MF/BVH/OTIO/SVG/PDF, 16+ Image formats, optional FFmpeg/STEP workers, `require:`/`loss:` disclosure |
| 17 | **`verify`** | Automatic invariants, 3 mesh topology intents, unified **Lint** & **Findings**, **Contacts** graph, `sdf.audit`/`voxel.audit`, 6-category **change hashes**, per-artifact `sync:` |
| 18 | **`preview`** | Passive out-of-band Live Preview (native Wayland/X11 window & hardened browser WebSocket viewer), `preview(...)` ephemeral camera/highlight cues, orbit/turntable presets, revision scrubber |

---

## 4. Automatic Invariants & 3 Mesh Topology Intents

Instead of 10 caller-memorized profile bitmasks, Regigigas enforces **mandatory type/operation invariants automatically** at evaluation/export boundaries (common gate: finite floats, valid references, acyclic parent/collection/`EvalGraph` relations, workspace authority, resource budgets) plus **3 explicit mesh topology intents** (`mesh_intent(id, "general"|"surface"|"solid")`):

| Automatic Domain Check / Intent | Enforced Invariants |
| :--- | :--- |
| **Mesh Intent: `solid`** *(default for CAD/boolean producers)* | Closed embedded oriented 2-manifold shells; zero loose elements; nonzero edge lengths & triangle areas; 2 opposite half-edges per edge; single-cycle vertex links; no self-intersections; $\chi = V - E + F = 2 - 2g$ ($g \ge 0$); consistent nesting & positive material volume. |
| **Mesh Intent: `surface`** | Open/disconnected 2-manifold surfaces allowed; 1 or 2 face uses per edge; vertex links are one cycle or path; closed boundary loops; consistent interior orientation. |
| **Mesh Intent: `general`** *(default for raw imports/WIP)* | Common gate only (allows wireframes, non-manifold meshes, rough imports without relaxing storage safety). |
| **Automatic `curve` invariants** | Minimum control counts, finite handles/radii ($\ge 0$), defined sweep tangents, valid rational NURBS knot vectors ($1 \le k \le n$, length $n+k$, $w_i > 0$). |
| **Automatic `field` (`DistanceField`/`VoxelGrid`) invariants** | Verifier-backed Lipschitz bounds, valid bounds/trims, certified non-folding `WarpCage`s ($\det(J) > 0$, conformity, non-overlap), seam-safe `SurfaceRef` provenance, brick budgets, invertible `.vox` grids & coherent palette occupancy. |
| **Automatic `rig` invariants** | Acyclic bones, invertible rest matrices, positive length/B-Bone segments, connected head==tail, binary64 bone-ID-ordered weight normalization ($\|\sum w_i - 1\| \le 2^{-20}$), acyclic same-tick graph after collapsing IK/iTaSC groups. |
| **Automatic `sim` / `graph` / `timeline` invariants** | Positive ticks/masses/inertia, budgeted grids, matching cache provenance; typed acyclic graphs & matching block state schemas; strictly increasing key-curve times, valid paths, Sequence channels in `1..128`, explicit exclusive-strip transitions. |

---

## 5. Six-Category Delta-First `observe()` & Per-Artifact Provenance (`sync:`)

To eliminate Forma's summary-diff blindness and global `sync:` collisions:

- **Six Orthogonal Per-Record 128-Bit BLAKE3 Change Hashes (128 B `Record`):** Every `Record` carries `geo_hash`, `mat_hash`, `xform_hash`, `node_hash`, `anim_hash`, and `sim_hash` (6 × 16 B = 96 B, $2^{-64}$ birthday bound) alongside a 32 B header — giving 2× L1/L2 cache density while keeping **full 256-bit BLAKE3** on every `Chunk.content_hash`, `Revision.scene_hash`, and `rev_hash`!
- **Delta-First `observe()`:** Compares immutable Merkle tries between `(prev_cursor, cur_revision)` in $O(k \log_{64} N)$. Reports exact added/removed/changed Records and *which* change hashes moved (catching material-only, transform-only, graph-only, and keyframe-only edits with 0 false negatives), collapsing unchanged healthy parts automatically.
- **Per-Artifact Provenance (`sync:`):** Each artifact record in `OutputRoot` tracks `(key, target, view_frame, engine, rev, rev_hash, basis_hash, artifact_hash, bytes, status)`. `sync:` is `fresh` iff the published blob matches the requested full 256-bit `basis_hash` (transitive dependency projection + normalized recipe + codec/OCIO settings + pinned external asset digests); otherwise `stale`, `missing`, or `pending(job)`. Rendering part A never marks assembly B fresh.

---

## 6. Unified Findings, Lint & Pairwise Contacts Graph

Hard commit/evaluation failures and advisory **Lint** craftsmanship checks share **one unified `Findings` registry** (code, witness, hint, context-dependent severity; **0 extra tokens** on clean default observations):
- **Geometry / CAD:** Sliver triangles ($2A/L_{\max}^2$), thin-wall witnesses, self-intersections, floating shells, enclosed inaccessible voids, overhang/gap checks.
- **Pairwise `Contacts` Graph:** Broad-phase AABB + narrow-phase exact witnesses classifying instance pairs in priority order: `INTERSECTING` > `CONTACT` ($d \le d_c$) > `NEAR_GAP` ($d_c < d \le d_n$) > `DISJOINT` (omitted), supporting policy assertions (`require_contact`, `forbid_intersect`).
- **Fields / Rig / Materials / Timeline / I/O:** Lipschitz/cage/seam/budget witnesses, unnormalized weights, disconnected shader outputs, missing assets/UDIMs, NaN/Inf samples, invalid ranges, exclusive Sequence strip overlaps, missing/stale sim caches, high tracking residuals, and lossy interchange reports.
