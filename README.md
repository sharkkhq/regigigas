# Regigigas

**Full Blender 5.4.0 Alpha 3D creation, procedural modeling, simulation, animation, compositing, and rendering — reimagined as an agent-first, minimal runtime written 100% in portable Kyogre assembly.**

> Zero libc. Zero Python bloat. Zero desktop GUI overhead. Single standalone strict W^X ELF64 binary per ABI (`sysv_x64` and `aapcs64`) with portable Kyogre GPU shaders (`amd_rdna2`, `amd_rdna3`, `adreno_a7xx`, `spirv10`), a CI-gated 4-tool MCP server (`<= 950 o200k` cold tokens), 3-tier headless CPU+GPU rendering, and zero-token out-of-band Live Preview of an agent working.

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

## Phase 0 Scaffold & Local `lib/kstd/` Polyfills

Implemented and contract-verified across both `sysv_x64` and `aapcs64`:
- `src/l0_abi/core.asm` — Layer 0 ABI constants, all 39 Blender ID kinds, error codes, strictness masks, and cache-aligned structs (`RuntimeCtx`, `IdHandle`, `EpochTable`, `EpochEntry`, `CowChunk`, `SlabPool`, `TelemetryEvent`).
- `lib/kstd/os_ext_linux.asm` — Dual-arch Linux syscall wrappers missing from `kyogre/std/os/linux.asm` (`os_mprotect`, `os_fstat`, `os_mremap`, `os_sched_getaffinity`).
- `lib/kstd/alloc_slab.asm` — Dual-arch lock-free ABA-safe (`(aba_gen:32 | slot_idx:32)`) guard-paged `SlabPool`.
- `lib/kstd/json_ext.asm` — Dual-arch `json_w_f64_bits` / `json_w_f32_bits` extending `std/json.asm` `JsonWriter` (NaN/Inf -> `null`).
- `lib/kstd/png.asm` — Dual-arch freestanding PNG RGBA8 encoder built over `std/compress/deflate.asm`.
- `src/main.asm` — Standalone 8 KiB strict W^X ELF64 binary (`--version`, `spec`, and stdio JSON-RPC `mcp` `tools/list` scaffold).

## Building, Checking & Testing

Requires the [Kyogre](https://github.com/sharkkhq/kyogre) assembler toolchain:

```bash
make check          # Prove all contracts across both sysv_x64 and aapcs64
make                # Build standalone strict W^X ELF64 ./regigigas binary
make test           # Run dual-arch contract checks, W^X verification, kstd tests & MCP smoke test
```

> Local `blender/` and `forma/` directories are gitignored reference checkouts only and are never committed to this repository.
