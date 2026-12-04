# 08 — Native SDF & Voxel Toolkit: 24-Feature Contract, Exact Mathematics & Full Authoring Coexistence Pipeline

> **Provenance:** Co-designed and adversarially cross-reviewed by **GPT-6.2 Sol** and **Gemini 4 Neon**, modeled on **MagicaCSG (`0.1.0`–`0.7.7`)** and **MagicaVoxel**, and integrated natively into **Regigigas** (Blender `5.4.0 alpha` / pure Kyogre assembly).
>
> **Core Principle:** `SdfField` and `VoxelGrid` are **first-class, non-destructive native payloads** inside Regigigas's existing `Volume (VO)` component — keeping all **39 Blender ID kinds** and **7 GeometrySet components** intact. Converting a triangle mesh into an SDF/voxel-ish representation (`mod.to_sdf` / `mod.to_voxel`) creates a typed representation boundary without destroying the source mesh, UVs, textures, wraps, Armature skeleton, animations, modifiers, or simulation dependencies.

---

## 1. Representation & Distance Certification Model

| Representation | Semantics | Storage Boundary |
| :--- | :--- | :--- |
| **`Sdf<2>`** *(2D `DistanceField`)* | Planar 2D signed region (or explicitly unsigned open curve) evaluated before lifting to 3D. | Immutable Model IR value with oriented plane/frame & finite support. |
| **`Sdf<3>`** *(3D `DistanceField`)* | Analytic CSG tree, mesh-backed field, sparse narrow-band brick tree, or hybrid 3D field. | Tagged `VolumeRef` (`VOLUME_DISTANCE`) inside `KIND_VOLUME` / `Geometry::Volume`. |
| **`VoxelGrid`** | Sparse integer lattice (`8³` bricks) with explicit index-to-object pitch, occupancy, palette indices (1–255; 0 = empty), and `.vox` `MATL` properties (`diffuse`/`metal`/`glass`/`emit`/`cloud`). | Tagged `VolumeRef` (`VOLUME_VOXELS`) inside `KIND_VOLUME` / `Geometry::Volume`. |
| **`Volume` (OpenVDB)** | Named typed grids (`level_set` vs `fog` density kept strictly distinct); backed internally by the same unified 2-level sparse `BrickTree` ([`09`](09-sdf-language-and-kyogre-runtime.md), [`10`](10-simplicity-and-complexity-budget.md)). | Tagged `VolumeRef` (`VOLUME_GRID`) inside `KIND_VOLUME`. |

- **Sign & Units:** Solids satisfy $f < 0$ inside, $f = 0$ on the boundary, $f > 0$ outside. Open/trimmed unsigned surfaces carry a distinct qualifier (no interior; interior-dependent ops require explicit shelling). All lengths (`pitch`, `band`, `width`, `depth`, `fillet`) are object-space lengths unless world-space is declared.
- **Distance Classes:** Every field declares one of:
  1. `exact_distance` ($L = 1$, exact Euclidean distance to boundary within numerical tolerance),
  2. `bounded_field` (exact zero set and sign, certified Lipschitz upper bound $L \ge 1$ over stated region so safe step is $\Delta t \le |f(\mathbf{p})|/L$), or
  3. `sampled_field` (sparse narrow-band `snorm16` brick reconstruction with explicit quantization + interpolation error tracked separately from source deviation).
- **Two Explicit Evaluation Precision Profiles (Reconciling GPU `ShaderIr` Speed vs. Exact Certification):**
  - **Interactive Preview Profile (GPU `ShaderIr` `f32`, 60 FPS, Adreno `<= 31` vregs):** Scalar `f32` Keinert over-relaxation ($\omega = 1.6$ with automatic step-back when $|d_i| + |d_{i-1}| < \omega |d_{i-1}|$) scaled by brick-local conservative $1/L_{\max}$.
  - **Certified Final / Export / Collision Profile (CPU `f64` AVX2/NEON):** Outward-rounded / ULP-widened `f64` interval bounds $[\ell, u]$ over region steps, interval subdivision for tangent roots, and safeguarded Newton-secant root refinement. Unresolved cells are reported explicitly — never silently treated as misses.

---

## 2. Complete MagicaCSG (24 SDF Capabilities) + MagicaVoxel (`VOX-01`) Capability Contract

Every capability below maps 1:1 to canonical Regigigas script operators, Kyogre assembly kernels, and warm 1-hop domain topics (`fields`, `materials`, `render`, `animation`, `simulation`, `scene`, `preview` — **0 added cold tokens**):

| ID | Feature | Canonical Operators | Reconciled Functional & Mathematical Contract |
| :---: | :--- | :--- | :--- |
| **SDF-01** | **Interactive SDF Path Tracer** | `render.settings(engine:"path_trace", sdf_tol:, sdf_steps:)` (standard render dispatches native mixed-scene intersections automatically) | Native implicit intersection inside the unified mixed-scene TLAS BVH (`RayInstance` — seamless bounces/shadows/refraction between tri-meshes, `DistanceField`s, and `.vox` grids). Interactive 60 FPS GPU wavefront + temporal reprojection + 5-pass À-Trous denoiser; certified CPU `f64` reference path over authoritative precise descriptors. |
| **SDF-02** | **Scene Editor, Instancing & Multi-Project** | `scene.use(...)`, `object(data:)`, `collection`, `instance(proto, xform:, overrides:)` | Full `Store` multi-Scene (covering Blender Scenes & MagicaCSG Multiple Projects), Collection, View Layer, Parenting, Group FK (ordinary group transforms), Image Reference planes (`empty(image:...)`), Undo/CoW, Library Link/Override, and nested instancing. |
| **SDF-03** | **Independent Volume Resolution** | `sdf.bricks(field, pitch:, band:, error:)`, `voxel.resample(...)` | Per-object independent brick pitch $h$ (e.g., `0.1 mm` hero face beside `2 cm` wall in the same scene), independent of render pixels or other objects. Exceeding memory budget fails cleanly (`FIELD_BRICK_BUDGET`) rather than silently coarsening. |
| **SDF-04** | **SDF Trim** | `sdf.trim(field, clip:, mode:"solid"\|"surface"\|"shell", thickness:, cap:)`, `sdf.clip(kind:"plane"\|"curved"\|"bent", ...)` | `solid` intersects oriented negative-inside clip (tagged cap); `surface` clips the open zero set as a manifold-with-boundary (`surface` mesh intent, no forced cap); `shell` extracts a band $|d| - t/2$ with optional closed rim (note: shelling a non-exact bounded field is bounded, not uniform geometric thickness unless re-distanced). Curved/bent clips use certified carriers ($L_{\text{bend}} = 1/(1 - |k| r_{\max})$). |
| **SDF-05** | **Nested Group Array Transform** | `array(group, kind:, count:, step:, ...)` | References the entire evaluated subgroup (preserving boolean & material scope); nested parent-after-child composition with overflow-checked counts and stable instance paths. |
| **SDF-06** | **Mesh SDF** | `to_sdf(mesh, sign:"closed"\|"unsigned"\|"shell"\|"winding")` + optional `sdf.bricks(...)` | Live mesh-backed field (retaining all source channels automatically — no redundant `storage:`/`keep:` flags!); exact BVH Voronoi closest-triangle distance + Hierarchical **Generalized Winding Number (GWN)** sign, 8-direction Eikonal fast-sweeping narrow-band bake, and **8 B/voxel surface provenance bricks** preserving full Blender authoring (§4). |
| **SDF-07** | **Helix SDF** | `sdf.helix(radius:, pitch:, turns:, tube:, phase:, hand:, cap:)` | Finite helical spine $(R(\phi)\cos\phi, R(\phi)\sin\phi, h p \phi/(2\pi))$ supporting constant & tapered $R(\phi) = R_0 + \alpha\phi$. Meridian projection $\phi_{\text{mer}} = \frac{\alpha(\rho - R_0) + bz}{\alpha^2 + b^2}$ bounds all candidate turns, isolating all stationary roots + endpoints ($L=1$). |
| **SDF-08** | **Sweep SDF** | `sdf.sweep(profile, path:, frame:"rmf"\|"explicit", twist:, scale:, cap:)` | Sweeps any `Sdf<2>` along a 3D spline using **Bishop Rotation-Minimizing Frames** (Double-Reflection). Requires **global injectivity / reach certification** (not just local $\kappa r < 1$, which misses self-overlap of distant path sections!) or explicit swept-union brick bake. Exact aligned Lipschitz bound $L_{\text{sweep}} \le L_f + \frac{|\sigma'||f - u\cdot\nabla f| + r|\omega'|L_f}{1 - \kappa r}$; exact end-caps using $\max(\Delta_\parallel, 0)^2$. |
| **SDF-09** | **Glyphs SDF** | `sdf.glyphs(text, font:, size:, layout:, axes:, fill:)` | Pinned TrueType/OpenType font bytes + variable axes -> exact quadratic/cubic contour winding & signed distance via analytic 2D BVH (hero zoom) or 16×16 `CowChunk` 2D narrow-band tiles (paragraphs), lifted via exact 3D extrusion/bevel ($L=1$). |
| **SDF-10** | **SVG SDF** | `sdf.svg(asset, units:, viewbox:, fill:, strokes:)` | Resolves SVG `<path>` curves, transforms, viewBox, non-zero/even-odd holes, stroke width/join/cap/dash, and element IDs for attribution; pins external refs inside host input roots and discloses dropped raster/filter features. |
| **SDF-11** | **Instanced CSG SDF** | `instance(...)`, `sdf.group(...)`, unified `union`/`cut`/`intersect` | Instances an entire CSG DAG or brick tree as a first-class boolean operand. Uses exact smallest singular value $\sigma_{\min}(A) = 1/\|A^{-1}\|_2$ of the $3\times 3$ linear part ($d_{\text{world}} = \sigma_{\min} \cdot d_{\text{local}}$) so general affine shear stays strictly conservative. |
| **SDF-12** | **Circle Family SDF** | `sdf.circle(kind:"circle"\|"annulus"\|"pie"\|"arc"\|"horseshoe"\|"vesica"\|"moon"\|"egg"\|"rounded_disc", ...)` | Exact analytical $L=1$ `Sdf<2>` primitives (analytical `moon`, 4-arc $C^1$ `egg`, Voronoi `vesica`, capped `arc`/`horseshoe`, and 3D dilated `rounded_disc`). |
| **SDF-13** | **Variable Fillet Polygon/Polyline** | `sdf.polyline(points, closed:, fillets:, constraint:"shrink"\|"error", radius:)` | Per-vertex circular-arc corner filleting (scalar `fillets:2mm` = uniform; list `[2mm,3mm,...]` = per-vertex — no `uniform:` flag needed!) with non-overlap tangent clamping $l_i^{\text{eff}} = \min(l_i, \frac{L_{i-1}l_i}{l_{i-1}+l_i}, \frac{L_i l_i}{l_i+l_{i+1}})$ and exact closed winding or open tube ($L=1$). |
| **SDF-14** | **Variable Fillet High Quality Bezier** | `sdf.bezier(segments:, radii:, fillets:, colors:, closed:)` | Direct quadratic (Cardano/Viète) and cubic (Bernstein hull bracket + safeguarded Newton-Halley) closest-point solving — zero polyline faceting! Exact per-join fillets, Gauss-Legendre arc-length $s(t)$ variable radius ($L = \sqrt{1+(\max|R'|)^2}$) and scene-linear variable colors. |
| **SDF-15** | **High Quality Ellipsoid** | `sdf.ellipsoid(radii:)` | Exact Euclidean $L=1$ distance via shifted Lagrange solver $\delta = t + r_{\min}^2$ with safeguarded Newton-bisection. Handles spheres, repeated-axis spheroids (minimum eigenspace projection), center, and full $r_i^2$-weighted evolute without division by zero. |
| **SDF-16** | **Subgroup Boolean** | `sdf.group(steps:, mode:"passthrough"\|"override"\|"collapsed", op:, ...)` | Multi-level hierarchical CSG folds: **Passthrough** splices children with own ops into parent; **Override** sets default child op/blend on immediate children (keeping nested `collapsed` atomic); **Collapsed** evaluates an isolated local fold (optional brick sampling via explicit `sdf.bricks`). |
| **SDF-17** | **2D Subgroup SDF** | `sdf.group(...)` on `Sdf<2>` + `sdf.extrude`/`revolve`/`sweep`/`onion` | Full 2D CSG/blend subgroups on a shared oriented plane before exact $L=1$ 3D lifting (extrude, beveled extrude, revolve, Bishop sweep, 2D/3D onion shell). |
| **SDF-18** | **Advanced Revolve/Array Transform** | `sdf.revolve(profile, axis:, start:, sweep:, pitch:, offset:, cap:)`, `array(kind:"linear"\|"radial"\|"grid"\|"polar"\|"tapered"\|"stepped", ...)` | Partial/helical/screw/offset revolve with explicit caps; bounded integer-domain arrays evaluating neighboring cells for overlapping/cross-cell smooth blends without modulo artifacts. |
| **SDF-19** | **Advanced Mirror Transform** | `mirror(field, kind:"planes"\|"dihedral"\|"radial"\|"kaleidoscope", planes:, axis:, order:, seam:)` | Exact isometric multi-plane & finite $D_n$/kaleidoscopic reflection groups ($L=1$) with seam-bounded smooth blending and explicit tangent handedness flip on reflections. |
| **SDF-20** | **Groove / Chamfer / Avoid & Blends** | Unified `union`/`cut`/`intersect(a, b, geo_blend:, mat_blend:)` | Exact closed-form `hard`, `smooth`, `cubic`, `exp`, `chamfer`, `stairs`, `columns`, `groove`, `engrave`, `tongue`, and pure `avoid` limiter (§3) with fully decoupled geometry vs. color/material blend widths. |
| **SDF-21** | **Advanced Cone Mode** | `sdf.cone(h:, r0:, r1:0, angle?:, round:0, wall?:, curve:0, cap:true)` | One orthogonal constructor covering all MagicaCSG cone modes: `r1=0` standard, `r1>0` frustum, `angle:` Iso Cone ($r_0 = h\tan(\text{angle}/2)$), `round>0` capsule-frustum/fillet, `wall:` hollow shell, `curve!=0` concave/convex quadratic Bezier meridian — all freely composable! |
| **SDF-22** | **Dual/N Materials & Paint Strokes** | `sdf.materials(field, slots:, color_blend:, mat_blend:)`, `sdf.paint(...)` | One N-slot normalized closure blend API (2-slot A/B specialized internally); decoupled `geo_blend`, `color_blend`, `mat_blend`; ordered paint-only strokes mutating only `mat_hash` (zero distance/BVH invalidation!). |
| **SDF-23** | **Scattering Materials** | `sdf.medium(field, shader:, density:, majorant:, overlap:, space:)` | Homogeneous & heterogeneous scattering, absorption, emission, and Random-Walk SSS directly inside negative-SDF interiors without meshing, using **exit-bounded Woodcock/ratio-tracking** (§3.2). |
| **SDF-24** | **Mesh Export** | `to_mesh(field, method:"qef"\|"surface_nets", adaptive:, quads:, tol:, bind:, require:, loss:)` | **2:1 balanced Adaptive Manifold Dual Contouring** (Hermite Givens-QR + 3×3 Jacobi SVD QEF + Schaefer-Ju-Warren multi-sheet split + minimal-edge transition stitching), explicitly validated against `solid` (`WT=ok NM=0`) or `surface` intent + Surface Nets fallback + corner UV/color/material/weight transfer. |
| **VOX-01** | **MagicaVoxel Indexed Voxels** | `load/save(..., format:"vox")`, `voxel.{grid,attach,erase,fill,select,remap}`, `to_voxel`, `to_sdf`, `to_vdb`, `from_vdb` | Sparse `8³` palette-indexed bricks (indices 1–255 preserved distinctly even with duplicate RGBA), full `.vox` `MATL` mapping (`diffuse`/`metal`/`glass`/`emit`/`cloud`), scene graph/instances/layers/animation frames, voxel edit/select/remap ops, explicit `center`/`any`/`coverage` voxelization, and same-lattice `Voxel -> SDF(cells) -> Voxel` round-trip. |

---

## 3. Reconciled Boolean, Groove, Engrave, Avoid & Scattering Semantics

Let $a = f_A(\mathbf{x})$, $b = f_B(\mathbf{x})$, $m = \min(a, b)$, $d = |a - b|$, $k > 0$, $t = \max(0, 1 - d/k)$ (intersection/difference apply the soft-min operator $U$ to complements: $-U(-a, -b)$ and $-U(-a, b)$):

| Operator | Exact Reconciled Formula | Certified Lipschitz Bound |
| :--- | :--- | :--- |
| **`hard`** | $\min(a, b)$ / $\max(a, b)$ / $\max(a, -b)$ | $\max(L_a, L_b)$ |
| **`smooth` / `cubic`** | $m - \frac{1}{4}k t^2$ / $m - \frac{1}{6}k t^3$ | $\max(L_a, L_b)$ (convex gradient weights sum to 1) |
| **`exp`** | $m - \frac{k}{2\lambda}[\log(1 + e^{-\lambda d/k}) - \log(1 + e^{-\lambda})]_+$ ($\lambda > 0$) | $\max(L_a, L_b)$ |
| **`chamfer`** | $\min\!\big(m,\; (a + b - k)/\sqrt{2}\big)$ | **$(L_a + L_b)/\sqrt{2}$** *(exact $1$ when $\nabla a \perp \nabla b$; worst-case $\sqrt{2}$ when aligned!)* |
| **`stairs` / `columns`** | Continuous periodic $n$-step triangle / $n$-cylinder profile in $(a \pm b)/\sqrt{2}$ | $(L_a + L_b)/\sqrt{2}$ |
| **`groove`** *(diff)* | $\max\!\big(a,\; \min(a + \text{depth},\; \text{width}/2 - |b|)\big)$ (centered strictly on $B = 0$) | $\max(L_a, L_b)$ |
| **`engrave`** *(diff)* | $\max\!\big(a,\; (a + \text{depth} - s|b|)/\sqrt{1 + s^2}\big)$ ($s > 0$; $s = 1 \Rightarrow 45^\circ$ V-cut) | $(L_a + s L_b)/\sqrt{1 + s^2}$ (up to $\sqrt{2}$ for $s=1, L=1$) |
| **`tongue`** *(union)* | $\min\!\big(a,\; \max(a - \text{depth},\; |b| - \text{width}/2)\big)$ (dual of `groove`) | $\max(L_a, L_b)$ |
| **`limit`** *(alias `avoid`)* | $F = H + g(D)(G - H)$, $u = \operatorname{clamp}((D - c)/w, 0, 1)$, $g = u^2(3 - 2u)$, $D = \min_i d_{\text{protect},i}$ | $\max(L_H, L_G) + \frac{3 L_D}{2 w}\sup_{\text{band}} |G - H|$ |

- **Blend Limiter (`sdf.blend("limit", ...)`, alias `"avoid"`):** Suppresses the fillet/blend bulge inside protected clearance $c$ and feathers smoothly over $w$ without hard-notching $B$ (matching MagicaCSG); `strict: true` rejects overlap with the protected clearance. If hard carving against $P$ is desired, simply compose ordinary `cut(b, P)` before `limit`.
- **Decoupled Material/Color Blend:** `color_blend` and `mat_blend` evaluate independent $h_{\text{mat}} \in [0, 1]$ (or `sdf.mix("geo_guard")` to stop material bleed at limiter guards).
- **Exit-Bounded Woodcock Scattering (Fixing Air-Gap Tunneling):** Inside a negative-SDF Scattering Material ($d(\mathbf{p}) < 0$), the path tracer first traces the **exact first boundary exit** $t_{\text{exit}}$ along the ray using the inverted field $-d(\mathbf{p})$ (refined to tolerance), then samples Woodcock/ratio-tracking free-flight strictly within $[0, t_{\text{exit}}]$; if $s \ge t_{\text{exit}}$, the ray advances to $t_{\text{exit}}$ and triggers exact boundary refraction/exit!

---

## 4. Full Authoring Coexistence Pipeline (`Mesh <-> SDF <-> Voxel`)

Converting a triangle mesh to a `DistanceField` / `VoxelGrid` (`mod.to_sdf` / `mod.to_voxel`) **never** destroys authoring capabilities. The source `Mesh` remains live in `Store` and `EvalGraph`:

### 4.1 Textures, UVs, UDIMs & Shader Graphs (Zero Seam Blur!)
- **Compact 8 B/Voxel `SurfaceBrick` (`SurfaceRef`):** Instead of storing & trilinearly blurring raw `uv_f16x2` or bone weights across voxels (which destroys UV seams, UDIM tiles, mirrored tangent frames, and bone normalization!), every active surface brick stores `(nearest_tri_id: u32, chart_id: u16, flags: u16)` = **4,096 B per $8^3$ leaf**, packed **15 bricks (`61,440 B`) per 64 KiB `Chunk`** (accounting for the 64 B `Chunk` header!).
- **Exact Corner Barycentric Sampling:** At ray-hit or mesh-export time, Regigigas computes exact closest-point barycentrics on the backing triangle (`nearest_tri_id` + 1-ring seam check when `flags & SEAM_BIT`; ambiguous multi-sheet cells refine against the backing BVH) and interpolates original **face-corner** UVs, UDIM tile addresses, tangent handedness, and vertex colors — keeping every UV seam razor-sharp!
- **New CSG / Cut Surfaces:** Follow an explicit `attrs: sdf.transfer(uv:, weights:, fallback:)` policy (`source_project` within `max_distance`, cutter-local UVs, generated chart, or triplanar coordinates) — never silently smudging UVs.
- **Paint-Only Strokes:** Bind to source barycentrics, rest coords, or world coords; mutate only `mat_hash` (zero distance/BVH rebuild!).

### 4.2 Wraps & Deformers (Lattice, Curve, Simple Deform, Surface Deform, Shrinkwrap)
Every deformer across a Mesh/SDF boundary uses one of three explicit, deterministic modes (never silently switching modes on failure):
1. **Certified Piecewise-Affine Tetrahedral Cage (`mode:"cage"`, primary GPU-friendly fast path):** Wraps the rest-space SDF in a conforming tetrahedral cage driven by **Lattice**, **Curve**, **Surface Deform**, **Shrinkwrap** (projecting the bound surface/cage into a certified outer band, since nearest-surface projection itself is many-to-one!), or **Armature**. Every tet precomputes its exact 1-step affine inverse $M_t^{-1}$ and constant spectral norm $L_t = \|J_{W^{-1}}\|_2 = \sigma_{\max}(M_t^{-1})$, certifying $\det(J_t) > 0$, face conformity, coverage, and absence of nonlocal overlap at commit time (~16 vregs on Adreno!). Shading normals pull back via vertex-smoothed $J_{W^{-1}}^T \nabla f_0$ to eliminate $C^0$ tet-face kinks. Folded cages report `SDF_WARP_UNCERTIFIED` explicitly.
2. **Analytic / Continuous Inverse Warp (`mode:"inverse"`, CPU certified or simple analytic deformers):** Exact closed-form inverse for invertible Simple Deform (twist/bend/taper/stretch) and certified Lattice/Curve domains; continuous Gauss-Newton LBS/DQ reserved for CPU-certified evaluation when requested.
3. **Evaluated Frame / Rest-Space Brick Cache (`sdf.frame_cache` / `run(bake(...))`):** Evaluates the full Blender mesh stack at exact ticks and caches sparse signed bricks for cloth, soft-body, fluid, or topology-changing Geometry Nodes.

### 4.3 Skeletons, Rigging & Animation (Armatures, B-Bones, IK/iTaSC, 29 Constraints, Shape Keys, NLA, Drivers)
The existing `Depsgraph` evaluates Slotted Actions, F-Curves, NLA, W^X bytecode Drivers, 29 Constraints, and IK/iTaSC at exact rational ticks across three native SDF rigging modes:
1. **Bone-Attached Native SDF Subgroups:** Bind `sdf.group` / `sdf.instance` paths to rest/pose bones & B-Bone segments via explicit bind matrices (exact $L = 1$ rigid leaves, smooth-blended across joints with $L \le 1$, zero re-baking per frame!).
2. **Skinned Mesh-SDF:** Preserves original mesh weights, bind matrices, UVs, and material slots. Uses swept bone/capsule broad-phase + **certified tetrahedral cage BVH** driven by LBS or Dual-Quaternion skinning (with pre-skin Shape Keys updating rest source) so posed animated Mesh-SDFs path-trace interactively while keeping original textures & weights intact!
3. **Dynamic Frame Cache:** Per-tick brick sequences (`.bphys` / digest-linked sidecar / `.vdb`) for extreme deformation or topology changes; uncached substeps never silently reuse stale frames.

### 4.4 Modifiers, Geometry Nodes, Physics & Loss Disclosure
- **Non-Destructive Stack:** `mod.to_sdf`, `mod.to_voxel`, `mod.to_mesh`, and `mod.sdf_warp` slot cleanly into the 85-modifier stack. Mesh edit, sculpt, Multires, Dyntopo, UV edit, and weight paint keep targeting the live source branch!
- **Geometry Nodes:** `SDF <-> VDB (level_set/fog) <-> Voxel <-> Mesh` conversions share the unified `graph geo` engine.
- **Native SDF Physics Colliders (`rigid.body(shape:"sdf", tol:, ccd:)`):** Regigigas extends its Bullet-class solver with direct implicit broad-phase/narrow-phase contacts and conservative-advancement CCD (no proxy triangle mesh!), supporting rigid bodies, cloth, soft bodies, and particles cleanly.
- **Explicit Loss Disclosure (`require:[...]`, `loss:"error"|"report"`):** Every export (`to_mesh`, `.glb`, `.blend`, `.vox`, `.stl`, `.vdb`, `.3mf`, or optional external STEP worker) always returns a fidelity report (`preserved`, `reconstructed`, `baked`, `approximated`, `dropped`), quantization/cage/contour bounds, and exact provenance (`rev`, `rev_hash`, frame).
