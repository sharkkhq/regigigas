# Regigigas

**Full Blender-class 3D creation, procedural modeling, simulation, animation, compositing, and rendering — reimagined as an agent-first, token-efficient runtime written 100% in portable Kyogre assembly.**

> Zero libc. Zero Python bloat. Zero desktop GUI overhead. Single standalone W^X ELF64 binary (dual-arch `sysv_x64` + `aapcs64` with portable Kyogre GPU shaders) exposing a minimal MCP server, headless CPU+GPU rendering, and real-time live preview of an agent working.

---

## Status

**Phase 0 — Specification & Kyogre Assembly Scaffolding**

- [Specification Index](docs/spec/README.md) *(in progress — co-authored with GPT-6.2 Sol & Gemini 4 Neon)*
- Reference directories `blender/` and `forma/` are gitignored local references only and are never committed to this repository.

## Building & Checking

Requires the [Kyogre](https://github.com/sharkkhq/kyogre) assembler toolchain:

```bash
make                # Build standalone ./regigigas binary (host ABI)
make check          # Prove contracts across both sysv_x64 and aapcs64
make test           # Run pure-assembly unit tests
```
