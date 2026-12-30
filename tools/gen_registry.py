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
        "syntax": "units um|mm|cm|m|in|ft; let k=expr; def fn(a,b)=expr_or_pipe; camera(...); light(...); comp(...); seq.strip(...); rig.bone/key/constrain(...); _tmp=src|op; Part=src|op(...); del(Name); ?query();",
        "math": "pi, +-*/% (floored mod), unary +/-fn(), sqrt, sin, cos, tan, atan2, abs, floor, ceil, round, min, max, clamp, pow; suffixes um|mm|cm|m|in|ft & deg|rad",
        "bindings": {"let": "persists scalar (unbounded)", "def": "parametric scalar/mesh macro (unbounded)", "_name": "local temp mesh", "Name": "persists Record in Store", "del": "deletes Record"},
        "patterns": "inline cut/union/intersect(prim(...)|ops) & bounded at:[(x,y,z) for i in range(n)] point comprehensions",
        "errors": "atomic rollback of StoreTx, let vars, def macros, scene/rig/seq meta & unit_scale on any parse/eval/strict error",
    }
    pages[("language", "2")] = {
        "topic": "language", "page": "2", "next": None,
        "mcp_tools": [
            "eval(src,tx?,base?,out?,inline?)",
            "inspect() for scene; inspect(topic|id|job|since|query,page?,rev?,tx?)",
            "tx(action:'begin'|'commit'|'abort'|'restore',tx?,rev?)",
            "export(spec,rev?,inline?,part?,view?,size?,mode?,section_z?,scale_ref?)",
            "Only declared keys and types. Use at most one inspect selector.",
        ],
        "out_keys": ["out.png", "out.svg", "pathtrace.png", "pathtrace.exr", "pathtrace.hdr", "part.glb", "part.obj", "part.stl", "part.ply", "part.3mf", "part.step", "part.vox", "scene.blend", "scene.usda", "clip.bvh", "seq.otio", "splat.spz", "part.model", "part.model.txt", "map.texture", "bundle.pack"],
        "roadmap_internal": "[roadmap/internal] script reflection op(name)/Properties(id) and non-MESH KIND_* script bindings",
    }

    # 2. scene
    pages[("scene", "1")] = {
        "topic": "scene", "page": "1", "next": None,
        "transforms": ["move((x,y,z))", "rot((rx,ry,rz)) (deg or rad)", "scale((sx,sy,sz))", "scale(s)", "on(Target)", "align(Target)", "align(Target,axis:x|y|z|xy|xyz)"],
        "scene_directives": [
            "camera(x,y,z,tx,ty,tz[,fov_deg]) (overrides path-trace camera)",
            "light(x,y,z,r,g,b[,radius]) (overrides path-trace area light)",
        ],
        "import_attach": ["load(\"file.glb|obj|stl|model|model.txt|pack\")", "del(Name|\"Name\")", "attach(Parent,\"BoneName\")"],
        "roadmap_internal": "[roadmap/internal] scene.use, object, collection, instance, parent, view_layer, empty",
    }

    # 3. mesh
    pages[("mesh", "1")] = {
        "topic": "mesh", "page": "1", "next": "2",
        "primitives": [
            "box(w,d,h)", "plane(w,d)", "cyl(r,h,seg:)", "cone(r,h,seg:)", "sphere(r,seg:)", "qef_box(w,d,h)",
            "pipe(r_out,r_in,h,seg:)", "gear(teeth,module,h,bore:)", "loft(r0,r1,h,seg:)",
            "revolve([(r,z),...],seg:)", "extrude2d([(x,y),...],h)", "load(\"file.glb|obj|stl|model|model.txt|pack\")",
        ],
        "kwargs": "box: w|x,d|y,h|z; cyl/cone: r|radius,h|z,seg:; pipe: r_out|ro,r_in|ri,h,seg:; gear: teeth|z (dimless),module|m,h,bore:; loft: r0,r1,h,seg:",
        "booleans": ["Part|cut(ToolExpr[,at:[(x,y,z),...]|[(...) for i in range(n)]])", "Part|union(ToolExpr[,at:[...]])", "Part|intersect(ToolExpr)"],
        "cad_ops": ["bevel(w)", "shell(t)", "move((x,y,z))", "rot((rx,ry,rz))", "scale(s|(sx,sy,sz))", "on(Target)", "align(Target,axis:)"],
        "intents": ["mesh_intent(solid) (default: WT=ok NM=0 B=0)", "mesh_intent(surface) (open 2-manifold)", "mesh_intent(general) (raw WIP)"],
    }
    pages[("mesh", "2")] = {
        "topic": "mesh", "page": "2", "next": None,
        "remesh_ops": ["Part|remesh(pitch)", "Part|decimate(cell)", "Part|uv_unwrap()"],
        "invariants": "Automatic V/F/WT/NM/B/genus/volume/size + Contacts on every commit and ?observe()",
        "roadmap_internal": "[roadmap/internal] sub-element selection domains (vert/edge/face/corner) and Curves/Points/Instances components",
    }

    # 4. curves
    pages[("curves", "1")] = {
        "topic": "curves", "page": "1", "next": None,
        "callable_drawing": [
            "stroke_ribbon(len,amp,rad) | drawing.ribbon(len,amp,rad)",
            "stroke_loop(R,rad,wave) | drawing.loop(R,rad,wave)",
            "stroke_fill(radius,thick) | drawing.fill(radius,thick)",
            "stroke_pts(x0,y0,z0,r0,...[,closed:1,sides:8])",
            "Part|draw_fx(\"wave\"|\"swirl\"|\"flip\"|\"pixelate\"|\"rim\"|\"shadow\"|\"colorize\"|\"blur\"|\"glow\",p0[,p1])",
            "Part|swirl(amp[,radius])",
        ],
        "roadmap_internal": "[roadmap/internal] curve.bezier, curve.sweep, nurbs, text3d, metaball, drawing.layer, drawing.stroke",
    }

    # 5. fields (SDF + Voxel + Volume + 1-hop record selectors!)
    pages[("fields", "1")] = {
        "topic": "fields", "page": "1", "next": "2",
        "callable_sdf": [
            "sdf.box(w,d,h)", "sdf.sphere(r)", "sdf.cyl(r,h)", "sdf.cone(r0,r1,h)", "sdf.capsule(r,h)",
            "torus(R,r) | sdf.torus(R,r)", "ellipsoid(rx,ry,rz) | sdf.ellipsoid(rx,ry,rz)",
            "helix(radius,pitch,turns) | sdf.helix(radius,pitch,turns)",
            "sdf_blend(R,r,k) | sdf.blend(R,r,k)", "qef_box(w,d,h)",
        ],
        "composable_blends": ["Part|sdf_union(ToolExpr,k[,pitch])", "Part|sdf_cut(ToolExpr,k[,pitch])", "Part|sdf_onion(thick[,pitch])"],
        "records": ["sdf.blend", "sdf.trim", "sdf.sweep", "sdf.cone", "sdf.ellipsoid", "sdf.helix", "voxel"],
        "roadmap_internal": "[roadmap/internal] 2D sdf.circle/polyline/bezier, sdf.extrude/revolve/sweep",
    }
    pages[("fields", "2")] = {
        "topic": "fields", "page": "2", "next": None,
        "callable_ops": ["Part|remesh(pitch) (Mesh->SDF->QEF)", "Part|sdf_union/sdf_cut/sdf_onion", "Part|array(n,dx[,dy,dz])", "Part|mirror(axis:x|y|z)"],
        "voxels": "MagicaVoxel v150 .vox export via MCP export/out[]",
        "roadmap_internal": "[roadmap/internal] sdf.trim, to_sdf, to_voxel, to_mesh, sdf.bricks, voxel.grid/fill/erase/remap, cubic/exp/chamfer/groove/engrave/limit blends",
    }
    pages[("fields", "sdf.blend")] = {
        "topic": "fields", "page": "sdf.blend", "next": None,
        "callable": "sdf_blend(R,r,k) or sdf.blend(R,r,k) (smooth-union of torus(R,r) + sphere(0.8*R) with blend width k)",
        "roadmap_internal": "[roadmap/internal] general union|cut|intersect(..., geo_blend:sdf.blend(kind,...)) & chamfer/groove/engrave/limit modes",
    }
    pages[("fields", "sdf.sweep")] = {
        "topic": "fields", "page": "sdf.sweep", "next": None,
        "status": "[roadmap/internal] kernel in l3_domain/sdf; not yet exposed as script syntax",
        "contract": "Bishop Rotation-Minimizing Frame; Lipschitz certified L_sweep; exact end-caps.",
    }
    pages[("fields", "sdf.cone")] = {
        "topic": "fields", "page": "sdf.cone", "next": None,
        "callable": "sdf.cone(r0,r1,h) (analytic frustum/cone SDF via Surface Nets) or mesh cone(r,h,seg:)/loft(r0,r1,h,seg:)",
    }
    pages[("fields", "sdf.ellipsoid")] = {
        "topic": "fields", "page": "sdf.ellipsoid", "next": None,
        "callable": "ellipsoid(rx,ry,rz) or sdf.ellipsoid(rx:,ry:,rz:)",
        "contract": "Exact L=1 Euclidean distance via shifted Lagrange Newton-bisection; extracted via Surface Nets.",
    }
    pages[("fields", "sdf.helix")] = {
        "topic": "fields", "page": "sdf.helix", "next": None,
        "callable": "helix(radius,pitch,turns) or sdf.helix(radius:,pitch:,turns:) (turns is dimensionless)",
        "contract": "Exact L=1 finite helical spine via meridian projection across candidate turns + endpoints.",
    }
    pages[("fields", "sdf.trim")] = {
        "topic": "fields", "page": "sdf.trim", "next": None,
        "status": "[roadmap/internal] kernel in l3_domain/sdf; not yet exposed as script syntax",
    }
    pages[("fields", "voxel")] = {
        "topic": "fields", "page": "voxel", "next": None,
        "storage": "Unified 2-level sparse BrickTree (32^3 BrickTile -> 8^3 VoxelBrick u8 palette 1..255)",
        "io": "MagicaVoxel v150 .vox export via MCP export/out[]; [roadmap/internal] script voxel.grid/fill/erase/remap",
    }

    # 6. sculpt
    pages[("sculpt", "1")] = {
        "topic": "sculpt", "page": "1", "next": None,
        "callable_brushes": [
            "Part|sculpt(cx,cy,cz,radius,strength)",
            "Part|smooth(cx,cy,cz,radius,strength)",
            "Part|flatten(cx,cy,cz,radius,strength)",
            "Part|pinch(cx,cy,cz,radius,strength)",
        ],
        "callable_remesh": ["Part|remesh(pitch)", "Part|decimate(cell)"],
        "note": "strength is dimensionless (unscaled by active units)",
        "roadmap_internal": "[roadmap/internal] clay/crease/inflate/grab/scrape/mask brushes, adaptive_topology, multilevel_sculpt, quadriflow",
    }

    # 7. uv
    pages[("uv", "1")] = {
        "topic": "uv", "page": "1", "next": None,
        "callable": [
            "Part|uv_unwrap() (seam-safe 6-chart smart box unwrap splitting chart seams)",
            "Part|texture(\"file.texture|png\"[,slot]) (bind texture slot 0..3; slot is dimensionless)",
        ],
        "roadmap_internal": "[roadmap/internal] abf, lscm, slim, uv.seam, uv.pin, uv.pack_islands, uv.udim",
    }

    # 8. modifiers (all 85 split cleanly across 3 pages + direct records!)
    pages[("modifiers", "1")] = {
        "topic": "modifiers", "page": "1", "next": "2",
        "count": 85, "category": "generate (22)",
        "callable_script": ["array(n,dx[,dy,dz])", "bevel(w)", "cut/union/intersect(ToolExpr[,at:[...]])", "decimate(cell)", "mirror([axis:x|y|z])", "remesh(pitch)", "shell(t)", "subsurf([levels]) (1..4)"],
        "usage": "Part | op(...) or Part | mod.<name>(...) (array count & subsurf levels are dimensionless)",
        "roadmap_internal": "[roadmap/internal] metadata-only generate modifiers: build, edge_split, mask, multires, screw, skin, solidify, triangulate, volume_to_mesh, weld, wireframe, to_sdf, to_voxel, to_mesh, geometry_nodes",
    }
    pages[("modifiers", "2")] = {
        "topic": "modifiers", "page": "2", "next": "3",
        "category": "deform (22)",
        "callable_script": ["twist(factor)", "taper(factor)", "bend(angle)", "wave(factor)", "stretch(factor)", "smooth(cx,cy,cz,r,strength)", "bend_ik(tx,ty,tz)", "skin_twist(deg)", "rig.pose([frame])"],
        "note": "bend(angle) accepts deg/rad; twist/taper/wave/stretch factors and skin_twist deg are dimensionless (optional mod. prefix)",
        "roadmap_internal": "[roadmap/internal] simple_deform(mode:...), armature, cast, curve, displace, hook, laplacian_deform, laplacian_smooth, lattice, mesh_deform, shrinkwrap, corrective_smooth, surface_deform, warp, volume_displace, sdf_warp",
    }
    pages[("modifiers", "3")] = {
        "topic": "modifiers", "page": "3", "next": None,
        "category": "modify (13) + physics (13) + drawing (15)",
        "callable_script": [
            "cloth_drape(size,sph_r,steps) | Part|cloth_drape(pin_z,sph_r[,wind_x,steps])",
            "Part|rigid_sim(steps[,vx,vy,vz,dt])",
            "fluid_sim(dim[,steps,iso])",
            "Part|geo_field(\"x\"|\"y\"|\"z\"|\"normal\",amp,freq)",
            "Part|scatter(inst,count[,seed])",
            "stroke_ribbon/loop/fill/pts",
            "Part|draw_fx(kind,p0[,p1])",
            "swirl(amp[,radius])",
            "uv_unwrap()",
        ],
        "roadmap_internal": "[roadmap/internal] 85-modifier registry metadata for remaining modify/physics/gp_* stacks",
    }
    pages[("modifiers", "mod.to_sdf")] = {
        "topic": "modifiers", "page": "mod.to_sdf", "next": None,
        "status": "[roadmap/internal] internal Mesh->DistanceField kernel (callable script bridge: Part|remesh(pitch))",
    }
    pages[("modifiers", "mod.to_mesh")] = {
        "topic": "modifiers", "page": "mod.to_mesh", "next": None,
        "status": "[roadmap/internal] internal DistanceField->EditMesh kernel (callable script primitives: qef_box, torus, ellipsoid, helix, sdf_blend)",
    }

    # 9. graphs
    pages[("graphs", "1")] = {
        "topic": "graphs", "page": "1", "next": None,
        "callable_script": [
            "Part|geo_field(\"x\"|\"y\"|\"z\"|\"normal\",amp,freq) (DAG field displacement along axis or normal)",
            "Part|scatter(inst,count[,seed]) (deterministic surface instance scatter)",
        ],
        "domains": ["geo", "shader", "comp", "tex"],
        "roadmap_internal": "[roadmap/internal] arbitrary user-wired DAG graphs across shader/tex domains (Kahn DAG kernel in l3_domain/graph.asm)",
    }

    # 10. materials
    pages[("materials", "1")] = {
        "topic": "materials", "page": "1", "next": None,
        "callable": "Part|mat(preset|\"#RRGGBB\", color:(r,g,b)|\"#RRGGBB\", metallic:0..1, roughness:0..1, alpha:0..1)",
        "presets": [
            "terracotta", "clay", "steel", "brass", "copper", "gold",
            "aluminum", "aluminium", "chrome", "titanium",
            "slate", "oak", "wood", "plastic", "rubber", "ceramic",
            "red", "green", "blue", "white", "black", "gray",
        ],
        "textures": ["Part|texture(\"file.texture|png\"[,slot]) (slots 0..3)"],
        "roadmap_internal": "[roadmap/internal] principled_v2/openpbr/hair/emission shader graphs, sdf.slot/materials/paint",
    }

    # 11. render
    pages[("render", "1")] = {
        "topic": "render", "page": "1", "next": None,
        "engines": ["studio (512x512 4-view CPU PNG + SVG)", "path_trace (CPU path tracer via pathtrace.png/.exr/.hdr)"],
        "scene_controls": [
            "camera(x,y,z,tx,ty,tz[,fov_deg])",
            "light(x,y,z,r,g,b[,radius])",
            "comp(\"exposure\"|\"gamma\"|\"saturation\"|\"sharpen\"|\"blur\"|\"bright_contrast\"|\"vignette\"|\"agx\"|\"neutral\"|\"aces2\",...)",
        ],
        "views": ["four_views (default .png)", "iso", "front", "right", "top"],
        "workspaces": "per-quadrant live preview (Clay/Wire/Normals/SDF/Slice/PathTrace/UV/Graph/Timeline/Comp/Diag)",
        "roadmap_internal": "[roadmap/internal] separate AOV pass & cryptomatte exports",
    }

    # 12. animation
    pages[("animation", "1")] = {
        "topic": "animation", "page": "1", "next": None,
        "callable_script": [
            "rig.bone(parent,hx,hy,hz,tx,ty,tz) (add bone; parent=-1 root)",
            "rig.key(bone,frame,rx,ry,rz) (XYZ deg keyframe)",
            "rig.constrain(bone,\"limit_rot\"|\"copy_loc\"|\"track_to\",...)",
            "Part|rig.pose([frame]) (fcurve FK + DQ skin -> .bvh export)",
            "Part|bend_ik(tx,ty,tz) (2-bone DLS IK + DQ skin)",
            "Part|skin_twist(deg) (DQ twist)",
            "Part|anim(\"clip.glb\",time_sec) | Part|play(\"clip.glb\") | Part|attach(Parent,\"BoneName\")",
        ],
        "roadmap_internal": "[roadmap/internal] b_bones, NLA clips, shape_keys, W^X drivers",
    }

    # 13. simulation
    pages[("simulation", "1")] = {
        "topic": "simulation", "page": "1", "next": None,
        "callable_script": [
            "cloth_drape(size,sph_r,steps) (6x6 XPBD cloth slab)",
            "Part|cloth_drape(pin_z,sph_r[,wind_x,steps]) (drape mesh over sphere)",
            "Part|rigid_sim(steps[,vx,vy,vz,dt]) (SDF rigid-body sim)",
            "fluid_sim(dim[,steps,iso]) (MAC Eulerian fluid -> BrickTree -> watertight mesh)",
        ],
        "determinism": "Deterministic f64 kernels bit-exact across sysv_x64 & aapcs64.",
        "roadmap_internal": "[roadmap/internal] soft_body, particles, force_field script ops",
    }

    # 14. compositor
    pages[("compositor", "1")] = {
        "topic": "compositor", "page": "1", "next": None,
        "callable_script": [
            "comp(\"exposure\"|\"gamma\"|\"saturation\"|\"sharpen\"|\"blur\"|\"bright_contrast\"|\"vignette\",p0[,p1])",
            "comp(\"agx\"|\"neutral\"|\"aces2\"|\"filmic\"|\"srgb\") | comp(\"tone\",mode)",
        ],
        "effect": "Drives path_trace PNG tone mapping & post-process pass.",
        "roadmap_internal": "[roadmap/internal] arbitrary multi-pass compositor DAG wiring",
    }

    # 15. media
    pages[("media", "1")] = {
        "topic": "media", "page": "1", "next": None,
        "callable_script": [
            "seq.strip(start,dur,ch[,\"name\"]) (append timeline clip -> .otio OpenTimelineIO JSON export)",
        ],
        "roadmap_internal": "[roadmap/internal] camera tracking solver & audio mix script bindings",
    }

    # 16. io
    pages[("io", "1")] = {
        "topic": "io", "page": "1", "next": None,
        "callable_import": ["load(\"file.glb|obj|stl|model|model.txt|pack\")", "texture(\"file.texture|png\"[,slot])", "anim(\"clip.glb\",time_sec)", "play(\"clip.glb\")"],
        "check_and_convert": {"src": "Part=load(\"part.pack\"); ?observe(); ?lint()", "out": ["part.model", "part.glb", "part.png"]},
        "native_assets": {
            "model": "Binary; skin/UVs. load merges parts.",
            "model.txt": "Quantized single chunk; prefer .model.",
            "pack": "assets/scene.model + optional .texture slots.",
            "texture": "UV mip 0, slots 0..3. Export first or Studio fallback.",
        },
        "cli": "inspect <path> [--json]; convert <in> <out> [--loss-report] [--json]; texture, texture-batch, pack, compress/decompress (.crph)",
        "export": 'part:"A,B" selects exact names; out: [\'save("part.glb", part:"A")\']. Losses append loss: ...; inspect(query:"loss stl" or "export_loss stl").',
        "legacy_shims": ".mexb/.mex, .tex and .spk alias model binary/text, texture and pack.",
        "native_formats": [
            "model", "model.txt", "texture", "pack", "png", "svg", "qoi", "exr (HDR f16)", "hdr (Radiance RGBE)",
            "obj", "stl", "ply", "glb (Y-up PBR)", "3mf (PKZIP+OPC)",
            "step (AP214)",
            "vox (MagicaVoxel v150)",
            "blend (504.13)",
            "usda (OpenUSD)", "bvh (mocap from rig.bone/key/constrain)", "spz (Gaussian splat v2)", "otio (from seq.strip)",
        ],
        "security": "openat2 workspace jail, zlib bomb guard, WAL1 recovery.",
    }

    # 17. verify
    pages[("verify", "1")] = {
        "topic": "verify", "page": "1", "next": None,
        "callable_queries": ["?observe()", "?lint()", "?clearance(A,B)", "?section(Part,z)", "?features(Part)"],
        "observe_format": "<Name>: V= F= WT=ok|bad NM= B= g= vol= size=(dx,dy,dz) + pairwise contacts (unbounded part count)",
        "section_features": "?section(Part,z): loops/area/perim; ?features(Part): size/vol/g/sym=[x,y,z]/face-orientations",
        "roadmap_internal": "[roadmap/internal] ?sdf.audit(id) script query",
    }

    # 18. preview
    pages[("preview", "1")] = {
        "topic": "preview", "page": "1", "next": None,
        "modes": ["--preview (native Wayland/X11 multi-workspace quad + toggleable HUD)", "--preview-http <port> [--preview-token <tok>] (HTTP/1.1 + RFC 6455 WS)"],
        "png": {"spec": "preview.png", "view": "front", "size": 512, "mode": "section", "section_z": 0, "scale_ref": True},
        "options": "export or save(...): view iso/front/right/top/back/left/bottom; mode solid/wireframe/section/ortho. Default quad.",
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
        f"TOPIC_ENTRY_COUNT = {len(entries)}",
        f"TOPIC_BLOB_BYTES = {len(blob)}",
        f"MOD_REGISTRY_COUNT = {len(MODIFIERS_85)}",
        "",
        "struct TopicEntry, layout=c",
        "\tkey_hash: u64 // +0 FNV-1a 64-bit hash of '<topic>:<page>'",
        "\toff: u32 // +8 byte offset in topic_lz4_blob",
        "\tclen: u32 // +12 compressed byte length",
        "\trlen: u32 // +16 raw uncompressed byte length (<= 4096)",
        "\t_pad: u32 // +20 reserved 0",
        "end",
        "assert TopicEntry.SIZE == 24",
        "assert TopicEntry.ALIGN == 8",
        "",
        "region rodata, align=8",
        "topic_index:",
    ]
    for h, off, clen, rlen, label in entries:
        lines.append(f"\t// {label} (clen={clen}, rlen={rlen})")
        lines.append(f"\tqword 0x{h:016X}")
        lines.append(f"\tdword {off}, {clen}, {rlen}, 0")
    lines.append(f"\tassert $ - topic_index == {len(entries) * 24}")
    lines.append("")
    lines.append("\talign 8")
    lines.append("topic_lz4_blob:")
    for i in range(0, len(blob), 16):
        chunk = blob[i:i + 16]
        hexes = ", ".join(f"0x{b:02X}" for b in chunk)
        lines.append(f"\tbyte {hexes}")
    lines.append(f"\tassert $ - topic_lz4_blob == {len(blob)}")
    lines.append("")
    # Emit canonical 85-modifier hash table (16 B per entry: u64 name_hash, u16 id, u8 cat_id, u8 impl_tier, u32 _pad)
    cat_map = {"generate": 0, "deform": 1, "modify": 2, "physics": 3, "drawing": 4}
    tier_map = {"core": 1, "meta": 0}
    lines.append("\talign 8")
    lines.append("mod_registry_table:")
    for idx, (mname, cat, tier) in enumerate(MODIFIERS_85):
        mh = fnv1a_64(mname.encode("utf-8"))
        lines.append(f"\t// [{idx:2d}] {mname} ({cat}, {tier})")
        lines.append(f"\tqword 0x{mh:016X}")
        lines.append(f"\tword {idx}, {(tier_map[tier] << 8) | cat_map[cat]}")
        lines.append("\tdword 0")
    lines.append(f"\tassert $ - mod_registry_table == {len(MODIFIERS_85) * 16}")
    lines.append("end")
    lines.append("")

    with open(out_path, "w") as f:
        f.write("\n".join(lines))
    print(f"Generated {out_path}: {len(entries)} pages (19 topics), {len(blob)} B LZ4 blob, max_est_tokens={max_toks}, {len(MODIFIERS_85)} modifiers")


if __name__ == "__main__":
    generate()
