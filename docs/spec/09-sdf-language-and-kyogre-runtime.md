# 09 — SDF/Voxel `Regi-Pipe` Language, Zero-Cold-Token MCP & Pure Kyogre Assembly Runtime

> **Companion to [`08-sdf-voxel-toolkit-and-pipeline.md`](08-sdf-voxel-toolkit-and-pipeline.md) & [`10-simplicity-and-complexity-budget.md`](10-simplicity-and-complexity-budget.md):** Specifies the simplified orthogonal `Regi-Pipe` SDF/Voxel syntax, verified 0-cold-token MCP integration, unified 2-level sparse `BrickTree` Kyogre assembly structs, Tier-2 Unified Wavefront GPU/CPU Interactive SDF Path Tracer, and 2:1 balanced Adaptive Manifold Dual Contouring mesh extractor.

---

## 1. Agent-First `Regi-Pipe` SDF & Voxel Recipes

All MagicaCSG features and MagicaVoxel grid operations use the existing `Regi-Pipe` call/pipe grammar — unified `union`/`cut`/`intersect`/`array`/`mirror`, one N-slot `sdf.materials`, one orthogonal `sdf.cone(...)`, automatic `field` invariants (no boilerplate `profile(...)` needed!), and automatic mixed-scene native rendering.

### 1.1 Example A — MagicaCSG-Style Layered, Instanced & Illuminated Ornament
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
  closed:true, fillets:[2mm,2mm,3mm,3mm], constraint:"shrink");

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
  sdf.step(_groove, op:"cut", geo_blend:sdf.blend("groove", width:0.7mm, depth:0.5mm)),
  sdf.step(_band, op:"union", geo_blend:sdf.blend("chamfer", width:0.4mm))
])
| sdf.trim(clip:sdf.clip(kind:"curved", field:sdf.ellipsoid(radii:(26mm,16mm,10mm))), mode:"solid", cap:true)
| sdf.materials(slots:[ceramic, tinted],
    color_blend:sdf.mix("by_height", range:[1mm,4mm]),
    mat_blend:sdf.mix("by_height", range:[2mm,4mm]))
| sdf.paint(_stripe, material:tinted, falloff:"smooth")
| sdf.medium(shader:"resin", density:"homogeneous", majorant:0.03, space:"world");

Ornament = object(data:_cell
  | array(kind:"linear", count:3, step:(45mm,0mm,0mm))
  | array(kind:"grid", count:(1,2,1), step:(1mm,28mm,1mm)));
```

### 1.2 Example B — Tri-Mesh Converted to SDF with Live Textures, Wraps, Skeleton & Animation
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
  | mod.to_sdf(sign:"closed")
  | mod.sdf_bricks(pitch:0.4mm, band:4mm)
  | mod.cut(
      sdf.ellipsoid(radii:(3mm,3mm,8mm)) | move((6mm,0mm,2mm)),
      geo_blend:sdf.blend("chamfer", width:0.35mm),
      attrs:sdf.transfer(uv:"source_project", weights:"source_project",
                         fallback:"error", max_distance:8mm));

WrappedShell = _shell | mod.sdf_warp(mode:"cage", max_error:0.2mm, deformers:[
  sdf.deformer("lattice", target:Fit),
  sdf.deformer("shrinkwrap", target:Form, method:"project", axis:"z", offset:0.4mm),
  sdf.deformer("armature", target:Rig, skin:"dual_quat")
]);

render.settings(engine:"cycles", sdf_tol:0.08mm);
preview(camera:Cam, highlight:[WrappedShell], frame:24fr);
?sdf.audit(WrappedShell, frame:24fr);
```

Export/render recipes (inline via `eval(out:[...])` or `export(spec:...)`):
```regi
run(render(WrappedShell, camera:Cam, frame:24fr, spp:32), key:"shell-f24.png")
save(to_mesh(WrappedShell, method:"qef", adaptive:true, quads:true, tol:0.2mm, bind:"rest",
     require:["uv","color","materials","skin_weights"], loss:"error"),
     key:"shell-bind.blend", format:"blend")
```

---

## 2. Zero-Cold-Token MCP Integration & Automatic Invariants

- **Verified Cold `tools/list` Proof (`0` Added Cold Bytes / Tokens):** Live x86-64 `./regigigas mcp` discovery output measured with `tiktoken==0.8.0` (`o200k_base`, SHA-256 `446a9538cb6c348e3516120d7c08b09f57c36495e2acfffe59a5bf8b0cfb1a2d`): **2,315 bytes / 648 tokens** (`eval.description` = **272 tokens**, 302 tokens headroom below 950; SHA-256 `7a5ef4af147a35f2a7e3380c6d8c8f87f1d2c8cf3b115376111572402a04f488`).
- **1-Hop Warm Discovery (Inside the 18 Domain Topics, [`03` §3](03-agent-first-mcp-and-verification.md)):** SDF & Voxel records live directly inside **`fields`** (primitives, blends, trims, `.vox`, coexistence, contouring), **`materials`** (N-slot/dual/paint/scattering), **`render`** (mixed-scene tracing/tolerances), **`animation`** (FK/caged SDF rigs), and **`simulation`** (native SDF collision), addressable in 1 call via `inspect(topic:"fields", page:"sdf.sweep")` at `<= 560` tokens/page. Packed in RX `.rodata` with 24-byte stride / 8-byte aligned LZ4 index entries (`rlen <= 4096` guard).
- **Automatic `field` Invariants & Unified Findings:** Enforced automatically on every `SdfField`/`VoxelGrid` entering eval/export (no caller profile bitmask needed!): `SDF_LIPSCHITZ`, `SDF_EMPTY_BOUNDS`, `SDF_TRIM_DEGENERATE`, `FIELD_BRICK_BUDGET`, `SDF_UV_TRANSFER_SEAM`, `SDF_WARP_UNCERTIFIED`, `VOX_GRID_INVALID`, `VOX_FIDELITY`.

---

## 3. Pure Kyogre Assembly Data Structures: Unified 2-Level Sparse `BrickTree`

One unified `BrickTree` (`src/l2_core/brick_tree.asm`) backs **`SdfField`**, **`VoxelGrid`**, and **OpenVDB** fog/level-set/fluid grids inside existing `ID_VO` (`VolumePayloadHeader`), eliminating 3× tree duplication and fixing dense macro-grid blowup on sparse/signed scenes. Redundant interior hashes and duplicate aux-brick pointers are removed — **`CowChunk.content_hash` (256-bit BLAKE3) and `EpochEntry` (128 B) are the sole hashing authorities**:

```kyogre
// ---- VolumePayloadHeader (16 B) — Tagged inside existing ID_VO = 13 ----
VOL_KIND_VDB_GRID       = 0
VOL_KIND_SDF_FIELD      = 1
VOL_KIND_VOXEL_GRID     = 2
VOL_KIND_HYBRID_SDF_VDB = 3

struct VolumePayloadHeader
    vol_kind:  u32   // +0   VOL_KIND_*
    flags:     u32   // +4
    body_ptr:  u64   // +8   *SdfFieldHeader | *BrickTreeHeader
end
assert VolumePayloadHeader.SIZE == 16

// ---- SdfFieldHeader (96 B = 1.5 cache lines; zero duplicate Merkle hashes!) ----
struct SdfFieldHeader
    bbox_min:          f32[3]  // +0   conservative object-space AABB min
    lipschitz_global:  f32     // +12  global certified L_max >= 1.0
    bbox_max:          f32[3]  // +16  conservative object-space AABB max
    narrow_band_obj:   f32     // +28  object-space narrow-band half-width B * h
    op_tape_chunk:     u64     // +32  *CowChunk -> SdfOpNode[op_count]
    param_pool_chunk:  u64     // +40  *CowChunk -> Bezier/RMF/Poly/Mat params
    brick_tree_ptr:    u64     // +48  *BrickTreeHeader (0 if pure analytic)
    cage_warp_ptr:     u64     // +56  *SdfTetCageHeader (0 if rigid)
    backing_mesh_id:   u64     // +64  IdHandle of authoritative source Mesh (0 if analytic)
    op_count:          u32     // +72
    flags:             u32     // +76  b0=ANALYTIC, b1=BRICK_BAKED, b2=HYBRID, b3=WARPED
    default_mat_id:    u32     // +80
    eval_stack_depth:  u16     // +84  max Override subgroup stack depth (<= 16)
    avoid_reg_count:   u16     // +86  protected Avoid register slots (<= 4)
    _reserved:         u64     // +88..95
end
assert SdfFieldHeader.SIZE == 96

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
    color_rg_f16x2:  u32       // +24  packed linear R,G (f16x2)
    color_ba_f16x2:  u32       // +28  packed linear B,A (f16x2)
    p:               f32[8]    // +32..63 inline parameters
end
assert SdfOpNode.SIZE == 64

// ---- Unified 2-Level Sparse BrickTreeHeader (128 B = 2 cache lines) ----
// Backs SDF snorm16 narrow bands, MagicaVoxel u8 palettes, AND OpenVDB fog/fluid grids!
BRICK_FMT_SDF_SNORM16 = 0      // 10^3 apron i16 (2,048 B -> 31/chunk in 64 KiB CowChunk)
BRICK_FMT_VOXEL_U8    = 1      // 8^3 Morton u8  (  512 B -> 127/chunk in 64 KiB CowChunk)
BRICK_FMT_SCALAR_F16  = 2      // 8^3 f16 fog    (1,024 B -> 63/chunk in 64 KiB CowChunk)
BRICK_FMT_VEC3_F16    = 3      // 8^3 vec3 vel   (3,072 B -> 21/chunk in 64 KiB CowChunk)

struct BrickTreeHeader
    origin:            f32[3]  // +0   object-space grid origin
    voxel_size:        f32     // +12  independent per-object pitch h
    inv_voxel_size:    f32     // +16  1.0 / h
    narrow_band_scale: f32     // +20  snorm16 unit scale B * h (for BRICK_FMT_SDF_SNORM16)
    brick_format:      u16     // +24  BRICK_FMT_*
    flags:             u16     // +26  b0=HAS_MAT_AUX, b1=HAS_PROV_AUX
    tile_count:        u32     // +28  active BrickTile4x4x4 (32^3 voxel) tiles
    brick_count:       u32     // +32  active 8^3 leaf bricks
    chunk_count:       u32     // +36
    tile_index_chunk:  u64     // +40  *CowChunk -> sparse (i32 tx,ty,tz) -> tile_idx map
    tile_chunks_ptr:   u64     // +48  *CowChunk -> u64[] table of 64 KiB BrickTile4x4x4 chunks (63/chunk)
    leaf_chunks_ptr:   u64     // +56  *CowChunk -> u64[] table of 64 KiB leaf brick chunks
    aux_chunks_ptr:    u64     // +64  *CowChunk -> u64[] table of 64 KiB aux chunks (15x 4096B prov/mat/chunk!)
    palette_chunk:     u64     // +72  *CowChunk -> 256-entry .vox RGBA + MATL table (0 if non-voxel)
    merkle_root:       u8[32]  // +80..111  BLAKE3-256 over child CowChunk.content_hash values
    _reserved:         u8[16]  // +112..127
end
assert BrickTreeHeader.SIZE == 128

// ---- MacroCell (16 B; 64 MacroCells = 1024 B BrickTile4x4x4 covering 32^3 voxels) ----
// Single authoritative owner of aux_brick_idx (no duplicate indices in leaf bricks!).
struct MacroCell
    d_min_snorm16:  i16        // +0   min normalized band value in 8^3 leaf
    d_max_snorm16:  i16        // +2   max normalized band value
    lipschitz_u8:   u8         // +4   upward-rounded 1 + q/16 (0xFF => read wide f32 L_max from tile aux)
    aux_flags:      u8         // +5   b0=HAS_MAT, b1=HAS_PROV, b2=HAS_SHARP
    flags:          u16        // +6   b0=ACTIVE_SURFACE, b1=SOLID_UNIFORM, b2=EMPTY_UNIFORM
    brick_idx:      u32        // +8   0xFFFFFFFF = uniform empty/solid tile
    aux_brick_idx:  u32        // +12  single authoritative index into aux_chunks_ptr (0xFFFFFFFF = none)
end
assert MacroCell.SIZE == 16

// ---- SdfBrick8x8x8 (2048 B = 32 cache lines; 31 bricks pack into one 64 KiB CowChunk) ----
struct SdfBrick8x8x8
    coord_i16:      i16[3]     // +0   tile-relative or signed brick coord
    flags:          u16        // +6   b0=DIRTY_EIKONAL, b1=HAS_SHARP_FEATURE
    d_min_snorm16:  i16        // +8
    d_max_snorm16:  i16        // +10
    _reserved:      u32[9]     // +12..47 (zero duplicate hashes or aux indices!)
    dist_snorm16:   i16[1000]  // +48..2047  10x10x10 apron-padded normalized snorm16 signed distances
end
assert SdfBrick8x8x8.SIZE == 2048

// ---- SdfSurfProvVoxel (8 B) -> 512 voxels = 4096 B; 15 bricks pack into ONE 64 KiB CowChunk! ----
// (Fixes the 64 B CowChunk header overflow: 15 * 4096 = 61,440 B <= 65,472 B payload!)
struct SdfSurfProvVoxel
    nearest_tri_id: u32        // +0   backing triangle index (0xFFFFFFFF = analytic)
    chart_id:       u16        // +4   UV chart / island ID
    flags:          u16        // +6   b0=SEAM_BOUNDARY, b1=FLIPPED_HANDEDNESS, b2=MULTI_SHEET_AMBIG
end
assert SdfSurfProvVoxel.SIZE == 8

// ---- Unified Mixed-Scene TLAS Instance (64 B = 1 cache line) ----
struct TlasInstance
    inv_xform_3x4:    f32[12]  // +0..47  world-to-local 3x4 affine matrix
    blas_offset_u32:  u32      // +48     byte offset into buf0
    prim_kind_flags:  u32      // +52     [3:0]=kind (0=TRI,1=SDF_ANALYTIC,2=SDF_BRICK,3=SDF_HYBRID,4=VOXEL,5=CURVE,6=VDB)
    sigma_min:        f32      // +56     exact smallest singular value 1/||A^-1||_2 (affine shear safe!)
    obj_id_mat_base:  u32      // +60     [15:0]=object_id (overflows via remap table), [31:16]=base_mat_id
end
assert TlasInstance.SIZE == 64
```

---

## 4. Tier-2 Unified Wavefront SDF & Scattering Path Tracer

Absorbed directly into Tier-2 Wavefront ([`05` §2.2](05-rendering-and-live-preview.md)), sharing `buf0..buf3`, `bsdf_core`, `ocio_lut`, `light_tree`, `denoise_atrous`, and **1 portable Adreno-safe (`<= 31` vregs, `local=(64,1,1)`, `<= 16 KiB` LDS) GPU profile** across all GPUs (`FEAT_GPU_RDNA64` optional post-M8):
1. `wf_sdf_trace_primary` (`30` vregs): TLAS BVH2 -> `BrickTile4x4x4` `MacroCell` 3D DDA empty-space skip -> `snorm16` trilinear eval (or analytic op-tape / 1-step **16-vreg Tetrahedral Cage inverse-warp**) with Keinert $\omega = 1.6$ over-relaxation + step-back -> `HitQueue`.
2. `wf_sdf_eval_grad_mat` (`28` vregs): 4-tap tetrahedral normal (inside one $10^3$-padded brick; pulled back via vertex-smoothed $J_{W^{-1}}^T \nabla f_0$ for caged warps) + `SdfSurfProvVoxel` exact backing-triangle corner UV/weight fetch + decoupled N-slot material mix -> feeds directly into shared `wf_shade_surface`!
3. `wf_volume_scatter` (`31` vregs): Unified volume + SDF scattering kernel — traces exact first boundary exit $t_{\text{exit}}$ via inverted field $-d(\mathbf{p})$ refined to tolerance, then runs Woodcock/ratio-tracking strictly within $[0, t_{\text{exit}}]$ with Henyey-Greenstein phase sampling & Light-Tree NEE!
4. **CPU `f64` Certified Path:** Evaluates authoritative precise descriptors (analytic `f64` / backing mesh BVH / widened brick quantization bounds — never claiming `f64` exactness from quantized GPU bricks alone!) for final certified renders, `?raycast`/`?clearance`, native SDF collision, and MDC export.

---

## 5. Watertight 2:1 Balanced Adaptive Manifold Dual Contouring (`src/l3_domain/sdf/export_mesh.asm`)

1. **2:1 Balanced Adaptive Octree:** Subdivide active cells where QEF residual exceeds $\epsilon_{\text{qef}}$ while maintaining strict 2:1 neighbor-depth balance.
2. **Exact Hermite Crossings & Givens-QR + 3×3 Jacobi SVD QEF (`f64` SIMD):** Solves creases and corners without squaring condition numbers, falling back cleanly to constrained boundary QEF or `surface_nets`.
3. **Schaefer–Ju–Warren Multi-Sheet Split + Minimal-Edge Transition Stitching + Explicit Validation:** Emits one vertex per face-connected sheet, stitches transitions across minimal edges, and **always runs the `solid` or `surface` mesh validator** on the output (never assuming QEF rank guarantees an embedded solid!). `sdf.trim(..., mode:"surface")` validates as open `surface` with shared boundary vertices and no forced cap.
4. **Corner Attribute & Weight Projection:** Resolves `SdfSurfProvVoxel` (refining `MULTI_SHEET_AMBIG` cells against the backing BVH) -> original triangle face corners per exported corner (zero UV seam blur), normalizes bone weights in bone-ID order (`bind:"rest"` vs detached `bind:"posed"`), and emits the always-present fidelity report.

---

## 6. Kyogre `std/` Impact, Roadmap Alignment & Conformance Fixtures

- **Zero New P0/P1 Kyogre `std/` Gaps** beyond [`sharkkhq/kyogre#5`–`#13`](07-kyogre-stdlib-gaps-and-roadmap.md).
- **Roadmap Alignment:** Fully harmonized with [`07-kyogre-stdlib-gaps-and-roadmap.md` §3](07-kyogre-stdlib-gaps-and-roadmap.md) (M1 unified `BrickTree` + `.vox` + security/WAL -> M2 CPU draft live preview -> M3 analytic SDFs + 18+root LZ4 registry -> M4 Tier-2 Unified Wavefront GPU/CPU + exit-bounded scattering -> M5 Mesh-SDF + 2:1 Adaptive MDC -> M6 Certified Tet-Cage Warps -> M7 Native SDF Collision/CCD -> M9–M10 full interchange & 10M fuzz).
- **Required Conformance Fixtures:** (1) Ellipsoid repeated-axis/center/pole, tapered-helix meridian, Sweep global reach, and Chamfer $(L_a+L_b)/\sqrt{2}$ tests; (2) Pure Avoid limiter + Groove/Engrave/Trim-surface tests; (3) Closed textured mirrored-UV UDIM + B-Bone Mesh-SDF swept across Lattice/Shrinkwrap/DQ poses proving zero UV seam blur & rest-brick reuse; (4) Mixed Tri+SDF+Voxel shadows + thin-air-gap exit-bounded Woodcock scattering; (5) 2:1 balanced Adaptive MDC cross-level watertightness + native SDF CCD; (6) Workspace `openat2` path-jail, decompression-bomb, WAL crash-replay, and byte-identical 648-token cold `tools/list` on both `sysv_x64` and `aapcs64`.
