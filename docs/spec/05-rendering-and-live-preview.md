# 05 — Headless Rendering & Real-Time Live Preview Architecture

> **Engineering Premise:** Every rendering and preview subsystem is designed directly against the verified hardware & compiler contracts of Kyogre's portable GPU shader toolchain (`~/Projects/kyogre/std/gpu/shader_ir.asm`), dual-arch CPU SIMD (`std/simd/`), and native OS windowing/networking (`std/os/`, `std/net/`). Reconciled across **Gemini 4 Neon** and **GPT-6.2 Sol**.

---

## 1. Kyogre `ShaderIr` Hardware Constraints (Design Inputs)

All GPU code in Regigigas compiles from portable `shader compute|vertex|fragment ... end` blocks to `amd_rdna2`, `amd_rdna3`, `adreno_a7xx`, and `spirv10`:
- **Storage Buffers:** `BUF_MAX = 4` (`buf0..buf3`, 32-bit `load32`/`store32`, `atomic_add32`).
- **Sampled 2D Textures:** `TEX_MAX = 4` (`tex0..tex3`, **fragment-stage `sample2d` only** — not compute).
- **Scalar Uniforms:** `UNIF_MAX = 64` (`u0..u63`, 256 B of 32-bit constants).
- **Virtual Registers:** 32-bit only — capped at `v0..v31` on Adreno A7xx (`ir3`), `v0..v127` on RDNA 2/3 & SPIR-V.
- **Workgroup Shared Memory (LDS):** `32 KiB` (`SH_MAX_SHARED_BYTES = 32768`).
- **Render Targets:** Single color attachment (`MRT0` — `RGBA8 UNORM`, `BGRA8 UNORM`, or `RGBA16F`) + hardware Z buffer; fragment stage has no built-in `prim_id`.
- **No Hardware Ray-Query / RT Ops:** All BVH traversal runs explicitly in compute shaders or CPU SIMD.

---

## 2. Three-Tier Headless Rendering Pipeline

### 2.1 Tier 0 — Zero-GPU Studio & Workbench CPU SIMD Rasterizer (`src/l4_render/tier0_studio/`)
Always available on every host (CI containers, air-gapped sandboxes, headless cloud VMs, no GPU driver):
- **Tiled Multi-Threaded SIMD Rasterizer:** $32 \times 32$ pixel tiles claimed via atomic work-stealing (`std/atomic.asm`), 8-wide AVX2+FMA3 (`sysv_x64`) / 4-wide NEON (`aapcs64`) edge-equation & barycentric interpolation (`std/simd/f32.asm`), hierarchical 4×4 Z culling.
- **Shading & Modes:** `Studio` (3-point softbox + ground shadow + 8-tap rotated SSAO-lite + Sobel depth/normal feature-edge silhouettes), `Matcap` (256² spherical lookup), `Flat`, `Cavity`, `Wireframe`/`X-Ray` OIT, and radix-sorted **Gaussian Splats (`GSplat`)**.
- **Orthographic Blueprint SVG Drafter:** Projected silhouettes + crease/feature lines with BVH midpoint occlusion classification and dimensioned title block (`1200×900` SVG).
- **Measured Budget Definition:** `<= 3.0 ms` for a 512×512 4-view (`quad`) studio PNG covering **scene traversal + rasterization + SSAO-lite + `lib/kstd/png.asm` encoding** (excluding initial script evaluation and stdio transport).

### 2.2 Tier 1 — EEVEE-Class Real-Time GPU Rasterizer (`src/l4_render/tier1_eevee/`)
Engineered strictly around Kyogre's `BUF_MAX=4`, `TEX_MAX=4`, fragment-only `sample2d`, and single `MRT0` RGBA8/RGBA16F limits:

- **Fixed 4-Buffer Mega-Heap (`buf0..buf3`):**
  - `buf0` (**Geometry Mega-Heap**): Non-indexed or vertex-pulled streams (`pos3`, `oct_norm_f16x2`, `uv_f16x2`, `tangent`, `packed_batch_prim_id`) + `InstanceData[]` indexed via `instance_id`.
  - `buf1` (**Scene, Material & Batch SSBO**): `CameraBlock`, `DrawBatchTable[]` (maps `draw_batch_id -> (instance_id, base_prim_offset)`, removing any 65,536-triangle cap!), `MaterialEntry[]`, `LightEntry[]`, `LightProbeEntry[]`, `TileLightList[]`.
  - `buf2` (**Raster/Shadow Storage Heap**): Packed depth/Hi-Z 7-mip pyramid, Virtual Shadow Map (VSM) physical $256 \times 256$ page pool, and HDR lighting accumulation buffers.
  - `buf3` (**Indirect & History Scratch**): Culled indirect draw args, light cluster masks, velocity/TAA history.
- **Fixed 4-Texture Atlas (`tex0..tex3`, sampled in Fragment Passes):**
  - `tex0`: Virtual BaseColor / Emissive atlas; `tex1`: ORM + Normal atlas; `tex2`: IBL / Matcap / BRDF LUT atlas; `tex3`: Blue-noise + LTC area-light + 3D OCIO LUT atlas.
- **5-Pass Visibility-Buffer + Fragment Deferred Schedule (with explicit pass barriers):**
  1. **Pass 1 — Depth Pre-Pass + Bit-Exact Visibility Key (`MRT0` RGBA8 UNORM):** Vertex shader passes flat `(draw_batch_id:12 | local_prim_id:20)` unpacked across 4 normalized byte channels `((key >> 0)&255)/255.0 .. ((key >> 24)&255)/255.0` — **zero `f32` mantissa truncation**, verified by a bit-exact round-trip test! (Upgrades transparently to native `R32U` RT when Kyogre `ShaderIr` adds integer render targets.) Writes Reverse-Z to hardware Z.
  2. **Pass 2 — Hi-Z Pyramid + Clustered Light Culling (`shader compute`, barrier after Pass 1):** Reads linear depth buffer in `buf2`, builds 7-mip Hi-Z via 32 KiB LDS reductions, bins lights into $16 \times 16 \times 32$ frustum clusters in `buf1`.
  3. **Pass 3 — Virtual Shadow Map Pages (Depth-Only Raster, barrier before Pass 4):** Updates dirty $256 \times 256$ VSM physical pages (8 sun clipmaps + local lights) into `buf2`.
  4. **Pass 4 — Full-Screen Fragment Deferred PBR + VSM + GTAO + SSRT (`shader fragment` -> `MRT0` `RGBA16F`):** Runs as a **fragment pass** so hardware `sample2d` natively samples `tex0..tex3` (`BaseColor`, `ORM/Normal`, `IBL`, `BlueNoise`) while pulling triangle vertices & material records from `buf0`/`buf1` using the decoded Visibility Key from Pass 1! Evaluates Principled v2 / OpenPBR, VSM soft shadows, Hi-Z screen-space reflections/GI, and GTAO.
  5. **Pass 5 — Dedicated Forward Transparent, Volumetric & TAA/OCIO Pass (`shader fragment` -> Swapchain `MRT0`):** Renders alpha-blended glass, hair, and froxel volumetrics (which single-surface visibility buffers cannot represent!) with depth-test/no-write, then applies Variance-Clipped TAA and OCIO display transform (`AgX`/`Filmic`/`ACES`).

### 2.3 Tier 2 — Cycles-Class Wavefront Path Tracer (`src/l4_render/tier2_cycles/`)
Identical algorithmic core on **multi-threaded CPU SIMD** (AVX2/NEON) and **portable GPU Compute (`shader compute`)**:
- **Two Register-Budgeted GPU Profiles:**
  - **Adreno-Safe Profile (`<= 31` vregs, `local=(64,1,1)` or `(32,1,1)`):** 6 lean wavefront compute kernels (`wf_gen_rays`, `wf_intersect_bvh2`, `wf_shade_surface`, `wf_intersect_shadow`, `wf_volume_march`, `wf_compact_queues`).
    - *LDS Stack Budget Proof:* 32-entry `u32` BVH2 stack = `128 B/lane` × `64 lanes` = **`8 KiB` LDS** (or `4 KiB` at 32 lanes — strictly within Kyogre's `32 KiB` LDS limit!). Any scene exceeding BVH depth 32 spills transparently to a per-lane overflow ring in `buf2`.
  - **RDNA-Wide Profile (`<= 64` vregs, `local=(64,1,1)`):** BVH4 traversal with fused surface shading & inline short-range shadow queries.
- **Queue Overflow & Safe Cancellation:** Wavefront ray/hit queues in `buf2` have bounded capacity; overflow triggers an automatic multi-pass drain flush before generating more rays. Cooperative job cancellation waits for all in-flight GPU fences (`amd_drm` / `adreno` / Vulkan) to retire before reclaiming `buf0..buf3` VRAM slabs.
- **Shading, Volumes, Denoising & OCIO (`src/l4_render/ocio_lut.asm`):**
  - Principled BSDF v2, OpenPBR, Principled Hair (`Chiang`/`Huang`), Glass + Dispersion, BSSRDF (`Burley` / `Random Walk`), OpenVDB 5-4-3 sparse DDA volume ray-marching, Light Tree + MIS + Light/Shadow Linking, AOVs + Cryptomatte.
  - **Unified Mixed-Scene SDF & Voxel Path Tracing** (see [`08`](08-sdf-voxel-toolkit-and-pipeline.md) & [`09`](09-sdf-language-and-kyogre-runtime.md)): Analytic/brick `SdfField` and `VoxelGrid` instances share the same world-space TLAS BVH and 4-buffer wavefront heap via lean Adreno-safe (`<= 31` vregs) kernels (`wf_sdf_trace_primary`, `wf_sdf_eval_grad_mat`, `wf_sdf_scatter_medium` with exit-bounded Woodcock/ratio-tracking).
  - Built-in **5-pass Edge-Stopping À-Trous Wavelet Denoiser** (Albedo + Normal + Depth guided, pure `shader compute` + AVX2/NEON) delivering clean 16–32 spp agent drafts in `< 150 ms` with zero external C++ OIDN runtime.
  - Scene-referred `Linear Rec.709` / `ACES2065-1` working space with baked 1D shaper + $33^3$ tetrahedral 3D LUTs (`AgX` SDR/HDR, `Filmic`, `ACES 1.3/2.0`, `Khronos PBR Neutral`, `False Color`, `Raw`).

---

## 3. Real-Time Live Preview of an Agent Working (Dual-Mode, Zero-Token)

Humans can watch an AI agent build, sculpt, rig, light, and render in real time with **strictly 0 bytes and 0 tokens added to MCP stdio**.

### 3.1 Out-of-Band Telemetry Ring & Bounded Viewer Leases (`src/l7_runtime/telemetry_bus.asm`)
- **Lock-Free Sequence-Tagged Ring Buffer:** 1,024 slots × 64 bytes (`64 KiB`, `std/atomic.asm` acquire/release) woken via `std/os/linux_proc.asm` (`eventfd2`) + `std/os/epoll_linux.asm`.
- **Zero-Leak Lease Lifetime (Critical Safety Invariant):**
  - `TelemetryEvent` carries `(seq_no: u32, epoch_id: u64, job_id: u64, frame_id: u32, surface_id: u32)` **by value** — ring entries NEVER own `EpochTable` refcounts!
  - A dropped ring event, coalesced `eventfd2` wake, stalled client, or browser disconnect can **never** leak an epoch or stall memory reclamation.
  - Instead, each attached preview viewer acquires a **bounded viewer lease** (at most **2 pinned epochs**: 1 live + 1 user-scrubbed historical snapshot, auto-released on disconnect or inactivity timeout). On any `seq_no` gap, the viewer releases its stale lease, acquires the latest head epoch, and resyncs cleanly.
  - Progressive render tiles carry `(frame_id, epoch_id, job_id, surface_id, x, y, w, h, spp)` so reconnects, scrubs, and late tiles can never mix across frames.

```kyogre
struct TelemetryEvent, layout=c
    kind:         u16     // +0   1=REV_COMMIT, 2=OP_BEGIN, 3=OP_END, 4=TILE_READY, 5=JOB_PROG, 6=CUE, 7=LINT
    flags:        u16     // +2
    seq_no:       u32     // +4   monotonic sequence number for gap detection & resync
    epoch_id:     u64     // +8   value ID only (NOT an owned refcount!)
    timestamp_ns: u64     // +16
    payload0:     u64     // +24  IdHandle / job_id / (frame_id<<32 | surface_id)
    payload1:     u64     // +32  dirty_mask / tile rect / progress_x100
    label:        u8[24]  // +40..63 inline truncated op/part label
end
assert TelemetryEvent.SIZE == 64
```

### 3.2 Mode A — Native Linux Desktop Live Window (`regigigas mcp --preview=window`)
- Native Wayland (zero-copy PRIME DMA-BUF swapchain via `std/gpu/swapchain.asm` + `std/os/linux_window.asm`, plus `lib/kstd/window_a64.asm` on AArch64) with automatic **X11/SHM fallback** AND **CPU-only Wayland `wl_shm` / X11 `PutImage` presentation** when no GPU is available!
- **Independent Human Camera & Live HUD (`std/gfx/font5x7.asm`):** Orbit/pan/zoom/focus-active-part and switch views (`1..4`: Studio / Wireframe / EEVEE / Cycles Draft) without mutating the agent's scene camera. Top 32 px HUD displays active agent op, revision `rN`, op latency, active modified part highlight, lint badges, and an interactive `[<<] r39..r42 [>>] [LIVE]` revision scrubber.

### 3.3 Mode B — Headless / Remote Browser Live Viewport (`regigigas mcp --preview=http://127.0.0.1:7777`)
- Pure-assembly non-blocking HTTP/1.1 + RFC 6455 WebSocket server (`std/os/net_linux.asm`, `std/os/epoll_linux.asm`, `std/net/http.asm`, `std/net/ws.asm`, `lib/kstd/http_ws.asm`).
- `GET /` serves an embedded `< 12 KiB` HTML5 Canvas viewer from `.rodata` (optional bearer token auth for non-loopback binds).
- `GET /ws` streams binary dirty-tile frames `(frame_id, epoch_id, x, y, w, h, codec [QOI|PNG])` + compact JSON HUD updates, and accepts interactive browser orbit/pan/zoom, shading-mode, and revision-scrub messages with zero impact on MCP stdio.
