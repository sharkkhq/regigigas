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

## 2. Two Core Render Engines + One Shared Render Core

To eliminate multi-renderer assembly duplication (~25,000+ LoC saved, see [`10-simplicity-and-complexity-budget.md`](10-simplicity-and-complexity-budget.md)), Regigigas builds on **one shared render core** (`src/l4_render/core/`: `bsdf_core.asm`, `ocio_lut.asm`, `light_tree.asm`, `tile_sched.asm`, `denoise_atrous.asm`, `contours.asm`) powering **two core engines** — with **GPU Raster** and RDNA-64 fused kernels cleanly scoped as **Optional / Late-Phase** build features:

### 2.1 Studio — Zero-GPU CPU SIMD Rasterizer (`src/l4_render/studio/`)
Always available on every host (CI containers, air-gapped sandboxes, headless cloud VMs, no GPU driver; `engine:"workbench"` normalizes here):
- **Tiled Multi-Threaded SIMD Rasterizer:** Shares `tile_sched.asm` ($32 \times 32$ pixel tiles via atomic work-stealing), **SSE2 baseline** + runtime-dispatched AVX2+FMA3 (`sysv_x64`) / NEON (`aapcs64`) (`std/simd/f32.asm`), hierarchical 4×4 Z culling.
- **Shading & Modes:** `Studio` (3-point softbox + ground shadow + 8-tap rotated SSAO-lite + Sobel depth/normal feature-edge silhouettes), `Matcap` (256² spherical lookup), `Flat`, `Cavity`, `Wireframe`/`X-Ray` OIT, and radix-sorted **Gaussian Splats (`GSplat`)**.
- **Shared Contours & Stylized Path:** `src/l4_render/core/contours.asm` drives both the **Orthographic Blueprint SVG Drafter** (`1200×900` dimensioned SVG) and **Line Art** (Freestyle NPR view-map contours). **Drawing** (Grease Pencil v3) strokes/fills rasterize directly through Studio / Path Trace, and its 9 drawing effects execute as Compositor passes (zero separate drawing shader engine!).
- **Measured Budget Definition:** `<= 3.0 ms` for a 512×512 four-view (`view:"four_views"` / alias `"quad"`) studio PNG covering **scene traversal + rasterization + SSAO-lite + `lib/kstd/png.asm` encoding** (excluding initial script evaluation and stdio transport).

### 2.2 Path Trace — Unified Mixed-Scene Wavefront Tracer (`src/l4_render/path_trace/`)
Serves **photoreal path tracing** (`engine:"path_trace"`, alias `"cycles"`), **Interactive SDF & Voxel Path Tracing** ([`08`](08-sdf-voxel-toolkit-and-pipeline.md), [`09`](09-sdf-language-and-kyogre-runtime.md)), and the **Fast GI** interactive preset (`engine:"path_trace", preset:"fast_gi"`, alias `engine:"eevee"`: `max_bounces=2` + temporal reprojection + 5-pass À-Trous denoiser) through **one unified TLAS BVH (`RayInstance`) and one canonical 4-buffer mega-heap**:
- **Canonical 4-Buffer Layout (`buf0..buf3`):**
  - `buf0`: Unified TLAS BVH2/4 + `RayInstance[]` + Tri-Mesh BLAS/verts + `DistanceField[]`/`FieldOp[]` + unified `BrickTree` (`BrickTile` + `8³` `DistanceBrick`/Voxel/Volume/`SurfaceBrick`).
  - `buf1`: `CameraBlock` + `MaterialEntry[]` (Principled v2 / OpenPBR / Dual-Mat / Scattering) + `LightEntry[]` + `LightTree` + MagicaVoxel 256-entry palette.
  - `buf2`: Wavefront ray/hit/shadow/volume queues + per-lane BVH/SDF-stack overflow spill ring.
  - `buf3`: Atomic queue counters (`SH_OP_ATOMIC_ADD_U32`) + HDR `RGBA32F` accumulation + Albedo/Normal/Depth/Motion AOVs + temporal history.
- **One Portable GPU Compute Profile First (Adreno-Safe `<= 31` vregs, `local=(64,1,1)`):** Runs identically across `adreno_a7xx`, `amd_rdna2`, `amd_rdna3`, and `spirv10`! Lean kernels (`wf_gen_rays`, `wf_intersect_bvh2`, `wf_sdf_trace_primary`, `wf_sdf_eval_grad_mat`, `wf_shade_surface`, `wf_intersect_shadow`, `wf_volume_scatter` with exit-bounded Woodcock/ratio-tracking, `wf_compact_queues`) use `<= 16 KiB` LDS (`8 KiB` 32-deep BVH2 stack + `8 KiB` 16-deep Override subgroup stack) with `buf2` spill for deeper trees. *(Optional `FEAT_GPU_RDNA64` fused `<= 64` vreg BVH4 mega-kernels may be enabled later as a pure performance optimization.)*
- **Queue Overflow, Cancellation & CPU `f64` Reference:** Bounded wavefront queues drain in multi-pass batches on overflow; cooperative job cancellation waits for in-flight GPU fences to retire before reclaiming VRAM slabs. Multi-threaded CPU SIMD mirrors every kernel, with outward-rounded `f64` interval bounds for certified final/query/export/collision paths.
- **Shading, Denoising & OCIO (`src/l4_render/core/`):** Principled BSDF v2, OpenPBR, Principled Hair (`Chiang`/`Huang`), Glass + Dispersion, BSSRDF (`Burley` / `Random Walk`), unified `BrickTree` volume/SDF scattering, Light Tree + MIS + Light/Shadow Linking, AOVs + Cryptomatte, shared **5-pass Edge-Stopping À-Trous Wavelet Denoiser**, and 1D shaper + 33³ tetrahedral OCIO LUTs (`AgX` SDR/HDR, `Filmic`, `ACES 1.3/2.0`, `Khronos PBR Neutral`, `False Color`, `Raw`).

### 2.3 Optional GPU Raster (`src/l4_render/gpu_raster/`, `FEAT_GPU_RASTER`, Post-M8)
Built strictly as an optional feature (`FEAT_GPU_RASTER`, deferred until [`sharkkhq/kyogre#13`](https://github.com/sharkkhq/kyogre/issues/13) adds native `R32U`/multi-MRT and `prim_id` — or as a lean 1-pass Forward+Shadow rasterizer) rather than maintaining a fragile 5-pass RGBA8-channel bit-packing workaround in core. `engine:"eevee"` keeps its stable alias to **Path Trace (Fast GI)** even when `engine:"gpu_raster"` ships.

---

## 3. Real-Time Live Preview of an Agent Working (`src/l7_runtime/preview/`, Zero-Token Passive)

Humans can watch an AI agent build, sculpt, rig, light, and render in real time with **strictly 0 bytes and 0 tokens added to MCP stdio** by passive preview transport.

### 3.1 Out-of-Band `PreviewEvent` Ring & Bounded Viewer Leases (`src/l7_runtime/preview/events.asm`)
- **Lock-Free Sequence-Tagged Ring Buffer:** 1,024 slots × 64 bytes (`64 KiB`, `std/atomic.asm` acquire/release) woken via `std/os/linux_proc.asm` (`eventfd2`) + `std/os/epoll_linux.asm`.
- **Zero-Leak Lease Lifetime (Critical Safety Invariant):**
  - `PreviewEvent` carries `(seq_no: u32, revision_id: u64, job_id: u64, frame_id: u32, surface_id: u32)` **by value** — ring entries NEVER own `Revision` refcounts!
  - A dropped ring event, coalesced `eventfd2` wake, stalled client, or browser disconnect can **never** leak a `Revision` or stall reclamation.
  - Instead, each attached viewer acquires a **bounded viewer lease** (at most **2 pinned Revisions**: 1 live + 1 user-scrubbed historical snapshot, auto-released on disconnect or timeout). On any `seq_no` gap, the viewer releases its stale lease, acquires the latest head `Revision`, and resyncs cleanly.

```kyogre
struct PreviewEvent, layout=c
    kind:         u16     // +0   1=REV_COMMIT, 2=OP_BEGIN, 3=OP_END, 4=TILE_READY, 5=JOB_PROG, 6=CUE, 7=LINT
    flags:        u16     // +2
    seq_no:       u32     // +4   monotonic sequence number for gap detection & resync
    revision_id:  u64     // +8   value ID only (NOT an owned refcount!)
    timestamp_ns: u64     // +16
    payload0:     u64     // +24  Handle / job_id / (frame_id<<32 | surface_id)
    payload1:     u64     // +32  dirty_mask / tile rect / progress_x100
    label:        u8[24]  // +40..63 inline truncated op/part label
end
assert PreviewEvent.SIZE == 64
```

### 3.2 Native Desktop Live Window (`src/l7_runtime/preview/window.asm`, `FEAT_WINDOW`)
- Native Wayland (zero-copy PRIME DMA-BUF swapchain via `std/gpu/swapchain.asm` + `std/os/linux_window.asm`, plus `lib/kstd/window_a64.asm` on AArch64) with automatic **X11/SHM fallback** AND **CPU-only Wayland `wl_shm` / X11 `PutImage` presentation** when no GPU is available!
- **Independent Human Camera & Live HUD:** Orbit/pan/zoom/focus-active-part and switch views (`1..4`: Studio / Wireframe / Fast GI / Path Trace Draft) without mutating the agent's scene camera. Top 32 px HUD (`std/gfx/font5x7.asm` on x86-64, portable fallback on AArch64 until [`sharkkhq/kyogre#9`](https://github.com/sharkkhq/kyogre/issues/9)) displays active agent op, revision `rN`, op latency, active modified part highlight, lint badges, and an interactive `[<<] r39..r42 [>>] [LIVE]` revision scrubber.

### 3.3 Headless / Remote Browser Live Viewport (`src/l7_runtime/preview/browser.asm`, `FEAT_HTTP_PREVIEW`)
- Pure-assembly non-blocking HTTP/1.1 + RFC 6455 WebSocket server (`std/os/net_linux.asm`, `std/os/epoll_linux.asm`, `std/net/http.asm`, `std/net/ws.asm`, `lib/kstd/http_ws.asm`), hardened with `Host`/`Origin` validation, constant-time bearer auth (`ct_eq`) for non-loopback binds, header `<= 8 KiB`, WS frame `<= 64 KiB`, `<= 8` clients, and idle `timerfd` timeouts.
- `GET /` serves an embedded `< 12 KiB` HTML5 Canvas viewer from `.rodata`.
- `GET /ws` streams binary dirty-tile frames carrying the complete generation header `(revision_id:u64, job_id:u64, frame_id:u32, surface_id:u16, spp:u16, x:u16, y:u16, w:u16, h:u16, codec:u8, flags:u8)` + QOI/PNG payload + compact JSON HUD updates, and accepts interactive browser orbit/pan/zoom, shading-mode, and revision-scrub messages with zero impact on MCP stdio.
