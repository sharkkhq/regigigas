# 07 — Kyogre `std/` Gap Matrix, `lib/kstd/` Polyfills & Implementation Roadmap (M0–M10)

> **Verification:** Every `std/` capability and gap listed below was verified directly at the symbol level against `/home/sky/Projects/kyogre/std/` on **2026-12-03**. We never duplicate capabilities that Kyogre `std/` already provides on both architectures.

---

## 1. What Kyogre `std/` Already Provides (Zero Duplication)

Verified dual-arch (`sysv_x64` + `aapcs64`) modules ready to import directly from `std/`:
- **Core:** `std/mem.asm`, `std/str.asm`, `std/math.asm`, `std/math_ops.asm`, `std/math_f64.asm` (`sin/cos/tan/atan/atan2/exp/exp2/log/log2/pow/sqrt/floor/ceil/trunc/fabs/fmin/fmax/tanh/sigmoid`), `std/atomic.asm`, `std/arena.asm`, `std/algo.asm`, `std/fmt.asm`, `std/fmt_float.asm`, `std/parse.asm` (`scan_f64`/`scan_f32`), `std/toml.asm`, `std/cli_posix.asm`, `std/ds/hashmap.asm`, `std/enc/codec.asm` (`base64`, `hex`, `utf8`), `std/hash/crc32c.asm`.
- **Compression & Crypto:** `std/compress/deflate.asm` (**full dual-arch DEFLATE + zlib compress & decompress + IEEE CRC-32 + Adler-32**!), `std/compress/lz4.asm`, `std/crypto/blake3.asm`, `std/crypto/sha256.asm`.
- **SIMD:** `std/simd/{cpu,mem,f32,f64,gemm}.asm` (SSE2/AVX2/FMA3 + ASIMD).
- **OS & Net:** `std/io.asm`, `std/os/linux.asm`, `std/os/linux_fs.asm` (`renameat2`, `pread64`, `pwrite64`, `fsync`, `pipe2`, `read_file_buf`, `write_file_all`), `std/os/linux_proc.asm` (`eventfd2`, `timerfd_*`, `fork_proc`, `execve`, `wait4`), `std/os/sync_linux.asm` (`futex`, `Mutex`, `Once`, `Semaphore`), `std/os/epoll_linux.asm`, `std/os/net_linux.asm`, `std/net/http.asm`, `std/net/ws.asm` (`ws_accept_key`, `ws_decode_header`, `ws_unmask`, `ws_encode_frame`).
- **GPU Lowerers:** `std/gpu/shader_ir.asm`, `std/gpu/amd/rdna.asm`, `std/gpu/adreno/ir3.asm`, `std/gpu/spirv.asm`.

---

## 2. Verified `std/` Gaps -> Local `lib/kstd/` Polyfills & Upstream `sharkkhq/kyogre` Issues

Per project policy: **implement missing capabilities locally in `lib/kstd/` inside `regigigas`, and open curated GitHub issues on `sharkkhq/kyogre` for genuinely general-purpose `std/` feature candidates.**

| # | Local Polyfill (`lib/kstd/`) | Status | Verified Gap in `~/Projects/kyogre/std/` | Priority | Upstream `sharkkhq/kyogre` Issue |
| :---: | :--- | :---: | :--- | :---: | :--- |
| 1 | `lib/kstd/os_ext_linux.asm` | **Implemented & Proven** | `std/abi/linux.asm` defines `SYS_MPROTECT` & `SYS_FSTAT`, but `std/os/linux.asm` lacks wrappers for `mprotect`, `fstat`, `mremap`, and `sched_getaffinity`. | **P0** | [`sharkkhq/kyogre#8`](https://github.com/sharkkhq/kyogre/issues/8) |
| 2 | `lib/kstd/alloc_slab.asm` | **Implemented & Proven** | `std/arena.asm` is bump-only; `std/` has no dynamic slab/pool allocator or guard-paged freelist pool. | **P0** | [`sharkkhq/kyogre#6`](https://github.com/sharkkhq/kyogre/issues/6) |
| 3 | `lib/kstd/thread_linux.asm` | Planned (M1) | `std/os/linux_proc.asm` only wraps `fork_proc` (`SIGCHLD`); `std/os/sync_linux.asm` has `Mutex`/`Once`/`Semaphore` but no `CLONE_THREAD` spawn/join, `Condvar`, `Barrier`, or `RwLock`. | **P0** | [`sharkkhq/kyogre#10`](https://github.com/sharkkhq/kyogre/issues/10) |
| 4 | `lib/kstd/json_ext.asm` | **Implemented & Proven** | `std/json.asm` has dual-arch flat DOM + integer `JsonWriter`, but on `sysv_x64` lacks streaming cursor (`json_obj_begin/key/step`, `json_arr_begin/step`) & FP extractors (`json_as_f64`/`f32`); BOTH arches lack `json_w_f64`/`json_w_f32`. | **P0** | [`sharkkhq/kyogre#7`](https://github.com/sharkkhq/kyogre/issues/7) |
| 5 | `lib/kstd/png.asm` | **Implemented & Proven** | `std/compress/deflate.asm` already provides dual-arch `zlib_compress`/`zlib_decompress`/`crc32_ieee_update`, yet `std/gfx/` has only QOI/TGA (no PNG codec). | **P0** | [`sharkkhq/kyogre#5`](https://github.com/sharkkhq/kyogre/issues/5) |
| 6 | `lib/kstd/math3d_ext.asm` | Planned (M1) | `std/math_f64.asm` lacks `asin`, `acos`, `fmod`, `hypot`, `cbrt` and scalar `f32` transcendentals; `std/gfx/math3d.asm` lacks `mat4_inverse`, `quat_*` (`mul`/`slerp`/`to_mat4`), and `vec3_{cross,dot,norm}`. | **P0** | [`sharkkhq/kyogre#9`](https://github.com/sharkkhq/kyogre/issues/9) |
| 7 | `lib/kstd/http_ws.asm` | Planned (M2) | `std/net/http.asm` (`HttpRequest`) lacks generic header lookup (`http_find_header` for `Sec-WebSocket-Key`/`Upgrade`) and `101 Switching Protocols` response builder to bridge `std/net/http.asm` into `std/net/ws.asm`. | **P1** | [`sharkkhq/kyogre#11`](https://github.com/sharkkhq/kyogre/issues/11) |
| 8 | `lib/kstd/gltf_dual.asm` | Planned (M1) | `std/gfx/{material,gltf,ppm}.asm` are AArch64-only (`std/gfx/font5x7.asm` is x86-64-only; `mesh.asm` has disjoint symbols per arch), and `gltf.asm` is import-only with tiny hard caps (`16` meshes / `32` nodes) and no GLB writer. | **P1** | [`sharkkhq/kyogre#9`](https://github.com/sharkkhq/kyogre/issues/9) |
| 9 | `lib/kstd/zstd.asm` | Planned (M9) | `std/compress/` has DEFLATE and LZ4, but no RFC 8878 Zstandard (needed for `.blend 504.13`, OpenVDB, and modern binary interchange). | **P2** | [`sharkkhq/kyogre#12`](https://github.com/sharkkhq/kyogre/issues/12) |
| 10 | `lib/kstd/window_a64.asm` | Planned (M2) | `std/os/{wayland,x11,linux_window}.asm` and `std/gpu/swapchain.asm` are `if_arch x86_64` only, blocking native Linux desktop/GPU presentation on AArch64 hosts. | **P2** | [`sharkkhq/kyogre#9`](https://github.com/sharkkhq/kyogre/issues/9) |
| 11 | *(GPU ShaderIr extension)* | Tracked (M4) | `std/gpu/shader_ir.asm` is limited to single `MRT0` RGBA8/RGBA16F (no `R32U` / `MRT0..3`), fragment-only `sample2d`, no `prim_id`, and `u32`-only `atomic_add32`. | **P2** | [`sharkkhq/kyogre#13`](https://github.com/sharkkhq/kyogre/issues/13) |

---

## 3. Phased Implementation Roadmap (M0 – M10)

Every milestone must pass `kyogre check --target sysv_x64,aapcs64 --contracts`, strict W^X ELF64 verification (`readelf -lW` checks), and deterministic pure-assembly tests.

> **Native SDF & Voxel Toolkit:** Audited in [`09-sdf-language-and-kyogre-runtime.md`](09-sdf-language-and-kyogre-runtime.md) — requires **zero new P0/P1 Kyogre `std/` gaps** beyond `sharkkhq/kyogre#5`–`#13`, and slots cleanly across M1–M10.

| Phase | Milestone | Concrete Deliverables | Measurable Exit Gate |
| :---: | :--- | :--- | :--- |
| **M0** | **Planning, Spec & Kyogre Assembly Scaffold** *(Current)* | Complete finalized spec suite (`docs/spec/README.md`, `01`–`07`), `kyogre.toml`, `Makefile`, compiling dual-arch W^X ELF64 skeleton (`src/main.asm`), initial working `lib/kstd/` polyfills (`os_ext_linux`, `alloc_slab`, `json_ext`, `png`), smoke unit tests, and curated upstream `sharkkhq/kyogre` issues. | `make check` (`sysv_x64,aapcs64 --contracts`), `make`, `make test` all green; strict W^X verified; zero reference files in git. |
| **M1** | **Core DB, BMesh, CSG, MCP & Tier-0 Studio (Forma Parity)** | `Main`, `EpochTable` O(1) CoW radix trie, 6-hash BLAKE3 `EpochEntry`, `CatalogRoot`, `GeometrySet`, `BMesh` (~90 BMOs), Exact/Manifold/Float CSG, `Regi-Pipe` cold core + GBNF, Layer A lint + contact graph, 4-tool stdio MCP + inline PNGs, Tier-0 CPU SIMD rasterizer + SVG + OBJ/STL/PLY/GLB. | Passes 100/100 Forma stress scenes; CI `tools/list` `<= 950` `o200k` tokens; 512² quad studio PNG `<= 3.0 ms`; `< 1 us` O(1) snapshots. |
| **M2** | **Dual-Mode Zero-Token Live Preview** | Lock-free `TelemetryEvent` ring + bounded viewer leases + `eventfd2`; Mode A Wayland/X11 + DMA-BUF/CPU-SHM window with 32 px HUD & revision scrubber; Mode B HTTP/1.1 + WebSocket dirty-tile browser viewport. | 60 FPS live preview during active MCP edits with **0 bytes / 0 tokens** on MCP stdio; zero epoch leaks under disconnect/overflow tests. |
| **M3** | **Depsgraph, All 85 Modifiers & Unified Node Engine** | Parallel `ID -> Component -> Op` Depsgraph; unified `LazyFunction`/`MultiFunction`/Fields/Zones (`repeat`/`sim`/`foreach`/`closure`/`bundle`/`list`/`bake`) engine; all 85 Modifiers; Geometry Nodes + Curves/PointCloud/Instances; LZ4 62-topic registry. | All 62 topics reachable & under token caps; 50 procedural golden scenes match Blender output tolerances. |
| **M4** | **Tier-1 EEVEE, Tier-2 Cycles, Shaders & OCIO** | All 101 Shader Nodes, Principled v2 / OpenPBR / Hair / Volume closures, OCIO 33³ LUTs (`AgX`/Filmic/ACES), Tier-1 Visibility-Buffer + Fragment Deferred GPU rasterizer (`amd_rdna2`/`rdna3`/`adreno_a7xx`/`spirv10`), Tier-2 Wavefront CPU+GPU Path Tracer + 5-pass À-Trous denoiser + AOVs/Cryptomatte + Freestyle. | Adreno-safe `<= 31` vreg & bit-exact RGBA8 vis-buffer proofs pass; Cornell/Sponza/PBR-ball PSNR `>= 38 dB` vs. Cycles reference. |
| **M5** | **Sculpt, Paint, Remeshing & UV** | PBVH (Mesh/Multires/Dyntopo), 32+ sculpt brushes, masks/face sets, OpenVDB Voxel Remesh, Dualcon, Decimate, QuadriFlow, Vertex/Weight/Texture Paint, ABF/LSCM/SLIM UV unwrap + Pack + UDIM + MikkTSpace. | Replayable stroke & remesh tests pass under bounded memory budgets; UV/MikkTSpace matches Blender normal-bake oracle. |
| **M6** | **Rigging, Armatures, IK, Constraints & Animation** | Armatures, Bone Collections, B-Bones, LBS/Dual-Quat skinning, Heat weights, DLS/SDLS & iTaSC IK, all 29 active Constraints, Slotted Actions, F-Curves (13 interps, 8 F-Mods), W^X Bytecode Driver VM, NLA, Shape Keys. | 240-frame character rig + IK + NLA + drivers evaluates at `> 120 FPS` CPU; bone/vertex transforms within `1e-5` of Blender. |
| **M7** | **Physics, OpenVDB Volumes & Grease Pencil v3** | Rigid Body (8 shapes, 8 joints), Cloth, Soft Body, Gas/FLIP/APIC Fluid on `vdb_tree.asm`, 13 Force Fields, Dynamic Paint, Particles/Hair, all 35 VDB grid ops, Grease Pencil v3 layers/strokes/fills/9 FX. | Seeded `.bphys`/`.vdb` caches reproduce deterministically across runs; GP v3 golden renders pass. |
| **M8** | **Compositor, VSE & VFX Tracking** | All 87 Compositor nodes + Repeat/Closure/Bundle zones, 128-ch VSE + 13 transitions + 12 strip modifiers + audio DSP + OTIO, libmv-class 2D/Planar/SfM Tracking + 4 Lens models + Bezier Masks. | End-to-end 3D render -> Compositor -> VSE timeline executes headlessly inside one job recipe. |
| **M9** | **Full Production I/O & `.blend 504.13` SDNA Parity** | `lib/kstd/zstd.asm`, native `.blend` SDNA `504.13` R/W, USD/USDA/USDC + Hydra worker bridge, Alembic, FBX, Multi-layer OpenEXR, HDR/TIFF/WebP/AVIF/SPZ/BVH, optional FFmpeg/OSL worker bridges. | `.blend` files round-trip cleanly with local `blender/` (`5.4.0 alpha`); USD/glTF/EXR pass validator suites. |
| **M10** | **Performance, Fuzzing & Oracle Parity Certification** | Differential oracle suite vs. `blender/` and `forma/` across all 10 domains; `kyogre_fuzz` harnesses (parsers, CSG, `.blend`, glTF, PNG, MCP JSON); startup/RSS/token benchmarks. | Stripped pure-Kyogre core `< 8 MiB` per ABI; cold start `< 5 ms`; zero guard-page/invariant faults across 10M fuzz iterations; `>= 3x` token reduction vs. `bpy`. |
