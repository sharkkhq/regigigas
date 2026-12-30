# Regigigas

**Full Blender 5.4.0 Alpha 3D creation, procedural modeling, simulation, animation, compositing, and rendering — reimagined as an agent-first, minimal runtime written 100% in portable Sapphire assembly & Hydro.**

> Zero libc. Zero Python bloat. Zero desktop GUI overhead. Single standalone strict W^X ELF64 binary per ABI (`sysv_x64` and `aapcs64`) compiled directly by Sapphire 2.0 with portable GPU shaders (`amd_rdna2`, `amd_rdna3`, `adreno_a7xx`, `spirv10`), a CI-gated 4-tool MCP server (`<= 950 o200k` cold tokens), 3-tier headless CPU+GPU rendering, and zero-token out-of-band Live Preview of an agent working.

---

## Specification Suite

Co-authored and cross-reviewed by **GPT-6.2 Sol** and **Gemini 4 Neon** directly against Blender `5.4.0 alpha` (SDNA `504.13`), Forma, and the Kyogre toolchain (`~/Projects/kyogre`):

- [**Master Specification Index (`docs/spec/README.md`)**](docs/spec/README.md)
- [`01-blender-complete-inventory.md`](docs/spec/01-blender-complete-inventory.md) — Zero-omission Blender 5.4.0 inventory
- [`02-forma-agent-first-findings.md`](docs/spec/02-forma-agent-first-findings.md) — Forma agent-first axioms & edge-case fixes
- [`03-agent-first-mcp-and-verification.md`](docs/spec/03-agent-first-mcp-and-verification.md) — 4-tool MCP, 18 progressive domain topics (+ `root`), atomic CoW `Revision` + `OutputRoot`, automatic invariants + 3 mesh intents, 6-category `observe()`, `Lint` + `Contacts`
- [`04-regi-language-spec.md`](docs/spec/04-regi-language-spec.md) — Unified Regigigas script & Model IR, `graph geo|shader|comp|tex`, GBNF
- [`05-rendering-and-live-preview.md`](docs/spec/05-rendering-and-live-preview.md) — `Studio` + `Path Trace` (+ Fast GI) + optional `GPU Raster`, zero-token passive Live Preview
- [`06-kyogre-assembly-architecture.md`](docs/spec/06-kyogre-assembly-architecture.md) — Dual-arch Kyogre systems architecture (`Store`/`Revision`/`Record`/`Chunk`/`EvalGraph`/`EditMesh`/`BrickTree`)
- [`07-kyogre-stdlib-gaps-and-roadmap.md`](docs/spec/07-kyogre-stdlib-gaps-and-roadmap.md) — Verified Kyogre `std/` gaps (`sharkkhq/kyogre#5`–`#20`), `lib/kstd/` polyfills & M0–M10 roadmap
- [`08-sdf-voxel-toolkit-and-pipeline.md`](docs/spec/08-sdf-voxel-toolkit-and-pipeline.md) — Native MagicaCSG/MagicaVoxel SDF & Voxel toolkit & Mesh↔SDF↔Voxel authoring coexistence (textures, wraps, rigs, animations, physics)
- [`09-sdf-language-and-kyogre-runtime.md`](docs/spec/09-sdf-language-and-kyogre-runtime.md) — SDF/Voxel Regigigas script, 0-cold-token MCP integration, unified `BrickTree` structs, `Path Trace` SDF & `to_mesh` MDC
- [`10-simplicity-and-complexity-budget.md`](docs/spec/10-simplicity-and-complexity-budget.md) — Signature Simplicity & Complexity Ledger (Eliminated vs. Irreducible vs. Optional) + P0/P1 production hardening contracts

## Regigigas 1.0.0 — Certified Architecture & Benchmarks

All 11 roadmap milestones (**M0–M10**) are implemented, contract-proven across both `sysv_x64` and `aapcs64`, fuzz-certified, and visually verified:

| Metric | Verified Result (`1.0.0`, Sapphire 2.0 `--opt max`) | Spec Gate |
|---|---|---|
| **Standalone Binary (`sysv_x64`)** | **`1,660 KiB`** (`1,699,840 B`), zero libc, strict 3-seg W^X ELF64 | `< 8 MiB` |
| **Standalone Binary (`aapcs64`)** | **`1,492 KiB`** (`1,527,808 B`), zero libc, strict 3-seg W^X ELF64 | `< 8 MiB` |
| **Cross-Arch Parity (`x86_64 == aarch64`)** | **Bit-exact identical** `?observe()` geometry invariants via QEMU | Bit-exact |
| **Static Contract Verification** | **`3,228 / 3,228` (`sysv_x64`) & `3,222 / 3,222` (`aapcs64`) PROVEN** (`0 violated`, `0 unproven`, `0 findings`) | 100% proven |
| **Cold Start Latency** | **`0.40 ms`** median (`--version`, native AArch64) | `< 5 ms` |
| **Token Efficiency vs `bpy`** | **`5.76×` fewer tokens** (`2,113 B` frozen cold MCP `tools/list`) | `>= 3.0×` / `<= 950` tok |
| **Test & Fuzz Suites** | **50/50** assembly suites + **3/3** scripting bindings (Kahlua, Chai, Espresso) + **6/6** E2E & fuzz suites + **82,000** binary/parser fuzz inputs + **500** hostile MCP frames | `0` faults |
| **Native Zero-Libc Export Formats** | **Including** `MEX`, `MEXB`, `TEX`, `SPK`, `PNG` (Studio/PathTrace/FastGI/Comp), `SVG`, `OBJ`, `STL`, `PLY`, `GLB`, `3MF`, `VOX`, `OTIO`, `.blend 504.13`, `USDA`, `EXR`, `QOI`, `HDR` | Full interchange |

### Milestone Overview (M0–M10)
- **M1 — Core Store, Security/WAL, `EditMesh`, CSG, `BrickTree`, Studio & MCP:** O(1) CoW 64-way trie + EBR, `.regigigas/intent.wal` crash recovery, `openat2` workspace jail (`RESOLVE_BENEATH`/`RESOLVE_NO_SYMLINKS`), streaming zlib bomb guard, exact `f64` non-recursive BSP CSG (`cut`/`union`/`intersect`), `bevel`/`shell`, 2-level sparse `BrickTree`, Studio 512² 4-view CPU PNG, and 4-tool MCP server (`eval`, `inspect`, `tx`, `export`).
- **M2 — Dual-Mode Zero-Token Live Preview:** Lock-free SPSC `PreviewBus` + `eventfd2` + bounded `<= 2` `Revision` leases; hardened HTTP/1.1 + RFC 6455 WebSocket browser viewport (`--preview-http`, `--preview-token`) and native Wayland/X11 desktop window (`--preview`, 32 px HUD scrubber) with 0 bytes added to MCP stdio.
- **M3 — `EvalGraph`, 85 Modifiers, Unified `Graph`, 19 LZ4 Topics & Analytic `DistanceField`s:** Iterative Kahn `EvalGraph`, W^X `tape_verify.asm` (Lipschitz/NaN/stack bounds), 19-topic LZ4 `.rodata` registry (`<= 560` tok/page), demand-evaluated `NodeGraph`, 85-modifier stack, and exact analytic SDFs (`torus`, `ellipsoid`, `helix`, `sdf_blend`).
- **M4 — Shared Render Core & Mixed-Scene Path Tracer:** PRNG, GGX+Lambert BSDF, OCIO AgX + 33³ LUT, 5-pass edge-stopping À-Trous denoiser, unified TLAS (Tri-Mesh Möller–Trumbore + Lipschitz SDF + Voxel 3D DDA + exit-bounded Woodcock scattering), Fast GI preset, and portable `ShaderIr` verified on Adreno A7xx (`<= 31` vregs, `8 KiB` LDS), AMD RDNA3 Wave32, and Vulkan SPIR-V 1.0.
- **M5 — Sculpt, Paint, Mesh-SDF, Sharp QEF `to_mesh`, Remeshing & UV/MikkTSpace:** Authoritative Voronoi+GWN Mesh-SDF (`8 B` `SurfaceRef`, zero-seam-blur corner UV transfer), exact 3×3 Tikhonov QEF Dual Contouring (`qef_box`, `to_mesh_qef`), Mesh-SDF voxel `remesh`, Garland–Heckbert QEM `decimate`, cubic-falloff `sculpt`/`smooth`/`flatten`/`pinch`/mask/weight paint, and 6-chart shelf `uv_unwrap` + MikkTSpace tangents.
- **M6 — Rigging, Armatures, IK, 29 Constraints, Animation & Certified `WarpCage`:** `Quat`/`DualQuat` math, hierarchical FK, Damped Least Squares IK (`bend_ik`), heat/envelope auto-weights, LBS & Dual-Quaternion skinning (`skin_twist`), Shape Keys, all 29 active Constraints, F-Curves (13 interpolations × 4 easings, Bezier, 8 F-Modifiers), NLA Clip Tracks, W^X Driver VM (`~1.68M FPS` 240-frame eval), and certified 6-tet `WarpCage` with folded-cage `SDF_WARP_UNCERTIFIED` rejection.
- **M7 — Physics, Native SDF CCD, Volumes & Drawing:** Rigid Body dynamics + all 13 Force Fields + hyper-velocity anti-tunneling Native Analytic SDF Conservative-Advancement CCD, substepped XPBD Cloth & Soft Body (`cloth_drape`) + FTL Hair + Dynamic Paint, 3D MAC-Jacobi buoyant Fluid Solver + 35 Volume/Grid ops over unified `BrickTree`, and Grease Pencil v3 Drawing (Bishop RMF 3D `stroke_ribbon`/`stroke_loop`, solid fills, 9 Drawing FX).
- **M8 — Compositor, 128-Ch Sequence & Motion Tracking:** 87-Node Compositor (Fog-Glow/Bloom Glare, Separable Blur, Vignette, Bright/Contrast, Chroma Key, Alpha Over, Invert), 128-ch Sequence Editor (13 transitions, 12 video/audio strip modifiers, Audio DSP, OpenTimelineIO `.otio`), 2D/Planar/SfM Motion Tracking (4 Lens Models, Homography, SfM Triangulation, 2D Patch Tracker, Cubic Bezier Masks), and end-to-end `*comp.png` headless job recipe.
- **M9 — Full Production Interchange & `.blend 504.13` SDNA:** Source-verified native Blender `.blend 504.13` (v1 17-byte header, 32-byte `LargeBHead8`, `DNA1` SDNA R/W + legacy v0 parser), Pixar OpenUSD `.usda`, Biovision `.bvh`, Niantic `.spz` v2 Gaussian Splatting, OpenEXR 2.0 HALF-f16 `.exr`, lossless `.qoi`, Radiance RGBE `.hdr`, and 13-format explicit Loss Disclosure.
- **M10 — Fuzzing, Dual-Arch Parity & 1.0.0 Certification:** 82,000-input native pure-Kyogre fuzz harness (`tests/test_fuzz_cert.asm`), 500-frame adversarial MCP stdio fuzzer, bit-exact `x86_64 == aarch64` live QEMU parity certification, cold-start/size/token gates (`tests/test_e2e_m10_cert.py`), and local Molmo3-8B visual certification.

## Native assets and agent workflows

Use MCP `inspect({})` for a read-only scene summary or `inspect({"topic":"io"})` for formats and examples. Artifact paths are workspace-relative.

```bash
./regigigas eval 'Part=box(1,2,3)' --out part.model --out part.png
./regigigas texture part.png --out color.texture --fmt bc7 --comp zstd
./regigigas eval 'Part=load("part.model")|texture("color.texture")' --out textured.pack
./regigigas inspect textured.pack --json
./regigigas convert part.model part.stl --loss-report --json
./regigigas compress textured.pack --out bundle.crph
./regigigas decompress bundle.crph --out restored.pack
```

- **`.model`** stores binary geometry, UVs and skinning. `load()` merges parts into one editable mesh. Use `.model.txt` for small, quantized single-chunk geometry.
- **`.texture`** binds mip 0 to a UV mesh with `texture("color.texture"[,slot])` (slots 0–3). Export uses the first bound texture or a Studio render. Use `_rgba8.texture` for uncompressed pixels.
- **`.pack`** scene bundles contain `assets/scene.model` and optional `.texture` entries for albedo, blend layer, mask and detail. General manifest archives need not be loadable scenes. **`.crph`** compresses a file independently of the scene.

`inspect <path>` prints asset metadata without loading a scene. `convert <in> <out>` converts meshes or images/textures. Add `--json` to either command for machine-readable output and `--loss-report` to conversion for a format summary.

### MCP exports

```json
{"spec":"detail.png","part":"Base,Post","view":"front","mode":"wireframe","size":512,"scale_ref":true}
```

Pass these arguments to `export`, or use a recipe such as `save("cut.png", part:"Base", mode:"section", section_z:0.25)` in `spec` or `eval.out[]`. Explicit export arguments override recipe options. `part` matches exact, comma-separated names in the selected revision without editing it. No matches returns `part_not_found`.

PNG defaults to a solid quad. Select `iso`, `front`, `right`, `top`, `back`, `left` or `bottom` for one view. Modes are `solid`, `wireframe`, `section` (horizontal cut at `section_z`, default 0) and `ortho`. `scale_ref` adds a scale reference. Set `inline:false` to omit image data from the response.

`inspect({"query":"loss stl"})` (also `export_loss stl`) previews what a format drops. Non-PNG `export` and `eval.out[]` append a `loss:` line only when selected meshes lose attributes. Tools reject unknown keys, wrong JSON types and missing required fields. Use at most one of `topic`, `id`, `job`, `since` or `query` per `inspect` call.

## Building, Checking & Testing

Requires the **Sapphire 2.0** toolchain (`../sapphire/sapphire` by default; override with `SAPPHIRE=...`):

```bash
make check          # Prove all contracts across both sysv_x64 and aapcs64
make                # Build standalone strict W^X ELF64 ./regigigas binary (--opt max, direct Hydro)
make test           # Run all 50 assembly suites + 3 scripting bindings + E2E & M10 cert suites
```

Quick CLI examples:
```bash
./regigigas --version
./regigigas eval "units mm; _h=box(14mm,14mm,30mm); Base=box(40mm,30mm,16mm)|bevel(3mm)|cut(_h)|mat(steel); ?observe()" --out bracket_pathtrace.png
./regigigas eval "units m; Form=sdf_blend(0.75m,0.25m,0.2m)|mat(copper); Halo=stroke_loop(1.0m,0.08m,0.14m)|move((0m,0m,1.4m))|mat(gold)" --out showcase_comp.png
./regigigas mcp --preview --preview-http 8080
```

> Local `blender/` and `forma/` directories are gitignored reference checkouts only and are never committed to this repository.
