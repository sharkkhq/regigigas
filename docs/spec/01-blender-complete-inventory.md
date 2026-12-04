# 01 — Exhaustive Blender Functional Inventory (Baseline: Blender 5.4.0 Alpha / SDNA 504.13)

> **Provenance:** Co-authored and source-verified directly against the local reference checkout (`blender/`, Blender `5.4.0 alpha`, commit `18206591495`, `.blend` format `504.13`) by **GPT-6.2 Sol** (Part A: Core Data Model, Geometry, Modeling, Modifiers, Geometry Nodes, Sculpt/Paint/Remesh, UV) and **Gemini 4 Neon** (Part B: Rendering, Shading/OCIO, Animation/Rigging, Physics/Simulation, Compositor, VSE, VFX/Tracking, I/O).
>
> **Purpose:** Establish a zero-omission functional baseline representing *all* of Blender's capabilities so Regigigas can cover 100% of Blender's domains through a minimal, agent-first runtime in Kyogre assembly.

---

## 1. Core Data Model, Scene Graph & Runtime Infrastructure

### 1.1 ID Data-Blocks & Persistence (`makesdna/`, `blenkernel/`, `blenloader/`)
- **SDNA Persistence:** Self-describing binary `.blend` container (`504.13`, min reader `405.85`) with embedded struct/field DNA, automatic endianness/pointer-size patching, Zstd compression, packed external files, and incremental `MemFile` undo chunk sharing.
- **ID Contract:** Every data-block (`ID`) carries a 2-char type code, unique name in `Main`, library/local origin, reference count & fake-user flag, session UID, `IDProperty` custom metadata, asset metadata, preview thumbnail, and override state.
- **All 39 Registered ID Kinds:**
  - **Scene & Organization (4):** `Scene (SC)`, `Library (LI)`, `Object (OB)`, `Collection (GR)`
  - **Geometry & Deformation (11):** `Mesh (ME)`, `Legacy Curve/Surface/Text (CU)`, `MetaBall (MB)`, `Lattice (LT)`, `Shape Key (KE)`, `Armature (AR)`, `Curves (CV)`, `Point Cloud (PT)`, `Volume (VO)`, `Grease Pencil v3 (GP)`, `Legacy Grease Pencil (GD)`
  - **Appearance & Imaging (8):** `Material (MA)`, `Texture (TE)`, `Image (IM)`, `Light (LA)`, `World (WO)`, `Node Tree (NT)`, `Freestyle Line Style (LS)`, `Light Probe (LP)`
  - **View, Media & Fonts (8):** `Camera (CA)`, `Vector Font (VF)`, `Text (TX)`, `Speaker (SK)`, `Sound (SO)`, `Movie Clip (MC)`, `Mask (MS)`, `Cache File (CF)`
  - **Animation, Simulation & Tools (5):** `Action (AC)`, `Particle Settings (PA)`, `Brush (BR)`, `Palette (PL)`, `Paint Curve (PC)`
  - **Session/UI (3 — desktop-only in Blender, replaced by MCP/Preview state in Regigigas):** `Screen (SR)`, `Window Manager (WM)`, `Workspace (WS)`

### 1.2 Scene, Collections, Objects, Parenting & Instancing
- **Scene & View Layers:** Embedded master collection, active camera/world, frame/subframe, timeline markers, render/tool settings, and `ViewLayer` overrides (collection exclude, holdout, indirect-only, visibility, selection).
- **Collections:** Named reusable DAG groups (independent of transform parenting), instance offset, viewport/render/select restrictions.
- **Objects:** Typed scene instances with local + delta transforms (Euler/Quaternion/Axis-Angle), evaluated world transform, object/data material slot ownership, modifier stack, constraints, animation data, vertex groups.
- **Parenting:** Object, Bone, 1-Vertex, 3-Vertex, and Armature-deform parenting with parent-inverse matrices and cycle checks.
- **Instancing:** Shared data-blocks, Collection instances (Empty), Vertex/Face duplication, Particle instancing, and procedural `Instances` geometry component (nested transforms, Instance-domain attributes, persistent IDs, recursive realization).

### 1.3 Libraries, Overrides, Assets, Undo & Depsgraph
- **Library Linking & Overrides:** External `.blend` linking/appending/packing, nested library resolution, RNA-path-based `Library Overrides` (scalar/array/collection-item diffs, hierarchy resync, reset/clear).
- **Asset System:** Asset metadata (catalog UUID/path trees, tags, author, copyright, license, previews), import modes (`Link`, `Append`, `Append Reuse`, `Pack`), local/disk/remote/Essentials libraries.
- **Dependency Graph (`depsgraph/`) & Evaluated CoW:** Directed `ID -> Component -> Operation` graph for transforms, animation/drivers, geometry/modifiers, rigging, view layers, physics relations, and light linking. Incremental dirty-tag flushing, parallel task evaluation, copy-on-write evaluated IDs, and implicit sharing of attribute/geometry arrays.
- **Undo/Redo:** Central undo stack mixing `MemFile` global snapshots (chunk deduplication) and mode-specific edit/sculpt/paint undo steps.
- **RNA & Operators:** Runtime reflection (`makesrna/`) driving properties, defaults, paths, drivers, overrides, and registered `wmOperatorType` commands (`poll`/`invoke`/`exec`/`modal`/macros).

---

## 2. Geometry Types, Domains & Modeling

### 2.1 GeometrySet Components & Attribute Domains
Blender's procedural `GeometrySet` unifies **7 components**: `Mesh`, `Curves`, `PointCloud` (including `GSplat` Gaussian Splats), `Volume` (OpenVDB grids), `Instances`, `GreasePencil`, and `Edit` hints.

- **Attribute Domains (7):** `Point`, `Edge`, `Face`, `FaceCorner` (Loop), `Curve`, `Instance`, `Layer` (Volumes use sparse voxel grids rather than an array domain).
- **Attribute Data Types (14):** `Bool`, `Int8`, `Int32`, `Int16x2`, `Int32x2`, `Float`, `Float2`, `Float3`, `Float4`, `Float4x4`, `ByteColor`, `FloatColor`, `Quaternion`, `String` — with implicit sharing and single-value compression.

### 2.2 Mesh & BMesh (`bmesh/`, `blenkernel/`, `editors/mesh/`)
- **Indexed Mesh (`ME`):** Positions, edges, polygon offset indices, corner-to-vertex/edge streams, cached corner triangles/adjacency/bounds, arbitrary n-gons, per-face material indices, generic attributes, sparse vertex groups, shape keys, crease/bevel weights, sharp/seam/Freestyle flags, custom split normals (`float3` on Point/Face/Corner), MikkTSpace tangents, Multires CCG displacement grids.
- **Editable BMesh:** Half-edge/radial-edge (`BMVert`, `BMEdge`, `BMLoop`, `BMFace`) supporting boundary and non-manifold topology, disk/radial/loop cycles, custom-data interpolation, validation, and ~90 registered kernel operators (`bmesh_opdefines.cc`):
  - *Primitives & Transform:* `create_{vert,circle,cone,cube,grid,icosphere,monkey,quadsphere,uvsphere}`, `contextual_create`, `duplicate`, `mirror`, `rotate`, `scale`, `transform`, `translate`.
  - *Cut/Split/Dissolve:* `bisect_{edges,plane}`, `connect_verts{,_concave,_nonplanar,_pair}`, `delete`, `dissolve_{edges,faces,verts,limit,degenerate}`, `rotate_edges`, `split`, `split_edges`, `subdivide_{edges,edgering}`, `unsubdivide`.
  - *Generate & Surface:* `bevel`, `extrude_{face_region,discrete_faces,edge_only,vert_indiv}`, `inset_{region,individual}`, `offset_edgeloops`, `bridge_loops`, `grid_fill`, `holes_fill`, `edgeloop_fill`, `edgenet_{fill,prepare}`, `triangle_fill`, `beautify_fill`, `poke`, `solidify`, `spin`, `triangulate`, `join_triangles`, `wireframe`, `convex_hull`.
  - *Merge/Reshape/Data:* `remove_doubles`, `find_doubles`, `weld_verts`, `pointmerge`, `collapse`, `smooth_vert`, `smooth_laplacian_vert`, `circularize`, `flatten`, `relax_edge_loops`, `space_edge_loops_evenly`, `curve_edge_loops_between_selected`, `planar_faces`, `symmetrize`, `recalc_face_normals`, `reverse_faces`, `flip_quad_tessellation`, `rotate/reverse_{uvs,colors}`.
- **Booleans:** `Float`, `Exact` (exact arithmetic mesh arrangement), and `Manifold` backends for Union / Difference / Intersect + Knife Intersect.

### 2.3 Non-Mesh Geometry & Scene Objects
- **Modern `Curves (CV)` & Legacy `Curve (CU)`:** Poly, Catmull-Rom, Bézier, NURBS splines (orders, weights, knots, cyclic, radius, tilt, handle types, normal modes, bevel/taper/extrude/fill profiles, hair surface attachment).
- **NURBS Surfaces (`OB_SURF`):** Rational U×V control nets, per-axis order/knots/cyclic, tensor-product evaluation.
- **Metaballs (`MB`):** Implicit ball/capsule/plane/ellipsoid/cube families with +/- stiffness, threshold, polygonization.
- **3D Text (`OB_FONT` + `VF`):** Vector font outline extraction, formatting, text boxes, text-on-curve, extrusion/bevel.
- **Point Clouds (`PT`):** Point attributes + **Gaussian Splat (`GSplat`)** support & `.spz` import.
- **Volumes (`VO`, `intern/openvdb/`):** Sparse named OpenVDB grids (`bool/f32/f64/i32/i64/vec3/mask/point`), fog/density & SDF level-set operations.
- **Grease Pencil v3 (`GP`):** Hierarchical layer/group tree, timed keyframes/exposure, `CurvesGeometry`-backed strokes + fills, masks, onion skin, stroke/fill materials, GP modifiers & GPU Shader FX.
- **Lattice (`LT`), Empty, Light (`LA`), Camera (`CA`), Speaker (`SK`), Light Probe (`LP`), Armature (`AR`).**

---

## 3. Modifiers (All 85 Registered Types)

| Category | Count | Registered Modifiers (`source/blender/modifiers/intern/MOD_util.cc`) |
| :--- | :---: | :--- |
| **Generate** | 31 | Array (Legacy), Bevel, Boolean, Build, Decimate, Edge Split, Mask, Mirror, Mesh to Volume, Multiresolution, Remesh, Screw, Skin, Solidify, Subdivision Surface, Triangulate, Volume to Mesh, Weld, Wireframe; **Geometry Nodes (`Nodes`)**; **Grease Pencil (11):** Array, Build, Dash, Envelope, Length, Line Art, Mirror, Multiply, Outline, Simplify, Subdivision |
| **Deform** | 26 | Armature, Cast, Curve, Displace, Hook, Laplacian Deform, Lattice, Mesh Deform, Shrinkwrap, Simple Deform, Smooth, Corrective Smooth, Laplacian Smooth, Surface Deform, Warp, Wave, Volume Displace; **Internal:** Shape Key; **Grease Pencil (8):** Armature, Hook, Lattice, Noise, Offset, Shrinkwrap, Smooth, Thickness |
| **Modify** | 17 | **Edit:** Data Transfer, Mesh Cache (MDD/PC2), Mesh Sequence Cache, UV Project, UV Warp, Vertex Weight Edit, Vertex Weight Mix, Vertex Weight Proximity; **Normals:** Normal Edit, Weighted Normal; **GP Edit (4):** Texture, Time Offset, Vertex Weight Angle, Vertex Weight Proximity; **GP Color (3):** Hue/Saturation, Opacity, Tint |
| **Physics Bridge** | 10 | Cloth, Collision, Dynamic Paint, Explode, Fluid, Ocean, Particle Instance, Particle System, Soft Body, Internal Surface |
| **Sentinel** | 1 | `None` |

---

## 4. Geometry Nodes & Fields (291 Native Node Files / 294 UI Labels)

- **Execution Model:** Demand-driven `LazyFunction` graph + vectorized `MultiFunction` bulk kernels, deferred **Fields** over component domains, anonymous attributes (`Capture Attribute`) & named attributes (`Store Named Attribute`), typed **Bundles** & **Lists**, **Closures** (callable subgraphs), **Gizmos** (Dial/Linear/Transform), and **Zones** (`Repeat`, `Simulation` with frame cache/bake, `For Each Geometry Element`, `Closure`) + standalone `Bake` + experimental `XPBD Solver`.
- **Node Families:**
  - *Input:* Constants (Collection/Font/Image/Material/Object + shared Bool/Color/Int/Menu/Rot/String/Value/Vector), Gizmos (3), Importers (CSV/OBJ/PLY/SPZ/STL/Text/VDB), Scene/Object/Camera/Bone/Time/Viewport info.
  - *Output:* Group Output, Enable Output, Viewer, Warning.
  - *Attribute (9):* Statistic, Domain Size, Get Names, Blur, Capture, Remove, Rename, Store, Transfer.
  - *Geometry (29):* Read (ID/Index/Named Attr/Normal/Position/Radius/Active/Selection/Bundle), Sample (Proximity/Index of Nearest/Raycast/Sample Index/Sample Nearest), Write, Material (6), Ops (Bake, Bounding Box, Convex Hull, Delaunay, Delete, Duplicate, Merge by Distance, Merge Points, Sort, Transform, Get/Separate Components, Separate Geometry, Split to Instances, Geometry to Instance, Join).
  - *Curve (43):* Construct, Read/Sample (Handles/Length/Tangent/Tilt/Endpoint/Order/Weight/Cyclic/Param/Resolution/Sample), Write (10), Ops (Curve to Mesh/Points, Curves to GP, Deform on Surface, Fill, Fillet, Interpolate, Resample, Reverse, Subdivide, Trim), Primitives (Arc, Bézier, Circle, Line, Quad Bézier, Quad, Spiral, Star), Topology (3).
  - *Grease Pencil (13):* Color, Draw Time, Fill ID, Opacity, Softness, Visibility, Material Info, Named Layer Selection, Set Color/Depth/Softness, GP to Curves, Merge Layers.
  - *Instances (12):* Instance on Points, Instances to Points, Realize, Rotate/Scale/Translate/Set Transform, Bounds/Ref/Rot/Scale/Transform read.
  - *Mesh (47):* Read/Sample/Write (Cluster, Edge Angle/Neighbors/Verts, Face Area/Neighbors/Groups/Planar/Smooth/Set, Island, Shortest Edge Paths, Vertex Neighbors, Sample Nearest/UV Surface, Set Normal/Shade Smooth/Face Set), Ops (Dual Mesh, Edge Paths to Curves/Sel, Extrude, Flip, Bevel, Boolean, Mesh to Curve/Points/Volume/Density Grid/SDF Grid, Scale Elements, Split Edges, Subdivide, Subsurf, Triangulate), Primitives (Cone, Cube, Cylinder, Grid, Ico/UV Sphere, Circle, Line), Topology (8), UV (Pack Islands, Tangent, Unwrap).
  - *Point (11):* Distribute (Faces/Grid/Volume), Points, Points to Curves/SDF/Verts/Volume, Rasterize, Set Radius, Set Point Cloud Type.
  - *Volume / Grids (35):* Read/Write/Info, Sample/Advect/Curl/Divergence/Gradient/Laplacian/Poisson, Grid to Mesh/Points, Volume to Mesh, SDF Boolean/Fillet/Laplacian/Mean/Curvature/Median/Offset, Clip/Deactivate/Field to Grid/Dilate-Erode/Topology Boolean/Prune/Voxelize, Cube Grid/Volume Cube.
  - *Utilities:* Simulation Zone, XPBD Solver, Repeat/For-Each/Closure Zones, Bundles (6), Lists (7), Switches (3), Field Accumulate/Cluster/Eval/Stats (7), Text/String (16), Sound Frequencies, Color/Texture (shared), Math/Vector/Matrix/Rotation (38+ shared).

---

## 5. Sculpt, Paint, Retopology, Remeshing & UV

- **Sculpt (`editors/sculpt_paint/`):** PBVH-accelerated Mesh, Multires grid, and Dyntopo BMesh sculpt with **32+ brush types** (Draw, Smooth, Pinch, Inflate, Grab, Layer, Clay, Clay Strips, Clay Thumb, Nudge, Thumb, Snake Hook, Rotate, Simplify, Crease, Blob, Mask, Draw Sharp, Elastic Deform, Pose, Multiplane Scrape, Slide Relax, Cloth, Draw Face Sets, Paint, Smear, Boundary, Displacement Eraser/Smear, Plane, Blur, Scene Project), Masks & Face Sets, Automasking, Geodesic expand, Gestures (Trim/Project/Mask), Filters (Mesh/Color/Cloth/Mask), Curves Sculpt (12 brushes), Grease Pencil Sculpt & Paint.
- **Mesh Paint:** Vertex Color Paint, Weight Paint (+ normalize/mirror/clean/limit/transfer), 2D & 3D Projected Texture Paint.
- **Remeshing & Retopology:** OpenVDB Voxel Remesh, QuadriFlow field-guided quad remesh, Dualcon (Blocks/Smooth/Sharp), Decimate (Collapse/Un-Subdivide/Planar), Surface Deform proxy binding, Poly Build & loop retopo tools.
- **UV Mapping & Tangents:** Angle-Based, Conformal (LSCM), Minimum Stretch (SLIM), Smart UV Project, Lightmap Pack, Follow Active Quads, Cube/Cylinder/Sphere/View projection, Pack Islands (exact concave/convex/bbox, rotations, UDIM tiles), Seam/Pin/Stitch/UV Sculpt, **MikkTSpace** tangent-space computation.

---

## 6. Rendering Engines

### 6.1 Cycles (Production Path Tracer — `intern/cycles/`)
- **Execution:** Wavefront GPU & Megakernel CPU path tracing, Embree/BVH2/hardware RT, multi-device load balancing, Sobol-Burley/Tabulated/Blue-Noise sampling, Adaptive Sampling, Light Tree + Light/Shadow Linking (64 sets), Path Guiding (VMM/DQT/RIS), MNEE Caustics, Shadow Catcher, Fast GI/AO bounce approximation, per-ray visibility flags.
- **Closures:** `Principled BSDF v2` (thin-film, coat, sheen, SSS, transmission, metallic), `OpenPBR Surface`, Diffuse (Lambert/Oren-Nayar/Burley), Sheen (Microfiber/Ashikhmin), Glossy/Metallic (GGX/Multiscatter GGX/Beckmann/Anisotropic/Physical & F82 Conductor), Glass/Refraction (+ dispersion), Principled Hair (`Chiang` & `Huang`), Subsurface (`Christensen-Burley`, `Random Walk`, `Random Walk Skin`), Ray Portal, Toon, Translucent, Transparent, Emission, Holdout, Volumes (Homogeneous/Heterogeneous/OpenVDB, null-scattering & ray-marching, Henyey-Greenstein/Rayleigh/Draine/Fournier-Forand/Mie phases, Principled Volume blackbody).
- **Lights & Sky:** Point, Spot, Area (rect/disk/ellipse + beam spread), Sun, Portal, Mesh lights, Env map, IES profiles, Nishita / Hosek-Wilkie / Preetham procedural sky.
- **Cameras:** Perspective, Ortho, 7 Panoramic projections + spherical stereo, Custom OSL camera, polygonal/anamorphic DOF, multi-step + rolling-shutter Motion Blur.
- **Passes, Baking & Denoising:** Full light/data passes, Light Groups, AOVs, Cryptomatte (Object/Material/Asset), high-to-low cage Texture Baking (UDIMs + margins), OIDN / OptiX / DLSS denoising, adaptive micropolygon Subdivision & True/Bump Displacement.

### 6.2 EEVEE Next, Workbench, Freestyle, Grease Pencil & Hydra
- **EEVEE Next (`draw/engines/eevee/`):** Hybrid Deferred (3-closure G-Buffer) + Forward pipeline, Reverse-Z, 7-mip Hi-Z, tiled+Z-bin light culling, Virtual Shadow Maps (32×32 virtual tiles / 256² physical pages / 8 sun clipmaps), Screen-Space Raytracing + Horizon Scan GI + 3-stage spatio-temporal denoiser, GTAO, Sphere/Volume/Planar Light Probes, Froxel Volumetrics, Screen-Space SSS, Motion Blur, Bokeh DOF, TAA, AOVs & Cryptomatte.
- **Workbench:** Flat/Studio/Matcap lighting, Material/Object/Random/Attribute/Texture colors, Cavity, Shadow Volumes, Outlines, DOF, SMAA/TAA, OIT X-Ray, Mesh/Curves/PointCloud/**Gaussian Splats (`GSPLAT`)**/Volume support.
- **Freestyle:** Winged-edge view-map NPR contour/crease/silhouette/material-boundary stylized vector stroke renderer.
- **Grease Pencil Engine:** Dedicated 2D/3D stroke & fill engine with GPU Shader FX (Blur, Colorize, Flip, Glow, Pixel, Rim, Shadow, Swirl, Wave).
- **Hydra Render Delegate:** USD Hydra host (`viewport`, `final`, `preview`) supporting Storm, Cycles-Hydra, and external delegates.

---

## 7. Shading, Materials, Textures & Color Management

- **Shader Nodes (101 files):** Output (5), BSDF/Volume/Mix/Add/ShaderToRGB (27), Procedural & Image Textures (14 — Image, Env, Sky, Noise/Musgrave, Voronoi, Wave, Gabor, Brick, Checker, Gradient, Magic, White Noise, IES, Radial Tiling), Inputs (25 — including `Raycast`, `Shadow Raycast`, `Light Info/Evaluation/Accumulation`), Color (11), Vector (10), Converter (10), OSL Script.
- **Legacy Texture Nodes (23 files):** Used by Displace/Warp modifiers, Brushes, Force Fields, Particles.
- **Color Management (OpenColorIO v2.5):** Scene-referred linear pipeline (`Linear Rec.709` / `ACES2065-1` / `CIE-XYZ`), Displays (`sRGB`, `Display P3`, `Rec.1886`, `Rec.2020`, `Rec.2100-PQ/HLG`), View Transforms (`Standard`, `AgX` SDR/HDR, `Filmic`, `Khronos PBR Neutral`, `ACES 1.3`, `ACES 2.0`, `False Color`, `Raw`), Looks, 1D/3D LUTs, Exposure/Gamma/White Balance/Curves.

---

## 8. Animation & Rigging

- **Armatures & Skinning (`animrig/`, `blenkernel/`):** Rest/Edit/Pose bones, hierarchical Bone Collections, multi-segment B-Bones, LBS & Dual-Quaternion skinning, Heat-Diffusion auto-weights, Envelopes, Motion Paths, Asset Pose Library.
- **Inverse Kinematics (`ikplugin/`, `intern/iksolver/`, `intern/itasc/`):** Legacy DLS/SDLS Jacobian IK (pole targets, DOF limits/stiffness, stretching) + iTaSC KDL constraint solver (`CopyPose`, `Distance`, simulation/animation modes).
- **All 29 Active Constraints:**
  - *Motion Tracking (3):* Camera Solver, Follow Track, Object Solver.
  - *Transform (12):* Copy Location, Copy Rotation, Copy Scale, Copy Transforms, Limit Distance, Limit Location, Limit Rotation, Limit Scale, Maintain Volume, Transformation, Transform Cache, Geometry Attribute.
  - *Tracking (7):* Clamp To, Damped Track, Inverse Kinematics, Locked Track, Spline IK, Stretch To, Track To.
  - *Relationship (7):* Action, Armature, Child Of, Floor, Follow Path, Pivot, Shrinkwrap. *(All 29 support evaluation spaces & influence.)*
- **Animation Curves, Actions & Deformation:** Keyframes & F-Curves (5 handle types, 13 interpolations + easing modes, 2 extrapolations, 8 F-Modifiers: Generator, Built-In Function, Envelope, Cycles, Noise, Limits, Stepped, Smooth), Keying Sets, Drivers (Average/Sum/Min/Max/Expression over Single Prop/Transform Channel/Rot Diff/Distance/Context), **Slotted Actions** (multi-ID layered strips), NLA Editor (tracks/strips/blending/meta/sound), Relative & Absolute Shape Keys.

---

## 9. Physics & Simulation

- **Rigid Body (Bullet):** Active/Passive/Kinematic bodies, 8 collision shapes (Box, Sphere, Capsule, Cylinder, Cone, Convex Hull, Mesh, Compound), 8 constraint types (Fixed, Point, Hinge, Slider, Piston, 6DOF Generic, Generic Spring, Motor), breakables, split impulse.
- **Cloth:** Implicit mass-spring (tension/compression/shear/linear+angular bending), internal springs, pressure, sewing, pinning, tearing, object + self-collision.
- **Soft Body:** Adaptive mass-spring-damper for Mesh/Curve/Lattice (goals, plasticity, aerodynamics, edge/face & self-collision).
- **Fluid & Smoke/Fire (Mantaflow):** Gas domain (smoke/fire/fuel/heat/color, adaptive domain, noise up-res, vorticity, buoyancy) + Liquid domain (FLIP & APIC, viscosity, surface tension, mesh gen, secondary spray/foam/bubble/tracer particles), Flow (Geometry/Inflow/Outflow), Effectors (Collision/Guide), OpenVDB/Uni caches.
- **Force Fields (13 types):** Force, Wind, Vortex, Magnetic, Harmonic, Charge, Lennard-Jones, Texture, Curve Guide, Boid, Turbulence, Drag, Fluid Flow (with 5 shapes & 3 falloff profiles).
- **Collision, Dynamic Paint & Particles:** Per-object colliders; Dynamic Paint Canvas/Brush (Paint/Displace/Weight/Waves); Particle Systems (Emitter & Hair + Children + Newtonian/Keyed/Boids/SPH Fluid physics); Unified Point Cache (`.bphys` zlib/zstd).

---

## 10. Compositor, VSE & VFX Tracking

- **Compositor (`compositor/`, 87 node files):** Unified CPU/GPU/Viewport/Sequencer execution, Repeat/Closure/Bundle zones, pixel-fusion, separable/recursive/variable Gaussian/Bokeh/Bilateral/Directional/Vector blurs, Jump-Flooding SDF, SMAA, FFT Convolve, Glare (Fog Glow/Bloom/Streaks/Ghosts/Sun Beams), Kuwahara, OIDN Denoise, full Keying/Matte/Cryptomatte/Mask-to-SDF suite, Color grading/OCIO nodes, Lens/Corner-Pin/Plane-Track/Stabilize 2D transforms.
- **Video Sequence Editor (`sequencer/`):** 128 channels, Media/Generator strips (Image, Movie, Sound, Scene, MovieClip, Mask, Color, Text, Meta, Adjustment, **Compositor**), 13 Effect/Transition strips, **12 Strip Modifiers** (8 Video incl. Compositor + 4 Audio: EQ, Pitch, Echo, Compressor), keyframable Retiming, Proxies, RAM/disk caching, Audaspace spatial/multi-track audio mixdown, OpenTimelineIO (`.otio`).
- **VFX / Motion Tracking & Masking (`intern/libmv/`):** 2D Point Tracking (6 motion models up to Perspective Homography), Planar Tracking, SfM Camera & Object Solving + Tripod Solver, 4 Lens Distortion models (Polynomial, Division, Nuke, Brown-Conrady), 2D Stabilization, animated multi-layer Bezier Spline Masks with independent asymmetric feathering.

---

## 11. I/O Formats & Interchange

- **Native:** `.blend` (SDNA `504.13`, Zstd).
- **3D & Editorial Interchange:** USD (`.usd`/`.usda`/`.usdc`/`.usdz`), glTF 2.0 / GLB (+ Draco, KTX2, WebP), Alembic (`.abc`), FBX (`.fbx`), Wavefront OBJ/MTL, STL, PLY, SPZ (3D Gaussian Splats, read), CSV (read), OpenTimelineIO (`.otio`), OpenVDB (`.vdb`), BVH mocap, SVG/PDF (Grease Pencil & curves), UV Layout (SVG/EPS/PNG).
- **Image Formats (`imbuf/`):** R/W: PNG (8/16), JPEG, JPEG 2000, OpenEXR (single & multi-layer, 16f/32f, ZIP/PIZ/RLE/PXR24/B44/DWAA/DWAB/HTJ2K), TIFF, TGA, BMP, DPX, Cineon, Radiance HDR, SGI, WebP, AVIF. Read-only: DDS, PSD, SVG. UDIM sequences & stereo multi-view.
- **Video & Audio (FFmpeg + Audaspace):** MP4, MKV, MOV, AVI, WebM, Ogg, MPEG-1/2, FLV, DV; H.264, H.265/HEVC, AV1, VP9, ProRes, DNxHD, FFV1, HuffYUV; WAV/PCM, FLAC, MP3, MP2, AAC, AC3, Vorbis, Opus.

---

## 12. Regigigas Internal Naming & Compatibility Crosswalk

This document keeps exact Blender `5.4.0 alpha` names for source traceability. Internally, Regigigas uses clear, function-first names and maps inherited Blender, Forma, and MagicaCSG spellings strictly at the I/O codec and alias normalization boundary:

| Inherited Reference Term | Regigigas Canonical Internal Name | Compatibility Alias / Boundary |
| :--- | :--- | :--- |
| `Main` / `ID` / `IdHandle` | `Store` / `Record` / `Handle` | Public MCP parameter stays `id`; `.blend` SDNA codec lives in `src/l6_io/codec/blend.asm` |
| `Depsgraph` / `RNA` | `EvalGraph` / `Properties` | Normalized property paths map via `gen_properties.asm` |
| `BMesh` / `BMVert, BMEdge, BMLoop, BMFace` | `EditMesh` / `Vertex, Edge, Corner, Face` | Direct mesh-edit ops (no `BMO` umbrella) |
| `GeometrySet` / `FaceCorner` | `Geometry` / `Corner` | Preserved in `.blend` & Geometry Nodes I/O |
| `PBVH` / `Dyntopo` / `Multires` | **Brush tree** / **adaptive topology** / **multilevel sculpt** | Mapped in `sculpt` topic & `.blend` codec |
| `Grease Pencil` (`gp.*`, `fx.gp_*`) | **Drawing** (`drawing.*`, `fx.drawing_*`) | `gp.*` accepted as normalized alias |
| `VSE` (`vse.*`) | **Sequence** (`sequence.*`) | `vse.*` accepted as normalized alias |
| `Slotted Actions` / `F-Curve` / `NLA` | **Clips** / **key curves** / **clip tracks** | Preserved in `.blend` & animation aliases |
| `Cycles` / `EEVEE` / `Workbench` / `Freestyle` | **Path Trace** / **Path Trace (Fast GI)** / **Studio** / **Line Art (`contours.asm`)** | `engine:"cycles"\|"eevee"\|"workbench"` normalized as aliases; optional `gpu_raster` post-M8 |
| Forma `Layer A Lint` / `quad` / `WT, NM` | **Lint** / **Findings** / **Contacts** / `view:"four_views"` | `quad` accepted as alias; Forma oracle retains exact `WT=ok NM=0` check |
| MagicaCSG `Avoid Blend` / `Iso Cone` | **Blend limiter** (`sdf.blend("limit", ...)`) / `sdf.cone(angle:...)` | `sdf.blend("avoid", ...)` accepted as normalized alias |
