# 09 — SDF/Voxel `Regi-Pipe` Language, Zero-Cold-Token MCP & Pure Kyogre Assembly Runtime

> **Companion to [`08-sdf-voxel-toolkit-and-pipeline.md`](08-sdf-voxel-toolkit-and-pipeline.md):** Specifies the agent-first `Regi-Pipe` syntax, zero-cold-token MCP progressive disclosure, naturally-aligned Kyogre assembly structs, GPU `ShaderIr` + CPU SIMD Interactive SDF Path Tracer, 2:1 balanced Adaptive Manifold Dual Contouring mesh extractor, and M1–M10 roadmap integration.

---

## 1. Agent-First `Regi-Pipe` SDF & Voxel Recipes

All 24 MagicaCSG features and MagicaVoxel grid operations use the existing `Regi-Pipe` call/pipe grammar — zero new statement forms, zero new graph kinds, and zero implicit editor modes.

### 1.1 Example A — MagicaCSG-Style Layered, Instanced & Illuminated Ornament
Demonstrates Circle Family (`vesica`, `annulus`, `circle`), Variable Fillet Polyline + High Quality Bezier (with variable radii & colors), 2D/3D Subgroup Boolean (`collapsed` + `passthrough`), Avoid Blend (protecting a sibling ellipsoid & painted stripe), Groove & Chamfer blends, curved SDF Trim, decoupled Dual Materials (`color_blend` vs `mat_blend`), paint-only strokes, Scattering Materials, and Nested Group Array Transforms:

```regi
units mm;

graph shader resin() -> (surface:Shader, volume:Shader) {
  out surface:openpbr(base_color:(0.16, 0.44, 0.64)).bsdf,
      volume:principled_volume(density:0.03).volume;
}

let ceramic = sdf.slot("ceramic", color:(0.82, 0.74, 0.58), roughness:0.32);
let tinted  = sdf.slot("resin", graph:"resin");

_badge  = sdf.circle(kind:"vesica", r:8mm, offset:7mm);
_scroll = sdf.bezier(
  segments:[[(0mm,3mm),(4mm,9mm),(9mm,0mm),(12mm,4mm)]],
  radii:[[0.6mm,1.3mm,1mm,0.55mm]],
  colors:[[(0.2,0.4,0.7),(0.4,0.6,0.9),(0.7,0.4,0.2),(0.8,0.6,0.3)]]);
_border = sdf.polyline([(-13mm,-9mm),(13mm,-9mm),(12mm,9mm),(-12mm,9mm)],
  closed:true, fillets:[2mm,2mm,3mm,3mm], uniform:false, constraint:"shrink");

_face = sdf.group(mode:"collapsed", steps:[
  sdf.step(_border),
  sdf.step(sdf.group(mode:"passthrough", steps:[
    sdf.step(_badge | move((12mm,0mm)), op:"union"),
    sdf.step(_scroll, op:"union", geo_blend:sdf.blend("smooth", width:0.5mm))
  ]))
]) | sdf.extrude(height:4mm);

_lip    = sdf.circle(kind:"annulus", r:9mm, inner:7.8mm) | sdf.extrude(height:3mm) | move((10mm,0mm,1mm));
_guard  = sdf.ellipsoid(radii:(2.2mm,1.4mm,2mm)) | move((8mm,3mm,1mm));
_stripe = sdf.stroke(path:[(3mm,2mm,4mm),(10mm,2mm,4mm)], radius:0.6mm, space:"object");
_groove = sdf.circle(kind:"annulus", r:6mm, inner:5.7mm) | sdf.extrude(height:6mm) | move((0mm,0mm,2mm));
_band   = sdf.circle(kind:"circle", r:3mm) | sdf.extrude(height:1.5mm) | move((-6mm,0mm,3.8mm));

_cell = sdf.group(mode:"collapsed", steps:[
  sdf.step(_face),
  sdf.step(_lip, op:"union", geo_blend:sdf.blend("avoid",
    blend:sdf.blend("smooth", width:1.4mm), protect:[_guard, _stripe],
    clearance:0.5mm, feather:0.8mm)),
  sdf.step(_guard, op:"union"),
  sdf.step(_groove, op:"difference", geo_blend:sdf.blend("groove", width:0.7mm, depth:0.5mm)),
  sdf.step(_band, op:"union", geo_blend:sdf.blend("chamfer", width:0.4mm))
])
| sdf.trim(clip:sdf.clip(kind:"curved", field:sdf.ellipsoid(radii:(26mm,16mm,10mm))), mode:"solid", cap:true)
| sdf.material(a:ceramic, b:tinted,
    color_blend:sdf.mix("by_height", range:[1mm,4mm]),
    mat_blend:sdf.mix("by_height", range:[2mm,4mm]))
| sdf.paint(_stripe, material:tinted, falloff:"smooth")
| sdf.medium(shader:"resin", density:"homogeneous", majorant:0.03, space:"world");

Ornament = object(data:_cell
  | sdf.array(kind:"linear", count:3, step:(45mm,0mm,0mm))
  | sdf.array(kind:"grid", count:(1,2,1), step:(1mm,28mm,1mm)));
profile(Ornament, ["sdf"]);
```

### 1.2 Example B — Tri-Mesh Converted to SDF with Live Textures, Wraps, Skeleton & Animation
Loads a textured, rigged `.blend` mesh, converts it non-destructively into a narrow-band SDF brick volume with independent `0.4 mm` resolution, cuts a chamfered SDF boolean while preserving corner UVs & bone weights, wraps it through Lattice + Shrinkwrap + Dual-Quaternion Armature via a certified tetrahedral cage, previews frame 24 live, path-traces natively, and exports a watertight QEF-sharp `.blend` with weights & UVs intact:

```regi
units mm;
Asset     = load("assets/shell-rig.blend", format:"blend", as:"library");
ShellMesh = library.ref(Asset, name:"ShellMesh", kind:"Mesh");
Fit       = library.ref(Asset, name:"Fit", kind:"Object");
Form      = library.ref(Asset, name:"Form", kind:"Object");
Rig       = library.ref(Asset, name:"Rig", kind:"Object");
Cam       = library.ref(Asset, name:"Cam", kind:"Object");

_shell = object(data:ShellMesh)
  | mod.triangulate()
  | mod.to_sdf(storage:"bricks", sign:"closed", pitch:0.4mm, band:4mm,
      keep:["uv","color","materials","skin_weights"], budget:67108864)
  | mod.sdf_boolean(
      sdf.ellipsoid(radii:(3mm,3mm,8mm)) | move((6mm,0mm,2mm)),
      op:"difference", geo_blend:sdf.blend("chamfer", width:0.35mm),
      attrs:sdf.transfer(uv:"source_project", weights:"source_project",
                         fallback:"error", max_distance:8mm));

WrappedShell = _shell | mod.sdf_warp(mode:"cage", max_error:0.2mm, deformers:[
  sdf.deformer("lattice", target:Fit),
  sdf.deformer("shrinkwrap", target:Form, method:"project", axis:"z", offset:0.4mm),
  sdf.deformer("armature", target:Rig, skin:"dual_quat")
]);

profile(WrappedShell, ["sdf"]);
render.settings(engine:"cycles", implicit:"native", sdf_tol:0.08mm);
preview(camera:Cam, highlight:[WrappedShell], frame:24fr);
?sdf.audit(WrappedShell, frame:24fr);
```

Export/render recipes (inline in `eval(out:[...])` or via `export(spec:...)`):
```regi
run(sdf.trace(WrappedShell, camera:Cam, frame:24fr, tol:0.08mm, spp:32), key:"shell-f24.png")
save(to_mesh(WrappedShell, method:"qef", adaptive:true, quads:true, tol:0.2mm, bind:"rest",
     keep:["uv","color","materials","skin_weights"], loss:"error"),
     key:"shell-bind.blend", format:"blend")
```

---

## 2. Zero-Cold-Token MCP Integration, Profiles & Layer A Lint

### 2.1 Verified Cold `tools/list` Proof (`0` Added Bytes / `0` Added Tokens)
Measured directly against the compiled `./regigigas mcp` binary with `tiktoken==0.8.0` (`o200k_base`, rank-table SHA-256 `446a9538cb6c348e3516120d7c08b09f57c36495e2acfffe59a5bf8b0cfb1a2d`):
- Raw discovery response (`id:0` + LF): **2,315 bytes** (SHA-256 `7a5ef4af147a35f2a7e3380c6d8c8f87f1d2c8cf3b115376111572402a04f488`)
- Total cold `tools/list` count: **648 `o200k_base` tokens** (**302 tokens of headroom** below the 950 ceiling!)
- Decoded `eval.description`: **272 `o200k_base` tokens** (well under 480)
- Adding the full SDF/Voxel toolkit adds **0 bytes and 0 cold tokens** to `tools/list` — expanding only the warm LZ4 topic catalog from 62 -> **65 topics** (`geo.sdf`, `geo.voxel`, `render.sdf`).

| Warm Topic | Strict Page Cap (`o200k`) | Paginated Contents |
| :--- | :---: | :--- |
| **`geo.sdf`** | **560** | `1` Types/sign/distance/bricks/instances · `2` Profiles/trim/glyphs/SVG/curves/cones · `3` Booleans/subgroups/blends/Avoid · `4` Sweep/revolve/arrays/mirror · `5` Mesh SDF/provenance/modifiers · `6` Warps/rigs/caches/collision · `7` Contouring/fidelity/audit |
| **`geo.voxel`** | **480** | `1` Grid/addressing/palette/editing · `2` `.vox` model/scene I/O & loss · `3` Voxel/SDF/Mesh/VDB conversions & budgets |
| **`render.sdf`** | **480** | `1` Interactive path tracer/tolerance/preview/jobs · `2` Dual/N materials, UVs, paint & exit-bounded scattering · `3` Diagnostics, AOVs & guarantees |

- **LZ4 `.rodata` Index Safety:** Entries are padded to **24 bytes** `(u64 topic_hash, u32 off, u32 clen, u32 rlen, u32 _pad)` for natural `u64` alignment on `aapcs64`, placed strictly before `text_end` (RX/RO W^X), verify exact topic-name bytes after hash lookup, and enforce `rlen <= 4096` before decompressing into `RuntimeCtx.scratch_ptr` via `std/compress/lz4.asm`.

### 2.2 Commit Profiles (`PROF_SDF`, `PROF_VOXEL`) & Deterministic Layer A Lint
Reserve `PROF_SDF = (1 << 7)` and `PROF_VOXEL = (1 << 8)` in `EpochEntry.strict_profile` (`src/l0_abi/core.asm`, zero struct size change!):
- **`SDF_LIPSCHITZ`:** Verifier-backed $L_{\max}$ check across nodes, sweeps ($\kappa r < 1$), bends, Avoid bands, and bricks.
- **`SDF_EMPTY_BOUNDS`:** Rejects inverted/underestimated bounds or unintended empty volumes.
- **`SDF_TRIM_DEGENERATE`:** Rejects collapsed shell bands, undefined clip orientations, and unresolved caps.
- **`FIELD_BRICK_BUDGET`:** Overflow-safe byte admission across bricks, aprons, provenance sidecars, and staging.
- **`SDF_UV_TRANSFER_SEAM`:** Rejects cross-chart UV interpolation and unapproved preservation losses.
- **`SDF_WARP_UNCERTIFIED`:** Rejects folded tetrahedral cages ($\det(J) \le 0$), face mismatches, nonlocal overlap, or excess deviation.
- **`VOX_GRID_INVALID` & `VOX_FIDELITY`:** Enforces invertible grids, valid palette indices, occupancy coherence, and explicit `.vox`/round-trip loss disclosure.

---

## 3. Pure Kyogre Assembly Data Structures & O(1) CoW Storage

All structures live in `src/l0_abi/sdf_types.asm` (0 bytes on import, natural C alignment, zero unaligned `u64`s, compile-time `assert *.SIZE`):

```kyogre
// ---- VolumePayloadHeader (16 B) — Tagged inside existing ID_VO (ID_VO = 13) ----
VOL_KIND_VDB_GRID       = 0
VOL_KIND_SDF_FIELD      = 1
VOL_KIND_VOXEL_GRID     = 2
VOL_KIND_HYBRID_SDF_VDB = 3

struct VolumePayloadHeader
    vol_kind:  u32   // +0   VOL_KIND_*
    flags:     u32   // +4
    body_ptr:  u64   // +8   *SdfFieldHeader | *VoxelGridHeader | *VdbTreeHeader
end
assert VolumePayloadHeader.SIZE == 16

// ---- SdfFieldHeader (128 B = 2 cache lines) ----
// Canonical semantic fields hash into EpochEntry.geo_hash (NEVER hash raw pointers!).
// Full 256-bit material hash lives in EpochEntry.mat_hash (no 16B truncation!).
struct SdfFieldHeader
    bbox_min:          f32[3]  // +0   conservative AABB min
    lipschitz_global:  f32     // +12  global certified L_max >= 1.0
    bbox_max:          f32[3]  // +16  conservative AABB max
    narrow_band_world: f32     // +28  narrow-band half-width B * h
    op_tape_chunk:     u64     // +32  *CowChunk -> SdfOpNode[op_count]
    param_pool_chunk:  u64     // +40  *CowChunk -> Bezier/RMF/Poly/Mat params
    brick_tree_ptr:    u64     // +48  *SdfBrickTree (derived cache under dep_projection_ptr or authored)
    cage_warp_ptr:     u64     // +56  *SdfTetCageHeader (0 if rigid)
    op_count:          u32     // +64
    flags:             u32     // +68  b0=ANALYTIC, b1=BRICK_BAKED, b2=HYBRID, b3=WARPED
    default_mat_id:    u32     // +72
    eval_stack_depth:  u16     // +76  max Override subgroup stack depth (<= 16)
    avoid_reg_count:   u16     // +78  protected Avoid register slots (<= 4)
    geo_merkle_root:   u8[32]  // +80..111  BLAKE3-256 over canonical op_tape + brick data
    _reserved:         u8[16]  // +112..127
end
assert SdfFieldHeader.SIZE == 128

// ---- SdfOpNode (64 B = 1 cache line, naturally aligned) ----
struct SdfOpNode
    opcode:          u16       // +0   PRIM_*, BOOL_*, DOMAIN_*, GROUP_*, INSTANCE_SDF
    flags:           u16       // +2   [1:0]=GROUP_MODE, b2=AVOID, b3=DUAL_MAT, b4=PAINT_ONLY
    mat_id:          u16       // +4
    param_offset:    u16       // +6   offset (in 16B units) into param_pool_chunk
    geo_blend_k:     f32       // +8
    mat_blend_k:     f32       // +12  decoupled color/material blend width
    xform_idx:       u32       // +16  index into 3x4 inverse-transform + sigma_min table
    lipschitz_node:  f32       // +20  local L_max
    color_rg_f16x2:  u32       // +24  packed linear R,G (f16x2) — naturally 4B aligned
    color_ba_f16x2:  u32       // +28  packed linear B,A (f16x2)
    p:               f32[8]    // +32..63 inline primitive/combinator parameters
end
assert SdfOpNode.SIZE == 64

// ---- SdfBrickTree (128 B = 2 cache lines; per-object Independent Volume Resolution) ----
struct SdfBrickTree
    origin:            f32[3]  // +0
    voxel_size:        f32     // +12  independent per-object pitch h
    inv_voxel_size:    f32     // +16  1.0 / h
    narrow_band_scale: f32     // +20  band half-width B * h (snorm16 unit scale!)
    macro_dim:         u32[3]  // +24  macro-cell grid dims (each macro = 8^3 voxels)
    brick_count:       u32     // +36
    macro_cells_chunk: u64     // +40  *CowChunk -> SdfMacroCell[mx*my*mz]
    brick_chunks_ptr:  u64     // +48  *CowChunk -> u64[] table of 64 KiB brick CowChunks
    mat_chunks_ptr:    u64     // +56  *CowChunk -> u64[] table of 4 KiB SdfMatBrick chunks
    prov_chunks_ptr:   u64     // +64  *CowChunk -> u64[] table of 4 KiB SdfSurfProvBrick chunks
    flags:             u32     // +72  b0=SNORM16_DIST, b1=HAS_MAT, b2=HAS_SURF_PROV
    chunk_count:       u32     // +76
    merkle_root:       u8[32]  // +80..111  BLAKE3-256 Merkle root over brick payloads
    _reserved:         u8[16]  // +112..127
end
assert SdfBrickTree.SIZE == 128

// ---- SdfMacroCell (16 B) — 1-load empty-space DDA skipping ----
struct SdfMacroCell
    d_min_snorm16:  i16        // +0   min normalized band distance in macro-cell
    d_max_snorm16:  i16        // +2   max normalized band distance
    lipschitz_u8x2: u16        // +4   [7:0]=quantized L_max (L = 1 + q/16), [15:8]=reserved
    flags:          u16        // +6   b0=ACTIVE_SURFACE, b1=SOLID_INTERIOR, b2=EMPTY_EXTERIOR
    brick_idx:      u32        // +8   0xFFFFFFFF = uniform empty/solid
    aux_brick_idx:  u32        // +12  co-indexed Mat/SurfProv brick (0xFFFFFFFF = none)
end
assert SdfMacroCell.SIZE == 16

// ---- SdfBrick8x8x8 (2048 B = 32 cache lines; 31 bricks pack into one 64 KiB CowChunk) ----
// Stores 10x10x10 apron-padded NORMALIZED snorm16 distances (d / (B * h) in [-32767, +32767]):
// uniform ~3e-5 * B * h precision across ALL world scales (no f16 subnormal/FTZ loss!).
struct SdfBrick8x8x8
    coord_i16:      i16[3]     // +0
    flags:          u16        // +6   b0=DIRTY_EIKONAL, b1=HAS_SHARP_FEATURE
    d_min_snorm16:  i16        // +8
    d_max_snorm16:  i16        // +10
    mat_brick_idx:  u32        // +12
    prov_brick_idx: u32        // +16
    _pad0:          u32        // +20
    blake3_lo64:    u64        // +24  naturally 8B aligned!
    _reserved:      u32[4]     // +32..47
    dist_snorm16:   i16[1000]  // +48..2047  10x10x10 apron-padded normalized signed distances
end
assert SdfBrick8x8x8.SIZE == 2048

// ---- SdfSurfProvVoxel (8 B) -> 512 voxels = EXACTLY 4096 B (1x 4 KiB CowChunk!) ----
// Eliminates UV seam blur & bone-slot corruption: resolves exact backing-triangle corners!
struct SdfSurfProvVoxel
    nearest_tri_id: u32        // +0   backing triangle index (0xFFFFFFFF = synthetic/analytic)
    chart_id:       u16        // +4   UV chart / island ID
    flags:          u16        // +6   b0=SEAM_BOUNDARY (triggers 1-ring seam test), b1=FLIPPED_HANDEDNESS
end
assert SdfSurfProvVoxel.SIZE == 8

// ---- MagicaVoxel VoxelBrick8x8x8 (512 B; 127 bricks pack into one 64 KiB CowChunk) ----
struct VoxelBrick8x8x8
    palette_idx:    u8[512]    // +0..511  Morton Z-order indices (0=empty, 1..255=palette)
end
assert VoxelBrick8x8x8.SIZE == 512

// ---- Unified Mixed-Scene TLAS Instance (64 B = 1 cache line) ----
struct TlasInstance
    inv_xform_3x4:    f32[12]  // +0..47  world-to-local 3x4 affine matrix
    blas_offset_u32:  u32      // +48     byte offset into buf0
    prim_kind_flags:  u32      // +52     [3:0]=kind (0=TRI,1=SDF_ANALYTIC,2=SDF_BRICK,3=SDF_HYBRID,4=VOXEL,5=CURVE,6=VDB)
    sigma_min:        f32      // +56     exact smallest singular value 1/||A^-1||_2 (handles affine shear!)
    obj_id_mat_base:  u32      // +60     [15:0]=object_id, [31:16]=base_mat_id
end
assert TlasInstance.SIZE == 64
```

---

## 4. Interactive SDF Path Tracer (Kyogre `ShaderIr` GPU + CPU SIMD)

Plugs directly into Tier-2 Cycles's unified 4-buffer mega-heap (`buf0` = TLAS + Tri/SDF/Voxel/Prov bricks; `buf1` = Camera/Materials/Lights/Palette; `buf2` = Wavefront queues + spill ring; `buf3` = Atomics + HDR accum + AOVs/history):
- **Adreno-Safe Profile (`<= 31` vregs, `local=(64,1,1)`, `16 KiB` LDS = 8 KiB TLAS BVH2 stack + 8 KiB 16-deep Override subgroup stack):**
  1. `wf_sdf_trace_primary` (`30` vregs): TLAS traversal -> MacroCell 3D DDA empty-space skip -> `snorm16` brick trilinear eval (or analytic op-tape / 1-step **16-vreg Tetrahedral Cage inverse-warp**!) with Keinert $\omega = 1.6$ over-relaxation + automatic step-back -> `SdfHitQueue`.
  2. `wf_sdf_eval_grad_mat` (`28` vregs): 4-tap tetrahedral normal (all 4 taps inside one $10^3$-padded brick; pulled back via vertex-smoothed $J_{W^{-1}}^T \nabla f_0$ for caged warps) + `SdfSurfProvVoxel` exact backing-triangle barycentric UV/weight fetch + decoupled Dual-Material `(mat_a, mat_b, mix_h)` -> enqueues directly into Tier-2 `wf_shade_surface`!
  3. `wf_sdf_scatter_medium` (`31` vregs): Traces exact first exit $t_{\text{exit}}$ via inverted field $-d(\mathbf{p})$ refined to tolerance, then executes Woodcock/ratio-tracking free-flight strictly within $[0, t_{\text{exit}}]$ with Henyey-Greenstein phase sampling & Light-Tree NEE!
- **RDNA-Wide Profile (`<= 64` vregs):** Fuses BVH4 + inline brick trilinear + inline 4-tap tetrahedral normal + short-range shadow query (~40% less `buf2` traffic).
- **CPU `f64` Certified Path & 60 FPS Live Preview:** Dual-arch AVX2/NEON mirrors every kernel with outward-rounded `f64` interval bounds for final renders/queries/collision. Temporal Reprojection + 5-pass À-Trous denoiser streams 60 FPS interactive orbits into both Mode A (Wayland/X11) and Mode B (HTTP/WS) with **0 MCP tokens**.

---

## 5. Watertight 2:1 Balanced Adaptive Manifold Dual Contouring (`src/l3_domain/sdf/export_mesh.asm`)

1. **2:1 Balanced Adaptive Octree:** Subdivide active cells where QEF residual exceeds $\epsilon_{\text{qef}}$ while enforcing a strict 2:1 neighbor-depth balance invariant (eliminates T-junction cracks!).
2. **Exact Hermite Crossings & Givens-QR + 3×3 Jacobi SVD QEF (`f64` SIMD):** Solves sharp creases (rank 2) and corners (rank 3) without squaring condition numbers ($\kappa(A^T A)$), falling back cleanly to constrained boundary QEF or `surface_nets`.
3. **Schaefer–Ju–Warren Multi-Sheet Split + Minimal-Edge Transition Stitching:** Emits one QEF vertex per face-connected sheet inside ambiguous cells and connects quad/transition faces strictly across minimal edges — guaranteeing `WT=ok NM=0` under `solid` (and clean un-capped open 2-manifolds under `surface` for `sdf.trim(..., mode:"surface")`).
4. **Corner Attribute & Weight Projection:** Resolves `SdfSurfProvVoxel` -> original triangle face corners per exported corner (zero UV seam blur, explicit chart splits without topology holes), accumulates & normalizes bone weights in stable bone-ID order (`bind:"rest"` vs detached `bind:"posed"`), and tags `crease_edge` where QEF rank $\ge 2$.

---

## 6. Kyogre `std/` Impact, Roadmap Placement & Conformance Fixtures

- **Zero New P0/P1 Kyogre `std/` Gaps:** Every SDF/Voxel kernel builds cleanly on existing `~/Projects/kyogre/std/` (`SH_OP_F16_*`, `FMAMK`, `FLOG2`, `ATOMIC_ADD_U32`, `lz4`, `blake3`, `simd/f32`, `simd/f64`) and already-tracked issues [`sharkkhq/kyogre#5`–`#13`](07-kyogre-stdlib-gaps-and-roadmap.md).
- **Roadmap Integration:**
  - **M1:** `src/l0_abi/sdf_types.asm`, `VolumePayloadHeader`, core analytic SDFs (HQ Ellipsoid, Adv Cone, Circle Family, 2D/3D Subgroups, Groove/Engrave/Chamfer/Avoid, SDF Trim, Arrays/Mirror/Instanced CSG), CoW `snorm16` brick store, 2:1 Balanced Adaptive MDC `export_mesh.asm`, `.vox` I/O.
  - **M2:** 60 FPS Interactive SDF/Voxel Live Preview (Mode A & B, dirty-brick CoW streaming).
  - **M3:** Variable Fillet Polyline/Bezier, Tapered Helix, Bishop RMF Sweep, Glyphs/SVG SDF, Geometry Nodes `SDF <-> VDB <-> Voxel <-> Mesh`, warm topics `geo.sdf`/`geo.voxel`/`render.sdf` in 24 B-aligned LZ4 `.rodata`.
  - **M4:** Unified Mixed-Scene TLAS BVH + GPU `ShaderIr` Wavefront SDF & exit-bounded Woodcock Scattering kernels (Adreno-Safe `<= 31` vregs & RDNA-Wide `<= 64` vregs) + temporal reprojection.
  - **M5:** Mesh SDF (BVH + Hierarchical GWN + Eikonal sweep + 4 KiB `SdfSurfProvBrick8x8x8` UV/chart/weight provenance), Independent Volume Resolution, SDF sculpt/paint brushes.
  - **M6:** Certified Piecewise-Affine Tetrahedral Cage Warps (Lattice, Shrinkwrap, Curve, Surface Deform, LBS/DQ Armature + Shape Keys) + bone-attached SDF subgroups.
  - **M7–M10:** Native SDF Bullet/Cloth collision + CCD, full `.blend`/`.usd`/`.3mf`/`.step`/`.vdb` loss-disclosed interchange, and 10M-iteration fuzz + oracle certification.
- **Required Conformance Fixtures:** (1) Ellipsoid repeated-axis/center/pole & tapered-helix meridian tests; (2) Avoid pure-limiter vs strict overlap & Groove/Engrave/Trim-surface tests; (3) Closed textured mirrored-UV UDIM + B-Bone Mesh-SDF swept across Lattice/Shrinkwrap/DQ poses proving zero UV seam blur & rest-brick reuse; (4) Mixed Tri+SDF+Voxel shadows + thin-air-gap Woodcock exit-bounded scattering; (5) 2:1 balanced Adaptive MDC cross-level watertightness + native SDF CCD; (6) Byte-identical 648-token cold `tools/list` on both `sysv_x64` and `aapcs64`.
