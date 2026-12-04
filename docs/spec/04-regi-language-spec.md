# 04 — Regigigas Script & Model IR Unified Agent-First Language Specification

> **Design Goal:** Express **100% of Blender 5.4.0 Alpha + MagicaCSG/MagicaVoxel capabilities** in one minimal, deterministic, statically typed, zero-UI-state declarative language (**Regigigas script**) that lowers cleanly to compact binary **Model IR** executed natively in Kyogre assembly. Inherited spellings (`cycles`, `eevee`, `workbench`, `gp.*`, `vse.*`, `quad`, `avoid`) normalize cleanly to canonical names before evaluation and recipe hashing ([`01` §12](01-blender-complete-inventory.md)).

---

## 1. Core Cold Language (Regigigas Script)

The core language fits inside `eval.description` (live x86-64 scaffold: **272 `o200k_base` tokens**, ceiling `<= 480`) so agents write idiomatic 1-turn modeling scripts with zero warm-up calls:

- **Statements & Units:** Semicolon-terminated (`;`). `units mm;` sets authoring defaults; typed numeric suffixes `mm/cm/m/in`, `deg/rad`, `s/fr` store canonical lengths in metres (`f64`), angles in radians (`f64`), and discrete time as exact rational scene time. Changing `units` never rescales stored geometry.
- **State, Macros & Comprehensions:**
  - `let r = 4mm;` persists typed scalars/records across `eval` calls (rolled back with `tx`).
  - `def peg(r, h=8mm) = cyl(r:r, h:h);` defines hygienic, non-recursive expression macros.
  - `_tmp = ...;` binds script-local helpers excluded from published scene parts and `scene` exports.
  - `[expr for x in xs if pred]` and inclusive integer ranges `a..b` generate bounded parametric arrays.
  - `Name = expr;` publishes/updates a stable ID (immutable value semantics — operators return new values, never alias-mutate inputs).
  - Effect statements (`scene.use("Name");`, `mesh_intent(Pad, "solid");`, `render.settings(...);`, `del(Name);`, `preview(...);`) execute cleanly at statement level without creating bogus dummy IDs.
- **Pipelines & Named Arguments:** Calls take positional args followed by `key:value`. `a | op(b, k:v)` passes `a` as `op`'s first positional argument. `?expr;` evaluates a pure read-only query (`section`, `clearance`, `raycast`, `lint`, `observe`, `sdf.audit`) and attaches evidence to the observation without creating an ID.
- **Semantic Selectors:** `vertical`, `top_rim`, `bottom_rim`, `outer_rim`, `sharp`, `top`, `bottom`, `sides`, `"tag:<name>"`, `by_attr("name", val)`, combined with `(sel_a & sel_b)`, `(sel_a | sel_b)`, `!sel` inside parenthesized selector expressions. Resolved deterministically at each pipeline stage — zero fragile integer vertex indices.
- **Core Primitives & Operators:** `box`, `cyl`, `sphere`, `cone`, `plane`, `torus`, `pipe`, `gear`, `extrude2d`, `revolve`, `loft`, `thread`, `tube`, `text3d`; unified type-dispatched `cut`, `union`, `intersect` (with batch `at:[...]`), `bevel`, `shell`, `subsurf`, `extrude`, `inset`, `mirror`, `array`, `decimate`; `move`, `rot`, `scale`, `on`, `align`; `mat`, `mesh_intent`, `del`.

```regi
units mm;
let w = 30mm;
def bore(r) = cyl(r:r, h:12mm);
Pad = box(w, 20mm, 6mm)
    | cut(bore(2mm), at:[(x, 0, 0) for x in [-8mm, 8mm]])
    | bevel(0.6mm, sel:top_rim)
    | mat("steel", color:(0.55, 0.68, 0.85), metallic:0.9, roughness:0.25);
Cap = box(w, 20mm, 2mm) | on(Pad, face:"tag:top") | align(Pad, axis:"z");
?clearance(Pad, Cap);
```

---

## 2. One Model IR & Complete Canonical Properties Reflection

Regigigas script compiles into versioned binary **Model IR** (immutable typed `Record`s, stable `Handle` references, ordered modifier stacks, SoA graph/socket tables, and hash-addressed `Chunk` buffers):
- **Zero Python, Zero Active-Object Mode Bugs:** No `bpy`, no object/edit/pose mode switching, no implicit context globals.
- **Exhaustive Access via Canonical Keys:** Every operator, modifier, constraint, graph node, shader, and `Properties` field has a canonical registry key compiled at parse time into static `(u32 op_id)` or `(u16 struct_id, u16 offset, u8 type_tag)` descriptors (`gen_ops.asm` + `gen_properties.asm`) — zero runtime string reflection overhead in assembly:
  - `op("canonical-key", ...)` invokes any registered value operation.
  - `get(ID, path:"...")` and `set(ID, path:"...", value:...)` address normalized typed property paths (covering all 39 `Record` kinds, defaults, and library overrides).
- **Ephemeral Preview Cue:** `preview(camera:Cam, highlight:[Pad])` routes directly to the out-of-band Live Preview `PreviewEvent` ring — zero `rev` bump, zero `Revision` write, excluded from hashes and undo.

---

## 3. Unified Procedural Node-Graph Syntax (`graph geo|shader|comp|tex`)

Geometry Nodes (291 nodes), Shader Nodes (101 nodes), Legacy Texture Nodes (23 nodes), and Compositor Nodes (87 nodes) share **one SSA-style typed graph syntax**:

```regi
// Geometry Nodes (with Closure, Repeat, Simulation, Bake)
graph geo grow(g:Geometry, n:Int=6) -> (geometry:Geometry) {
  step = closure(x:Geometry) -> (g:Geometry) {
    out g:transform(x, scale:(1.02, 1.02, 1.02)).geometry;
  };
  r = repeat(n, g:g) { out g:invoke(step, x:g).g; };
  s = sim(g:r.g) { out g:transform(g, translation:(0m, 0m, dt * 0.1m/1s)).geometry; };
  out geometry:bake(s.g, key:"growth").geometry;
}

// Shader Nodes (35 o200k tokens vs 93 tokens in bpy!)
graph shader stone() -> (surface:Shader) {
  n = noise(scale:7).fac;
  out surface:principled(roughness:n).bsdf;
}

// Hair & Volume Closures + OpenPBR
graph shader coat() -> (surface:Shader, volume:Shader) {
  out surface:openpbr(base_color:(0.8, 0.2, 0.1), coat_weight:0.6).bsdf,
      volume:principled_volume(density:0.03).volume;
}

// Compositor Nodes
graph comp grade() -> (image:Image) {
  raw = render_layers(view_layer:"Main").image;
  out image:glare(raw, type:"fog_glow").image;
}

// Legacy Texture Nodes
graph tex grain(p:Vector) -> (value:Float) {
  out value:clouds(co:p, scale:0.2).value;
}
```

### Assembly-Safe Semantics for Zones, Fields, Closures, Bundles & Lists
- **Fields (`Field<T, Domain>`):** Demand-driven deferred expressions evaluated by vectorized SIMD `MultiFunction` kernels over `Point`, `Edge`, `Face`, `FaceCorner`, `Curve`, `Instance`, `Layer`. Anonymous attributes (`capture`) carry static lifetime IDs; `store` persists named channels.
- **Zones:** `repeat(n, ...){...}` (bounded integer `n`), `sim(...){...}` (explicit clock `frame`/`tick`/`dt`, state-schema parity), `foreach(g, domain:..., selection:...){...}` (deterministic element order, no cross-iteration mutation), and `bake(val, key:...)` (lazy provenance-verified cache boundary).
- **No-GC Assembly Representation:**
  - `closure(...)` compiles to an immutable, capture-by-value flat struct in the bump-allocated eval arena; recursion is rejected at parse time.
  - `bundle(...)` compiles to a sorted `(u64 name_hash, u8 type_tag, u32 slot)` static-layout record.
  - `list([...])` compiles to a homogeneous typed SoA slice (no boxed heterogeneous heap graphs).

---

## 4. Non-Destructive Modifiers (All 85 Registered Types)

Immediate pipe ops return transformed values; `mod.*` appends persistent non-destructive stack entries bound by stable entry IDs (supporting reorder, mute, viewport/render toggles, bind/unbind, and explicit apply):

```regi
Stem = object(data:StemMesh)
    | mod.bevel(id:"chamfer_top", width:0.8mm, segments:3)
    | mod.geonodes(id:"growth", tree:"grow", n:12)
    | mod.armature(id:"skin", target:"Rig", mode:"dual_quat");
Stem = set(Stem, path:"modifiers[id:\"chamfer_top\"].show_render", value:false);
```

Covers all 31 Generate, 26 Deform (including internal Shape Key), 17 Modify, 10 Physics Bridge (including internal Surface), and `mod.none` sentinel registrations.

---

## 5. Sculpt, Paint, Retopology, UV & Non-Mesh Geometry

- **Replayable Parametric Strokes (`sculpt.*`, `paint.*`):** Every Mesh (PBVH / Multires / Dyntopo), Curves, and Grease Pencil stroke is authored data `(brush, target, region, path, radius, strength, pressure, falloff, symmetry, automask, space, seed)`. Surface samples bind `(face_id, bary)` with explicit reprojection policies after topology changes.
- **Remeshing & UV:** Inline `remesh.voxel`, `remesh.dualcon`, `decimate`; async `run(remesh(Head, method:"quadriflow", faces:8000, seed:9), key:"...")`; full UV suite (`uv.unwrap(method:"angle"|"lscm"|"slim")`, `uv.smart`, `uv.lightmap`, `uv.pack(tiles:[1001,1002])`, `uv.tangents(method:"mikktspace")`).
- **Non-Mesh Primitives:** `curve(type:"poly"|"catmull"|"bezier"|"nurbs", ...)`, `nurbs_surface(...)`, `metaball(...)`, `text(..., font:..., on_curve:...)`, `points(...)`, `gsplat(load("scan.spz"))`, `volume(grids:...)` + all 35 OpenVDB grid kernels, and `gp(layers:[gp.layer(...)])` + 9 GP Shader FX (`fx.gp_*`).

```regi
Head = Head
    | sculpt.stroke(brush:"clay_strips", region:"tag:brow", path:[(0mm,3mm,5mm),(4mm,3mm,5mm)], radius:2mm, strength:0.32, space:"world", seed:3)
    | remesh.voxel(size:0.5mm)
    | uv.unwrap(method:"slim", seams:"tag:seam")
    | uv.pack(tiles:[1001, 1002], margin:0.015);
```

---

## 6. Rigging, Animation, Drivers, Slotted Actions, NLA & Physics

- **Rigging & Animation:** `armature` (bone collections, B-Bones, rest/pose), `skin.weights(method:"heat"|"envelope")`, `mod.armature(mode:"lbs"|"dual_quat")`, `constraint.*` (all 29 active constraints including DLS/SDLS & iTaSC IK), **Slotted Layered Actions** (`action(slots:[...], layers:[...])`), F-Curves (13 interpolations, 8 F-Modifiers), NLA tracks/strips, Relative/Absolute Shape Keys, and **W^X-safe Drivers** (compiled to a bounded-step math/RNA bytecode VM — zero JIT!).
- **Physics & Simulation:** `rigid.body` (8 shapes) & `rigid.joint` (8 Bullet constraints + breakables), `mod.cloth`, `mod.soft_body`, `fluid.domain(kind:"gas"|"liquid", solver:"flip"|"apic", flows:[...], effectors:[...])`, `force.field` (all 13 types), `dynamic_paint.{canvas,brush}`, `particle.system`/`hair`, and deterministic seeded `run(bake(Domain, frames:1..120, codec:"openvdb"), key:"cache/smoke")`.

---

## 7. Scene, Rendering, VSE, VFX Tracking & Interchange I/O

- **Scene & Render:** `scene.use("Name")` (multi-Scene inside one Project), `collection`, `view.layer` (exclude/holdout/indirect-only/light-linking), `library.link`/`library.override`, `empty(image:load(...), visible_render:false)` (pinned image reference planes), `camera` (persp/ortho/7 panoramic/DOF/rolling-shutter MB + reusable `view:"four_views|front|...|iso|turntable"` orbit preset; `quad` accepted as alias), `light` (point/spot/area/sun/portal/IES), `world` (env/Nishita sky), `render.settings(engine:"studio"|"path_trace"|"gpu_raster"|"hydra", preset?:"fast_gi", ...)` (`cycles`/`eevee`/`workbench` normalize to canonical targets!), `render.{aov,cryptomatte,light_group,bake}`, `line_art`, `color.ocio(view:"AgX", display:"sRGB")`.
- **Sequence & Tracking:** `sequence(fps:24, channels:128, strips:[sequence.movie(...)|sequence.retime(...), sequence.sound(...)|sequence.compressor(...), sequence.compositor(...)])` (`vse.*` normalized as alias) + OTIO; `drawing(...)` (`gp.*` normalized as alias); `track.{points,plane,solve}` (6 motion models, SfM camera/object/tripod, 4 lens distortion models) + animated `mask(layers:[...])` with asymmetric Bezier feathering.
- **I/O Recipes (Acyclic Layering):** Layer-5 evaluation yields typed I/O & preview effect requests up to Layer 6/7 (never importing L6/L7 downward!). `load(key, format:..., as:...)` resolves strictly within host-granted input roots (`10` §2.1) and pins consumed bytes; `save(target, key:..., format:..., require:[...], loss:"error"|"report")` (plus plain-key shorthand `out:["preview.png","part.glb"]`) and `run(op, key:...)` publish artifacts across `.blend` (SDNA `504.13`), USD, glTF/GLB, Alembic, FBX, OBJ/MTL, STL, PLY, SPZ, CSV, OpenVDB, MagicaVoxel `.vox`, `.3mf`, BVH, OTIO, SVG/PDF, 16+ Image formats, and optional external worker codecs (FFmpeg Video/Audio, analytic B-Rep STEP).

---

## 8. Single-Table Modular GBNF Constrained Decoding

The runtime parser and GBNF exporter compile from **one normative grammar table** (`tools/gen_registry`, [`10` §2.4](10-simplicity-and-complexity-budget.md)):
- Core start rules (`root` for `eval`, `query-root` for `inspect(query)`, `recipe-root` for `export`/`out[]`) compose cleanly with on-demand topic grammar fragments via `inspect(query:"spec.grammar(topic:\"materials\", page:\"1\")")` or `regigigas spec --gbnf --topics language,materials` (preserving the closed `inspect` schema!).
- Every generated grammar subset is strictly a subset of the full parser; UTF-8 byte-level token masking guarantees **zero syntax errors** on completed constrained generations.

```gbnf
root          ::= ws stmt*
stmt          ::= units-stmt | let-stmt | def-stmt | assign-stmt | effect-stmt | query-stmt | graph-decl
units-stmt    ::= "units" ws1 unit ws ";" ws
let-stmt      ::= "let" ws1 ident ws "=" ws expr ";" ws
def-stmt      ::= "def" ws1 ident ws "(" ws params? ")" ws "=" ws expr ";" ws
assign-stmt   ::= ident ws "=" ws expr ";" ws
effect-stmt   ::= call-expr ";" ws
query-stmt    ::= "?" ws expr ";" ws
graph-decl    ::= "graph" ws1 graph-kind ws1 ident ws interface graph-body
graph-kind    ::= "geo" | "shader" | "comp" | "tex"
interface     ::= "(" ws ports? ")" ws "->" ws "(" ws ports ")" ws
graph-body    ::= "{" ws (assign-stmt | zone-stmt)* "out" ws1 named-args ";" ws "}" ws
```
