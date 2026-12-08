#!/usr/bin/env python3
"""Canonical Regigigas Registry Compiler (M3a).

Compiles all 18 domain topics + `root` (= 19 topics), multi-page docs, direct 1-hop
record selectors (e.g. `fields:sdf.sweep`), and the canonical 85-modifier metadata
from one single source of truth into `src/l5_lang/topics_data.asm`:
  - Sorted 24-byte / 8-byte-aligned `TopicEntry` index (`key_hash`, `off`, `clen`, `rlen`, `_pad`)
  - Raw LZ4 block compressed `.rodata` blob compatible 1:1 with `std/compress/lz4.asm`
  - Enforces `rlen <= 4096`, every page <= 560 tokens (`root < 300`).
"""
import json
import os
import re
import struct

FNV_OFFSET = 0xCBF29CE484222325
FNV_PRIME = 0x100000001B3


def fnv1a_64(data: bytes) -> int:
    h = FNV_OFFSET
    for b in data:
        h ^= b
        h = (h * FNV_PRIME) & 0xFFFFFFFFFFFFFFFF
    return h


def estimate_tokens(text: str) -> int:
    """Conservative upper-bound token estimator (matches/exceeds o200k_base)."""
    pieces = re.findall(r"[A-Za-z0-9_]+|[^\sA-Za-z0-9_]", text)
    return max(len(pieces), (len(text) + 3) // 4)


def lz4_block_compress(src: bytes) -> bytes:
    """Pure-Python standard raw LZ4 block compressor (100% compatible with std/compress/lz4.asm)."""
    n = len(src)
    if n == 0:
        return b""
    out = bytearray()
    anchor = 0
    ip = 0
    ht = {}
    mflimit = n - 12
    matchlimit = n - 5

    def emit_len(val: int):
        while val >= 255:
            out.append(255)
            val -= 255
        out.append(val)

    while ip < mflimit:
        seq = src[ip:ip + 4]
        ref = ht.get(seq)
        ht[seq] = ip
        if ref is not None and 0 < (ip - ref) <= 65535 and src[ref:ref + 4] == seq:
            lit_len = ip - anchor
            # Extend match
            ml = 4
            while ip + ml < matchlimit and src[ref + ml] == src[ip + ml]:
                ml += 1
            tok_lit = min(lit_len, 15)
            tok_mat = min(ml - 4, 15)
            out.append((tok_lit << 4) | tok_mat)
            if lit_len >= 15:
                emit_len(lit_len - 15)
            out.extend(src[anchor:ip])
            out.extend(struct.pack("<H", ip - ref))
            if ml - 4 >= 15:
                emit_len(ml - 4 - 15)
            ip += ml
            anchor = ip
        else:
            ip += 1

    # Emit final literals sequence (no offset/match)
    lit_len = n - anchor
    tok_lit = min(lit_len, 15)
    out.append(tok_lit << 4)
    if lit_len >= 15:
        emit_len(lit_len - 15)
    out.extend(src[anchor:n])
    return bytes(out)


def lz4_block_decompress_verify(comp: bytes, expected_len: int) -> bytes:
    """Reference decoder matching std/compress/lz4.asm to self-check every emitted page."""
    out = bytearray()
    i = 0
    n = len(comp)
    while i < n:
        tok = comp[i]
        i += 1
        lit_len = tok >> 4
        if lit_len == 15:
            while True:
                b = comp[i]
                i += 1
                lit_len += b
                if b != 255:
                    break
        out.extend(comp[i:i + lit_len])
        i += lit_len
        if i >= n:
            break
        off = comp[i] | (comp[i + 1] << 8)
        i += 2
        assert off > 0 and off <= len(out), f"bad lz4 offset {off} > {len(out)}"
        ml = (tok & 0x0F) + 4
        if (tok & 0x0F) == 15:
            while True:
                b = comp[i]
                i += 1
                ml += b
                if b != 255:
                    break
        for _ in range(ml):
            out.append(out[-off])
    assert len(out) == expected_len, f"lz4 mismatch {len(out)} != {expected_len}"
    return bytes(out)


# Canonical 85-modifier inventory (Blender 5.4 + 4 Regigigas SDF/Voxel bridges)
MODIFIERS_85 = [
    # Generate (22)
    ("array", "generate", "core"), ("bevel", "generate", "core"), ("boolean", "generate", "core"),
    ("build", "generate", "meta"), ("decimate", "generate", "core"), ("edge_split", "generate", "core"),
    ("mask", "generate", "meta"), ("mirror", "generate", "core"), ("multires", "generate", "meta"),
    ("remesh", "generate", "core"), ("screw", "generate", "core"), ("skin", "generate", "meta"),
    ("solidify", "generate", "core"), ("subsurf", "generate", "core"), ("triangulate", "generate", "core"),
    ("volume_to_mesh", "generate", "core"), ("weld", "generate", "core"), ("wireframe", "generate", "core"),
    ("to_sdf", "generate", "core"), ("to_voxel", "generate", "core"), ("to_mesh", "generate", "core"),
    ("geometry_nodes", "generate", "core"),
    # Deform (22)
    ("armature", "deform", "meta"), ("cast", "deform", "core"), ("curve", "deform", "meta"),
    ("displace", "deform", "core"), ("hook", "deform", "meta"), ("laplacian_deform", "deform", "meta"),
    ("laplacian_smooth", "deform", "core"), ("lattice", "deform", "meta"), ("mesh_deform", "deform", "meta"),
    ("shrinkwrap", "deform", "meta"), ("simple_deform", "deform", "core"), ("smooth", "deform", "core"),
    ("corrective_smooth", "deform", "core"), ("surface_deform", "deform", "meta"), ("warp", "deform", "meta"),
    ("wave", "deform", "core"), ("volume_displace", "deform", "meta"), ("sdf_warp", "deform", "core"),
    ("taper", "deform", "core"), ("twist", "deform", "core"), ("bend", "deform", "core"),
    ("stretch", "deform", "core"),
    # Modify (13)
    ("data_transfer", "modify", "meta"), ("mesh_cache", "modify", "meta"), ("mesh_sequence_cache", "modify", "meta"),
    ("normal_edit", "modify", "meta"), ("weighted_normal", "modify", "meta"), ("uv_project", "modify", "meta"),
    ("uv_warp", "modify", "meta"), ("vertex_weight_edit", "modify", "meta"), ("vertex_weight_mix", "modify", "meta"),
    ("vertex_weight_proximity", "modify", "meta"), ("mesh_to_volume", "modify", "core"),
    ("sdf_bricks", "modify", "core"), ("sdf_paint", "modify", "core"),
    # Physics (13)
    ("cloth", "physics", "meta"), ("collision", "physics", "meta"), ("dynamic_paint", "physics", "meta"),
    ("explode", "physics", "meta"), ("fluid", "physics", "meta"), ("ocean", "physics", "meta"),
    ("particle_instance", "physics", "meta"), ("particle_system", "physics", "meta"), ("soft_body", "physics", "meta"),
    ("surface", "physics", "meta"), ("rigid_body", "physics", "meta"), ("sdf_collider", "physics", "meta"),
    ("force_field", "physics", "meta"),
    # Drawing / Grease Pencil (15)
    ("gp_array", "drawing", "meta"), ("gp_build", "drawing", "meta"), ("gp_color", "drawing", "meta"),
    ("gp_dash", "drawing", "meta"), ("gp_envelope", "drawing", "meta"), ("gp_hook", "drawing", "meta"),
    ("gp_lattice", "drawing", "meta"), ("gp_length", "drawing", "meta"), ("gp_lineart", "drawing", "meta"),
    ("gp_mirror", "drawing", "meta"), ("gp_noise", "drawing", "meta"), ("gp_offset", "drawing", "meta"),
    ("gp_outline", "drawing", "meta"), ("gp_simplify", "drawing", "meta"), ("gp_thick", "drawing", "meta"),
]
assert len(MODIFIERS_85) == 85, f"Expected 85 modifiers, got {len(MODIFIERS_85)}"


def build_registry():
    """Returns dict[(topic, page)] -> compact JSON object."""
    pages = {}

    # 0. root (< 300 tokens)
    pages[("root", "1")] = {
        "topic": "root", "page": "1", "next": None,
        "topics": [
            "language", "scene", "mesh", "curves", "fields", "sculpt",
            "uv", "modifiers", "graphs", "materials", "render", "animation",
            "simulation", "compositor", "media", "io", "verify", "preview",
        ],
        "usage": "inspect(topic:'<id>', page:'1'|'<record>')",
    }

    # 1. language
    pages[("language", "1")] = {
        "topic": "language", "page": "1", "next": "2",
        "syntax": "units mm|cm|m; let k=expr; _tmp=expr; Part=expr|op(...); ?query();",
        "bindings": {"let": "persists param", "_name": "local temp", "Name": "persists Record in Store"},
        "records": "39 KIND_* IDs (Mesh,Volume,Object,Scene,Mat,Graph,Armature,Clip,Sim...)",
        "errors": "{rev,rev_hash,committed,rollback,error:{code,phase,message,at,hint}}",
    }
    pages[("language", "2")] = {
        "topic": "language", "page": "2", "next": None,
        "recipes": ["save(scene,key:'out.png',view:'four_views')", "save(scene,key:'part.glb')", "run(render(...))"],
        "tx": ["tx(action:'begin')", "tx(action:'commit',tx:'tx1')", "tx(action:'abort',tx:'tx1')", "tx(action:'restore',rev:'r1')"],
        "reflection": ["op(name)", "Properties(id)"],
    }

    # 2. scene
    pages[("scene", "1")] = {
        "topic": "scene", "page": "1", "next": None,
        "ops": ["scene.use(name)", "object(data:,xform:)", "collection(name,items:[])", "instance(proto,xform:,overrides:)"],
        "transforms": ["move((x,y,z))", "rot((rx,ry,rz))", "scale((sx,sy,sz))", "on(target)", "align(target,axis:)"],
        "extras": ["parent(child,parent)", "view_layer(...)", "empty(image:)"],
    }

    # 3. mesh
    pages[("mesh", "1")] = {
        "topic": "mesh", "page": "1", "next": "2",
        "primitives": ["box(w,d,h)", "plane(w,d)", "cyl(r,h,seg:)", "cone(r0,h,r1:)", "sphere(r,seg:)"],
        "booleans": ["cut(a,b)", "union(a,b)", "intersect(a,b)"],
        "cad_ops": ["bevel(w)", "shell(t)", "move((x,y,z))", "scale((x,y,z))", "rot((rx,ry,rz))", "on(other)"],
        "intents": ["solid (WT=ok NM=0 B=0)", "surface (open 2-manifold)", "general (raw WIP)"],
    }
    pages[("mesh", "2")] = {
        "topic": "mesh", "page": "2", "next": None,
        "domains": ["vert", "edge", "face", "corner", "point", "curve", "instance"],
        "components": ["Mesh", "Curves", "Points", "Volume", "Instances", "Drawing", "EditMesh"],
        "invariants": "Automatic WT/NM/B/genus/volume/area/AABB + Contacts on every commit",
    }

    # 4. curves
    pages[("curves", "1")] = {
        "topic": "curves", "page": "1", "next": None,
        "types": ["bezier", "poly", "nurbs", "text3d", "metaball", "drawing (GPv3)"],
        "ops": ["curve.bezier(pts:)", "curve.sweep(profile,path:)", "drawing.layer(name)", "drawing.stroke(pts:,radius:)"],
    }

    # 5. fields (SDF + Voxel + Volume + 1-hop record selectors!)
    pages[("fields", "1")] = {
        "topic": "fields", "page": "1", "next": "2",
        "primitives_3d": ["sdf.sphere(r:)", "sdf.box(size:,round:)", "sdf.cyl(r:,h:)", "sdf.cone(h:,r0:,r1:,angle:,round:,wall:)", "sdf.torus(R:,r:)", "sdf.capsule(a:,b:,r:)", "sdf.ellipsoid(radii:)", "sdf.helix(radius:,pitch:,turns:,tube:)"],
        "primitives_2d": ["sdf.circle(kind:,r:,inner:)", "sdf.polyline(pts:,closed:,fillets:)", "sdf.bezier(segments:,radii:)"],
        "lifts": ["sdf.extrude(height:,bevel:)", "sdf.revolve(axis:,start:,sweep:,pitch:)", "sdf.sweep(profile,path:,frame:'rmf')"],
        "records": ["sdf.blend", "sdf.trim", "sdf.sweep", "sdf.cone", "sdf.ellipsoid", "sdf.helix", "voxel"],
    }
    pages[("fields", "2")] = {
        "topic": "fields", "page": "2", "next": None,
        "blends": ["hard", "smooth", "cubic", "exp", "chamfer", "stairs", "columns", "groove", "engrave", "tongue", "limit (avoid)"],
        "domain_ops": ["sdf.trim(clip:,mode:'solid'|'surface'|'shell')", "sdf.onion(t:)", "array(kind:'linear'|'grid'|'radial')", "mirror(kind:'planes'|'dihedral'|'radial')"],
        "bridges": ["to_sdf(mesh)", "to_voxel(mesh,pitch:)", "to_mesh(field,method:'surface_nets'|'qef',pitch:)", "sdf.bricks(pitch:,band:)"],
        "voxels": ["load/save(.vox)", "voxel.grid(pitch:)", "voxel.fill", "voxel.erase", "voxel.remap"],
    }
    pages[("fields", "sdf.blend")] = {
        "topic": "fields", "page": "sdf.blend", "next": None,
        "sig": "union|cut|intersect(a, b, geo_blend:sdf.blend(kind, width:, depth:, protect:, clearance:, feather:))",
        "kinds": {
            "smooth": "m - 0.25*k*t^2 (L<=max)",
            "cubic": "m - (1/6)*k*t^3 (L<=max)",
            "chamfer": "min(m,(a+b-k)/sqrt2) (L<=(La+Lb)/sqrt2)",
            "groove": "max(a,min(a+d,w/2-|b|))",
            "engrave": "max(a,(a+d-s|b|)/sqrt(1+s^2))",
            "limit": "H + g(D)*(G-H) with clearance c, feather w",
        },
    }
    pages[("fields", "sdf.sweep")] = {
        "topic": "fields", "page": "sdf.sweep", "next": None,
        "sig": "sdf.sweep(profile:Sdf<2>, path:Curve, frame:'rmf'|'explicit', twist:0, scale:1, cap:true)",
        "contract": "Bishop Rotation-Minimizing Frame; Lipschitz certified L_sweep; exact end-caps.",
    }
    pages[("fields", "sdf.cone")] = {
        "topic": "fields", "page": "sdf.cone", "next": None,
        "sig": "sdf.cone(h:, r0:, r1:0, angle?:, round:0, wall?:, curve:0, cap:true)",
        "modes": "standard (r1=0), frustum (r1>0), iso-cone (angle), rounded, hollow (wall), curved meridian.",
    }
    pages[("fields", "sdf.ellipsoid")] = {
        "topic": "fields", "page": "sdf.ellipsoid", "next": None,
        "sig": "sdf.ellipsoid(radii:(rx,ry,rz))",
        "contract": "Exact L=1 Euclidean distance via shifted Lagrange Newton-bisection; handles spheres, spheroids & evolute.",
    }
    pages[("fields", "sdf.helix")] = {
        "topic": "fields", "page": "sdf.helix", "next": None,
        "sig": "sdf.helix(radius:, pitch:, turns:, tube:, phase:0, hand:1, cap:true)",
        "contract": "Exact L=1 finite helical spine via meridian projection across candidate turns + endpoints.",
    }
    pages[("fields", "sdf.trim")] = {
        "topic": "fields", "page": "sdf.trim", "next": None,
        "sig": "sdf.trim(field, clip:, mode:'solid'|'surface'|'shell', thickness:, cap:true)",
        "contract": "Clips field against plane/curved/bent carrier; shell extracts |d|-t/2.",
    }
    pages[("fields", "voxel")] = {
        "topic": "fields", "page": "voxel", "next": None,
        "storage": "Unified 2-level sparse BrickTree (32^3 BrickTile -> 8^3 VoxelBrick u8 palette 1..255)",
        "io": "MagicaVoxel v150 .vox R/W preserving palette indices & MATL; watertight face-culled to_mesh.",
    }

    # 6. sculpt
    pages[("sculpt", "1")] = {
        "topic": "sculpt", "page": "1", "next": None,
        "engines": ["brush_tree (BVH)", "adaptive_topology", "multilevel_sculpt"],
        "brushes": ["draw", "clay", "crease", "inflate", "grab", "smooth", "pinch", "flatten", "scrape", "mask"],
        "remesh": ["voxel_remesh", "quadriflow", "dualcon", "decimate"],
    }

    # 7. uv
    pages[("uv", "1")] = {
        "topic": "uv", "page": "1", "next": None,
        "unwrap": ["abf", "lscm", "slim", "smart_project", "box_project"],
        "ops": ["uv.seam", "uv.pin", "uv.pack_islands", "uv.udim", "uv.mikktspace"],
    }

    # 8. modifiers (all 85 split cleanly across 3 pages + direct records!)
    m_gen = [m[0] for m in MODIFIERS_85 if m[1] == "generate"]
    m_def = [m[0] for m in MODIFIERS_85 if m[1] == "deform"]
    m_mod = [m[0] for m in MODIFIERS_85 if m[1] in ("modify", "physics", "drawing")]
    pages[("modifiers", "1")] = {
        "topic": "modifiers", "page": "1", "next": "2",
        "count": 85, "category": "generate (22)",
        "ops": m_gen,
        "usage": "Part | mod.<name>(...)  (non-destructive EvalGraph stack)",
    }
    pages[("modifiers", "2")] = {
        "topic": "modifiers", "page": "2", "next": "3",
        "category": "deform (22)",
        "ops": m_def,
        "core_deform": "simple_deform(mode:'twist'|'bend'|'taper'|'stretch', angle:, factor:), smooth, displace, wave, cast, sdf_warp",
    }
    pages[("modifiers", "3")] = {
        "topic": "modifiers", "page": "3", "next": None,
        "category": "modify (13) + physics (13) + drawing (15)",
        "ops": m_mod,
    }
    pages[("modifiers", "mod.to_sdf")] = {
        "topic": "modifiers", "page": "mod.to_sdf", "next": None,
        "sig": "mod.to_sdf(sign:'closed'|'unsigned'|'shell', pitch:)",
        "contract": "Converts mesh to DistanceField in BrickTree while preserving live source mesh.",
    }
    pages[("modifiers", "mod.to_mesh")] = {
        "topic": "modifiers", "page": "mod.to_mesh", "next": None,
        "sig": "mod.to_mesh(method:'surface_nets'|'qef', pitch:, intent:'solid'|'surface')",
        "contract": "Extracts watertight triangle mesh from DistanceField or BrickTree with invariant audit.",
    }

    # 9. graphs
    pages[("graphs", "1")] = {
        "topic": "graphs", "page": "1", "next": None,
        "domains": ["graph geo", "graph shader", "graph comp", "graph tex"],
        "eval": "Demand-evaluated acyclic Kahn DAG; unused branches stay unevaluated; batch SIMD kernels.",
        "nodes": ["math", "vec_math", "mix", "clamp", "map_range", "noise", "transform", "mesh_prim", "join_geo", "sdf_prim", "sdf_bool", "sdf_to_mesh"],
    }

    # 10. materials
    pages[("materials", "1")] = {
        "topic": "materials", "page": "1", "next": None,
        "presets": [
            "terracotta", "clay", "steel", "brass", "slate", "oak",
            "red", "green", "blue", "white", "black", "gray",
            "aluminum", "copper", "gold", "#RRGGBB",
        ],
        "shaders": ["principled_v2", "openpbr", "hair", "principled_volume", "emission"],
        "sdf_mats": ["sdf.slot(name,color:,roughness:)", "sdf.materials(slots:,color_blend:,mat_blend:)", "sdf.paint(stroke,material:)"],
    }

    # 11. render
    pages[("render", "1")] = {
        "topic": "render", "page": "1", "next": None,
        "engines": ["studio (512x512 4-view CPU PNG ~4ms + SVG)", "path_trace (mixed Tri+SDF+Voxel+SSS, Fast GI)"],
        "views": ["iso", "front", "right", "top", "four_views (quad)"],
        "workspaces": "per-quadrant live preview (Clay/Wire/Normals/SDF/Slice/PathTrace/UV/Graph/Timeline/Comp/Diag)",
        "aovs": ["beauty", "normal", "depth", "albedo", "cryptomatte"],
    }

    # 12. animation
    pages[("animation", "1")] = {
        "topic": "animation", "page": "1", "next": None,
        "rigging": ["armature", "b_bones", "lbs", "dual_quat", "ik (dls/sdls/itasc)", "29 constraints"],
        "timeline": ["clips (slotted actions)", "key_curves (13 interps, 8 mods)", "clip_tracks (NLA)", "shape_keys", "W^X drivers"],
    }

    # 13. simulation
    pages[("simulation", "1")] = {
        "topic": "simulation", "page": "1", "next": None,
        "solvers": ["rigid_body (Bullet + native SDF CCD)", "cloth", "soft_body", "fluid (FLIP/APIC/Gas on BrickTree)", "particles"],
        "determinism": "Seeded rational ticks; bit-exact across sysv_x64 & aapcs64.",
    }

    # 14. compositor
    pages[("compositor", "1")] = {
        "topic": "compositor", "page": "1", "next": None,
        "nodes": "87 compositor nodes + drawing FX + repeat/closure/bundle blocks",
        "ops": ["glare", "blur", "color_balance", "cryptomatte", "ocio_convert", "alpha_over", "denoise"],
    }

    # 15. media
    pages[("media", "1")] = {
        "topic": "media", "page": "1", "next": None,
        "sequence": "128-channel VSE + 13 transitions + 12 strip modifiers + audio DSP + OTIO",
        "tracking": "2D/Planar/SfM motion tracking + 4 lens models + Bezier masks",
    }

    # 16. io
    pages[("io", "1")] = {
        "topic": "io", "page": "1", "next": None,
        "native_formats": [
            "png", "svg", "qoi", "exr", "hdr",
            "obj", "stl", "ply", "glb (Y-up PBR)", "3mf (PKZIP+OPC)",
            "vox (MagicaVoxel v150)", "blend (SDNA 504.13)",
            "usda (OpenUSD)", "bvh (mocap)", "spz (Gaussian splat v2)", "otio",
        ],
        "security": "openat2(RESOLVE_BENEATH|RESOLVE_NO_SYMLINKS|RESOLVE_NO_MAGICLINKS) + streaming zlib bomb guard + WAL1 crash recovery.",
    }

    # 17. verify
    pages[("verify", "1")] = {
        "topic": "verify", "page": "1", "next": None,
        "queries": ["?observe()", "?lint()", "?clearance(a,b)", "?sdf.audit(id)"],
        "mesh_invariants": "WT (watertight), NM (non-manifold), B (boundary), genus, volume, area, AABB, Contacts",
        "field_invariants": "SDF_LIPSCHITZ, SDF_EMPTY_BOUNDS, SDF_TRIM_DEGENERATE, FIELD_BRICK_BUDGET",
    }

    # 18. preview
    pages[("preview", "1")] = {
        "topic": "preview", "page": "1", "next": None,
        "modes": ["--preview (native Wayland/X11 multi-workspace quad + toggleable HUD)", "--preview-http <port> [--preview-token <tok>] (HTTP/1.1 + RFC 6455 WS)"],
        "ws_cmds": ["quad (q,ws,src,rev)", "preset (id:0..3)", "codec:qoi|png", "scrub/live/orbit"],
        "controls": "Tab cycle workspace, 1-4 presets, F solo quad, H toggle HUD, [/] scrub, L=LIVE; 0 tokens on MCP stdio.",
    }

    return pages


def generate():
    pages = build_registry()
    entries = []
    blob = bytearray()
    max_toks = 0

    for (topic, page), obj in sorted(pages.items()):
        key = f"{topic}:{page}".encode("utf-8")
        assert len(key) < 128
        body = json.dumps(obj, separators=(",", ":")).encode("utf-8")
        toks = estimate_tokens(body.decode("utf-8"))
        if topic == "root":
            assert toks < 300, f"root page exceeds 300 tokens: {toks}"
        else:
            assert toks <= 560, f"{topic}:{page} exceeds 560 tokens: {toks}"
        max_toks = max(max_toks, toks)

        raw = bytes([len(key)]) + key + body
        assert len(raw) <= 4096, f"{topic}:{page} raw len {len(raw)} > 4096"
        comp = lz4_block_compress(raw)
        # Self-verify decompression byte-for-byte!
        assert lz4_block_decompress_verify(comp, len(raw)) == raw

        off = len(blob)
        blob.extend(comp)
        entries.append((fnv1a_64(key), off, len(comp), len(raw), f"{topic}:{page}"))

    # Sort entries ascending by 64-bit FNV-1a hash for O(log N) binary search!
    entries.sort(key=lambda e: e[0])

    out_path = "src/l5_lang/topics_data.asm"
    lines = [
        "// AUTO-GENERATED BY tools/gen_registry.py — DO NOT EDIT BY HAND",
        "// 19 topics (root + 18 domains), multi-page + 1-hop record selectors, raw LZ4 compressed.",
        f"// Pages: {len(entries)}, Max est tokens/page: {max_toks}, Compressed blob: {len(blob)} B",
        "",
        "if_arch x86",
        "    bits 64",
        "end",
        "",
        f"TOPIC_ENTRY_COUNT = {len(entries)}",
        f"TOPIC_BLOB_BYTES  = {len(blob)}",
        f"MOD_REGISTRY_COUNT = {len(MODIFIERS_85)}",
        "",
        "struct TopicEntry, layout=c",
        "    key_hash: u64       // +0  FNV-1a 64-bit hash of '<topic>:<page>'",
        "    off:      u32       // +8  byte offset in topic_lz4_blob",
        "    clen:     u32       // +12 compressed byte length",
        "    rlen:     u32       // +16 raw uncompressed byte length (<= 4096)",
        "    _pad:     u32       // +20 reserved 0",
        "end",
        "assert TopicEntry.SIZE == 24",
        "assert TopicEntry.ALIGN == 8",
        "",
        "region rodata, align=8",
        "topic_index:",
    ]
    for h, off, clen, rlen, label in entries:
        lines.append(f"    // {label} (clen={clen}, rlen={rlen})")
        lines.append(f"    qword 0x{h:016X}")
        lines.append(f"    dword {off}, {clen}, {rlen}, 0")
    lines.append(f"assert $ - topic_index == {len(entries) * 24}")
    lines.append("")
    lines.append("align 8")
    lines.append("topic_lz4_blob:")
    for i in range(0, len(blob), 16):
        chunk = blob[i:i + 16]
        hexes = ", ".join(f"0x{b:02X}" for b in chunk)
        lines.append(f"    byte {hexes}")
    lines.append(f"assert $ - topic_lz4_blob == {len(blob)}")
    lines.append("")
    # Emit canonical 85-modifier hash table (16 B per entry: u64 name_hash, u16 id, u8 cat_id, u8 impl_tier, u32 _pad)
    cat_map = {"generate": 0, "deform": 1, "modify": 2, "physics": 3, "drawing": 4}
    tier_map = {"core": 1, "meta": 0}
    lines.append("align 8")
    lines.append("mod_registry_table:")
    for idx, (mname, cat, tier) in enumerate(MODIFIERS_85):
        mh = fnv1a_64(mname.encode("utf-8"))
        lines.append(f"    // [{idx:2d}] {mname} ({cat}, {tier})")
        lines.append(f"    qword 0x{mh:016X}")
        lines.append(f"    word {idx}, {(tier_map[tier] << 8) | cat_map[cat]}")
        lines.append("    dword 0")
    lines.append(f"assert $ - mod_registry_table == {len(MODIFIERS_85) * 16}")
    lines.append("end")
    lines.append("")

    with open(out_path, "w") as f:
        f.write("\n".join(lines))
    print(f"Generated {out_path}: {len(entries)} pages (19 topics), {len(blob)} B LZ4 blob, max_est_tokens={max_toks}, {len(MODIFIERS_85)} modifiers")


if __name__ == "__main__":
    generate()
