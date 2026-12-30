#!/usr/bin/env python3
"""M1 Exit-Gate End-to-End Certification Suite for `regigigas`:
- Frozen cold tools/list (2,113 B) + exact caller ID echo + silent notifications
- Full Regigigas script: units, let, _tmp, primitives, bevel, shell, CSG cut/union/intersect, on/align, mat
- All 8 M1 export formats independently validated: PNG, SVG, OBJ, STL, PLY, GLB, 3MF (ZIP+CRC32+XML), VOX
- CLI == MCP bit-identical Studio 4-view PNGs & inline base64 delivery
- Crash-safe .regigigas/intent.wal ("WAL1" records written)
- Kernel-enforced openat2 jail: rejects ../ traversal, absolute paths, AND symlink escapes!
- Strict mesh_intent rollback, stale-base CAS conflict, O(1) tx/restore & pinned revision export
"""
import base64
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import time
import xml.etree.ElementTree as ET
import zipfile
import zlib

REGI = os.path.abspath(os.environ.get("REGI_BIN", "./regigigas"))
WS = "/tmp/opencode/regigigas_e2e_ws"


def check_asset_workflows(schemas: dict) -> None:
    ws = os.path.join(WS, "assets")
    os.makedirs(ws)
    calls = []

    def call(name, args=None):
        params = {"name": name}
        if args is not None:
            params["arguments"] = args
        idx = len(calls)
        calls.append({"jsonrpc": "2.0", "id": idx, "method": "tools/call", "params": params})
        return idx

    valid = {"eval": {"src": "Leak=box(1,1,1)"}, "inspect": {}, "tx": {"action": "begin"},
             "export": {"spec": "bad.glb"}}
    errors = {}
    for name, schema in schemas.items():
        errors[call(name, [])] = "invalid argument type"
        errors[call(name, {**valid[name], "extra": 0})] = "unknown argument"
        if name != "inspect":
            errors[call(name, {})] = "missing required argument"
        for key, prop in schema["properties"].items():
            wrong = {"boolean": 1, "string": False, "array": ["bad.glb", 1], "number": "1"}[prop["type"]]
            errors[call(name, {**valid[name], key: wrong})] = "invalid argument type"
    errors[call("inspect", {"id": "Base", "query": "loss stl"})] = "mutually exclusive selectors"
    before = call("inspect")
    create = call("eval", {"src": "Base=box(1,2,3)|mat(gold); Post=box(4,5,6)|move((10,0,0)); ?observe()",
                           "out": ['save("one.stl", part:"Base")', "both.stl", "both.model"]})
    loss = call("inspect", {"query": "loss stl"})
    clean = call("inspect", {"query": "export_loss glb"})
    single = call("export", {"spec": "one.glb", "part": "Base"})
    both = call("export", {"spec": "selected.stl", "part": "Post, Base,Post"})
    missing = call("export", {"spec": "absent.stl", "part": "Bas"})
    after = call("inspect")
    previews = {}
    for mode in ("solid", "wireframe", "section", "ortho"):
        previews[mode] = call("export", {"spec": mode + ".png", "view": "bottom", "mode": mode,
                                         "size": 128.0, "section_z": -1.75, "inline": False})
    recipe = call("export", {"spec": 'save("recipe.png", mode:"section", section_z:-1.75, size:128, view:"bottom")'})
    call("export", {"spec": "zero.png", "mode": "section", "size": 128, "inline": False})
    long_parts = ",".join([f"Missing{i}" for i in range(500)] + ["Base"])
    call("eval", {"src": "?observe()", "out": [f'save("long.stl", part:"{long_parts}")']})
    scaled = call("export", {"spec": "scaled.png", "view": "bottom", "size": 128, "scale_ref": True})
    call("eval", {"src": "Third=box(1,1,1)"})
    pinned = call("export", {"spec": "old.stl", "part": "Third", "rev": "r1"})
    payload = "".join(json.dumps(c) + "\n" for c in calls)
    run = subprocess.run([REGI, "mcp"], cwd=ws, input=payload, capture_output=True, text=True, check=True)
    results = {r["id"]: r["result"] for r in map(json.loads, run.stdout.splitlines())}
    assert len(results) == len(calls)
    text = {idx: result["content"][0]["text"] for idx, result in results.items()}
    for idx, message in errors.items():
        assert results[idx].get("isError") and json.loads(text[idx]) == {
            "error": "invalid_arguments", "message": message}, (calls[idx], results[idx])
    assert "parts=0" in text[before] and "rev=r1 parts=2" in text[after], text[before]
    assert "\nloss: materials\nloss: materials, hierarchy" in text[create], text[create]
    assert text[loss] == "format=.stl lossless=false drops=[materials,hierarchy]"
    assert text[clean] == "format=.glb lossless=true drops=[]"
    assert text[single] == "exported: one.glb" and text[both].endswith("\nloss: materials, hierarchy")
    for idx in (missing, pinned):
        assert results[idx].get("isError") and json.loads(text[idx]) == {
            "error": "part_not_found", "message": "part not found in scene"}
    assert not {"absent.stl", "old.stl", "bad.glb"}.intersection(os.listdir(ws))

    def read(name):
        with open(os.path.join(ws, name), "rb") as f:
            return f.read()

    assert struct.unpack_from("<I", read("one.stl"), 80)[0] == 12
    assert read("both.stl") == read("selected.stl") and struct.unpack_from("<I", read("both.stl"), 80)[0] == 24
    images = {mode: read(mode + ".png") for mode in previews}
    assert len(set(images.values())) == 4 and read("zero.png") != images["section"]
    assert read("long.stl") == read("one.stl")
    assert all(struct.unpack_from(">II", img, 16) == (128, 128) for img in images.values())
    assert base64.b64decode(results[recipe]["content"][1]["data"]) == images["section"]
    assert base64.b64decode(results[scaled]["content"][1]["data"]) != images["solid"]

    def cli(*args):
        return json.loads(subprocess.check_output([REGI, *args, "--json"], cwd=ws))

    info = cli("inspect", "one.glb")
    assert info["format"] == "glb" and info["faces"] == 12, info
    report = cli("convert", "both.model", "converted.stl", "--loss-report")
    assert not report["lossless"] and report["loss_summary"].startswith("format=.stl lossless=false")
    assert report["bytes"] == len(read("converted.stl")) and cli("inspect", "converted.stl")["faces"] == 24


def main() -> None:
    shutil.rmtree(WS, ignore_errors=True)
    os.makedirs(WS, exist_ok=True)

    # Create a hostile symlink inside workspace pointing outside to test RESOLVE_NO_SYMLINKS!
    outside_target = "/tmp/opencode/regigigas_symlink_escape_target.stl"
    if os.path.exists(outside_target):
        os.unlink(outside_target)
    os.symlink(outside_target, f"{WS}/sym_escape.stl")

    # 1. CLI --version & spec
    v = subprocess.run([REGI, "--version"], capture_output=True, text=True, check=True)
    assert "regigigas 1.0.0" in v.stdout
    sp = subprocess.run([REGI, "spec"], capture_output=True, text=True, check=True)
    assert "Regigigas script:" in sp.stdout

    # 2. CLI eval + 512x512 4-view Studio PNG (beveled + CSG-cut bracket + post on top!)
    script_bracket = (
        "units mm; let w=40mm; _hole=box(14mm,14mm,30mm); "
        "Base=box(w,30mm,16mm)|bevel(3mm)|cut(_hole)|mat(steel); "
        "Post=cyl(8mm,18mm)|on(Base)|move((12mm,0mm,0mm))|mat(terracotta); "
        "?observe(); ?lint(); ?clearance(Post,Base)"
    )
    t0 = time.perf_counter()
    r = subprocess.run(
        [REGI, "eval", script_bracket, "--out", "cli_quad.png"],
        cwd=WS,
        capture_output=True,
        text=True,
        check=True,
    )
    cli_ms = (time.perf_counter() - t0) * 1000.0
    assert "rev=r1 parts=2" in r.stdout and "WT=ok" in r.stdout and "lint: OK" in r.stdout, r.stdout
    png_bytes = open(f"{WS}/cli_quad.png", "rb").read()
    assert png_bytes[:8] == b"\x89PNG\r\n\x1a\n" and len(png_bytes) > 1000
    assert os.path.exists(f"{WS}/.regigigas/intent.wal")
    assert open(f"{WS}/.regigigas/intent.wal", "rb").read(4) == b"WAL1"

    # 3. Full stateful JSON-RPC 2.0 MCP session over stdio!
    reqs = [
        {"jsonrpc": "2.0", "id": "init-42", "method": "initialize", "params": {}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 0, "method": "tools/list"},
        {"jsonrpc": "2.0", "id": 1, "method": "ping"},
        {
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": {"name": "inspect", "arguments": {"topic": "root"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 3,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": script_bracket,
                    "out": [
                        "mcp_quad.png",
                        "model.svg",
                        "model.obj",
                        "model.stl",
                        "model.ply",
                        "model.glb",
                        "model.3mf",
                        "model.vox",
                    ],
                },
            },
        },
        {
            "jsonrpc": "2.0",
            "id": 4,
            "method": "tools/call",
            "params": {"name": "inspect", "arguments": {"id": "Base"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 5,
            "method": "tools/call",
            "params": {"name": "inspect", "arguments": {"since": "r0"}},
        },
        # Failing strict solid check on open plane()
        {
            "jsonrpc": "2.0",
            "id": 6,
            "method": "tools/call",
            "params": {"name": "eval", "arguments": {"src": "Bad=plane(10mm,10mm)"}},
        },
        # Stale-base CAS conflict (base="r0" while head is r1)
        {
            "jsonrpc": "2.0",
            "id": 7,
            "method": "tools/call",
            "params": {"name": "eval", "arguments": {"src": "X=box(5mm,5mm,5mm)", "base": "r0"}},
        },
        # Jail test 1: ../ traversal
        {
            "jsonrpc": "2.0",
            "id": 8,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {"src": "Case=box(30mm,24mm,14mm)|shell(2mm)|move((45mm,0mm,0mm))|mat(clay)", "out": ["../escape.stl"]},
            },
        },
        # Jail test 2: absolute path
        {
            "jsonrpc": "2.0",
            "id": 9,
            "method": "tools/call",
            "params": {"name": "export", "arguments": {"spec": "/tmp/opencode/abs_escape.stl"}},
        },
        # Jail test 3: symlink escape inside workspace!
        {
            "jsonrpc": "2.0",
            "id": 10,
            "method": "tools/call",
            "params": {"name": "export", "arguments": {"spec": "sym_escape.stl"}},
        },
        # Explicit transaction: begin -> staged eval -> commit -> restore r1 -> pinned export -> cancel unavailable
        {
            "jsonrpc": "2.0",
            "id": 11,
            "method": "tools/call",
            "params": {"name": "tx", "arguments": {"action": "begin"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 12,
            "method": "tools/call",
            "params": {"name": "eval", "arguments": {"tx": "tx1", "src": "Pin=cone(5mm,12mm)|on(Post)|mat(blue)"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 13,
            "method": "tools/call",
            "params": {"name": "tx", "arguments": {"action": "commit", "tx": "tx1"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 14,
            "method": "tools/call",
            "params": {"name": "tx", "arguments": {"action": "restore", "rev": "r1"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 15,
            "method": "tools/call",
            "params": {"name": "export", "arguments": {"spec": "pinned_r1.glb", "rev": "r1"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 16,
            "method": "tools/call",
            "params": {"name": "tx", "arguments": {"action": "cancel", "job": "j1"}},
        },
    ]

    payload = "".join(json.dumps(x) + "\n" for x in reqs)
    proc = subprocess.run([REGI, "mcp"], cwd=WS, input=payload, capture_output=True, text=True, check=True)
    lines = proc.stdout.splitlines(keepends=True)
    assert len(lines) == 18, f"expected 18 responses, got {len(lines)}"

    # Exact ID echo + silent notification + frozen 2,113-byte tools/list + version 1.0.0
    init_resp = json.loads(lines[0])
    assert init_resp["id"] == "init-42"
    assert init_resp["result"]["serverInfo"]["version"] == "1.0.0", init_resp
    assert len(lines[1].encode()) == 2113, f"tools/list len={len(lines[1])}"
    listing = json.loads(lines[1])
    assert listing["id"] == 0
    schemas = {t["name"]: t["inputSchema"] for t in listing["result"]["tools"]}
    assert all(not schema["additionalProperties"] for schema in schemas.values())
    assert {k: v["type"] for k, v in schemas["export"]["properties"].items()} == {
        "spec": "string", "rev": "string", "inline": "boolean", "part": "string",
        "mode": "string", "view": "string", "size": "number", "section_z": "number", "scale_ref": "boolean",
    }
    check_asset_workflows(schemas)
    assert json.loads(lines[2])["id"] == 1 and json.loads(lines[2])["result"] == {}
    root_doc = json.loads(json.loads(lines[3])["result"]["content"][0]["text"])
    assert root_doc["topic"] == "root" and len(root_doc["topics"]) == 18 and "fields" in root_doc["topics"]

    # Validate eval + inline base64 PNG + ALL 8 export formats!
    r_eval = json.loads(lines[4])
    assert not r_eval["result"].get("isError"), r_eval
    content = r_eval["result"]["content"]
    assert len(content) == 2 and content[1]["type"] == "image" and content[1]["mimeType"] == "image/png"
    decoded_png = base64.b64decode(content[1]["data"])
    assert decoded_png == open(f"{WS}/mcp_quad.png", "rb").read()
    assert decoded_png == png_bytes, "CLI and MCP Studio PNGs must be bit-for-bit identical"

    # Verify exact topology + volume invariants and cross-format consistency across OBJ/STL/PLY/3MF/SVG/inspect
    eval_txt = content[0]["text"]
    assert "Base:" in eval_txt and "WT=ok NM=0 B=0 g=1" in eval_txt, eval_txt
    assert "Post:" in eval_txt and "WT=ok NM=0 B=0 g=0" in eval_txt, eval_txt
    m_base = re.search(r"Base: V=(\d+) F=(\d+) WT=ok NM=0 B=0 g=1 vol=([0-9eE.+\-]+)", eval_txt)
    m_post = re.search(r"Post: V=(\d+) F=(\d+) WT=ok NM=0 B=0 g=0 vol=([0-9eE.+\-]+)", eval_txt)
    assert m_base and m_post, eval_txt
    base_v, base_f, base_vol = int(m_base.group(1)), int(m_base.group(2)), float(m_base.group(3))
    post_v, post_f = int(m_post.group(1)), int(m_post.group(2))
    assert abs(base_vol - 1.466e-5) < 1e-8, f"unexpected Base vol={base_vol}"
    tot_v, tot_f = base_v + post_v, base_f + post_f

    assert sum(1 for l in open(f"{WS}/model.obj").read().splitlines() if l.startswith("v ")) == tot_v
    assert sum(1 for l in open(f"{WS}/model.obj").read().splitlines() if l.startswith("f ")) == tot_f
    assert os.path.getsize(f"{WS}/model.stl") == 84 + tot_f * 50
    ply = open(f"{WS}/model.ply").read().splitlines()
    assert ply[0] == "ply" and f"element vertex {tot_v}" in ply and f"element face {tot_f}" in ply
    glb = open(f"{WS}/model.glb", "rb").read()
    assert struct.unpack_from("<III", glb, 0) == (0x46546C67, 2, len(glb))
    with zipfile.ZipFile(f"{WS}/model.3mf", "r") as zf:
        assert zf.testzip() is None
        assert set(zf.namelist()) == {"[Content_Types].xml", "_rels/.rels", "3D/3dmodel.model"}
        mroot = ET.fromstring(zf.read("3D/3dmodel.model"))
        assert len(mroot.findall(".//{http://schemas.microsoft.com/3dmanufacturing/core/2015/02}triangle")) == tot_f
    svg_txt = open(f"{WS}/model.svg").read()
    sroot = ET.fromstring(svg_txt)
    assert sroot.attrib.get("width") == "1200" and sroot.attrib.get("height") == "900"
    assert len(sroot.findall(".//{http://www.w3.org/2000/svg}line")) > 40
    assert "REGIGIGAS BLUEPRINT" in svg_txt and "WATERTIGHT" in svg_txt
    vox = open(f"{WS}/model.vox", "rb").read()
    assert vox[:4] == b"VOX " and struct.unpack_from("<I", vox, 4)[0] == 150

    # inspect id (rich V/F/WT/NM/B/g/vol/size) + since (real +Name diff)
    id_txt = json.loads(lines[5])["result"]["content"][0]["text"]
    assert f"record: Base V={base_v} F={base_f} WT=1" in id_txt, id_txt
    assert "NM=0 B=0 g=1" in id_txt and "vol=" in id_txt and "size=(" in id_txt, id_txt
    since_txt = json.loads(lines[6])["result"]["content"][0]["text"]
    assert "delta since r0 -> head r1 records=2" in since_txt, since_txt
    assert "+Base" in since_txt and "+Post" in since_txt, since_txt

    # strict solid error + stale-base CAS conflict
    assert json.loads(lines[7])["result"]["isError"] is True and "mesh_intent" in json.loads(lines[7])["result"]["content"][0]["text"]
    assert json.loads(lines[8])["result"]["isError"] is True and "conflict" in json.loads(lines[8])["result"]["content"][0]["text"]

    # All 3 openat2 jail escapes REJECTED!
    assert json.loads(lines[9])["result"]["isError"] is True and not os.path.exists("/tmp/opencode/escape.stl")
    assert json.loads(lines[10])["result"]["isError"] is True and not os.path.exists("/tmp/opencode/abs_escape.stl")
    assert json.loads(lines[11])["result"]["isError"] is True and not os.path.exists(outside_target)

    # tx begin -> staged eval -> commit -> restore r1 -> pinned export -> cancel unavailable
    assert '"tx":"tx1"' in json.loads(lines[12])["result"]["content"][0]["text"]
    assert not json.loads(lines[13])["result"].get("isError")
    assert '"rev":"r3","records":4' in json.loads(lines[14])["result"]["content"][0]["text"]
    assert '"restored_to":"r1","rev":"r4"' in json.loads(lines[15])["result"]["content"][0]["text"]
    assert "exported: pinned_r1.glb" in json.loads(lines[16])["result"]["content"][0]["text"]
    assert open(f"{WS}/pinned_r1.glb", "rb").read() == glb
    assert json.loads(lines[17])["result"]["isError"] is True and "unavailable" in json.loads(lines[17])["result"]["content"][0]["text"]

    # 2b. M5 CLI E2E: qef_box + remesh + sculpt + smooth + decimate + uv_unwrap -> WT=ok!
    script_m5 = (
        "units m; "
        "Pedestal = qef_box(2.0m, 2.0m, 0.5m) | mat(slate) | uv_unwrap(); "
        "Orb = sphere(r:0.8m) | move((0m, 0m, 1.0m)) | remesh(0.25m) | "
        "sculpt(0.8m, 0m, 1.0m, 0.6m, 0.25m) | smooth(0m, 0m, 1.0m, 1.5m, 0.25m) | uv_unwrap() | mat(copper); "
        "Gem = sphere(r:0.4m) | move((1.2m, 0m, 0.5m)) | decimate(0.30m) | mat(gold); "
        "?observe()"
    )
    rm5 = subprocess.run(
        [REGI, "eval", script_m5, "--out", "cli_m5_fast_gi.png"],
        cwd=WS,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "rev=r1 parts=3" in rm5.stdout and rm5.stdout.count("WT=ok NM=0 B=0") == 3, rm5.stdout
    m5_png = open(f"{WS}/cli_m5_fast_gi.png", "rb").read()
    assert m5_png[:8] == b"\x89PNG\r\n\x1a\n" and len(m5_png) > 1000

    # 2c. M6 CLI E2E: bend_ik + skin_twist (DLS IK + Dual-Quaternion Skinning -> WT=ok!)
    script_m6 = (
        "units m; "
        "Base = qef_box(2.4m, 2.4m, 0.35m) | mat(slate); "
        "Arm = cyl(r:0.28m, h:2.6m) | subsurf() | move((0m, 0m, 1.48m)) | bend_ik(1.1m, 0.3m, 2.1m) | mat(copper); "
        "Twisted = cyl(r:0.26m, h:1.8m) | subsurf() | move((-0.85m, 0m, 1.08m)) | skin_twist(140deg) | mat(gold); "
        "?observe()"
    )
    rm6 = subprocess.run(
        [REGI, "eval", script_m6, "--out", "cli_m6_fast_gi.png"],
        cwd=WS,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "rev=r1 parts=3" in rm6.stdout and rm6.stdout.count("WT=ok NM=0 B=0") == 3, rm6.stdout
    m6_png = open(f"{WS}/cli_m6_fast_gi.png", "rb").read()
    assert m6_png[:8] == b"\x89PNG\r\n\x1a\n" and len(m6_png) > 1000

    # 2d. M7 CLI E2E: XPBD cloth_drape + Grease Pencil v3 stroke_ribbon & stroke_loop -> WT=ok!
    script_m7 = (
        "units m; "
        "Core = sphere(r:0.65m) | move((0m, 0m, 0.7m)) | mat(copper); "
        "Cloth = cloth_drape(1.9m, 0.68m, 22) | move((0m, 0m, 0.7m)) | mat(terracotta); "
        "Ribbon = stroke_ribbon(2.6m, 0.25m, 0.12m) | move((0m, -1.2m, 1.0m)) | mat(gold); "
        "Halo = stroke_loop(0.95m, 0.08m, 0.14m) | move((0m, 0m, 1.85m)) | mat(brass); "
        "?observe()"
    )
    rm7 = subprocess.run(
        [REGI, "eval", script_m7, "--out", "cli_m7_fast_gi.png"],
        cwd=WS,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "rev=r1 parts=4" in rm7.stdout and rm7.stdout.count("WT=ok NM=0 B=0") == 4, rm7.stdout
    m7_png = open(f"{WS}/cli_m7_fast_gi.png", "rb").read()
    assert m7_png[:8] == b"\x89PNG\r\n\x1a\n" and len(m7_png) > 1000

    # 2e. M8 End-to-End Job Recipe: 3D/SDF Render -> 87-Node Compositor -> 128-Ch Sequence + OTIO JSON!
    rm8 = subprocess.run(
        [REGI, "eval", script_m7, "--out", "cli_m8_comp.png"],
        cwd=WS,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "rev=r1 parts=4" in rm8.stdout, rm8.stdout
    m8_png = open(f"{WS}/cli_m8_comp.png", "rb").read()
    assert m8_png[:8] == b"\x89PNG\r\n\x1a\n" and len(m8_png) > 1000 and m8_png != m7_png

    rm8_otio = subprocess.run(
        [REGI, "eval", script_m7, "--out", "cli_m8_timeline.otio"],
        cwd=WS,
        capture_output=True,
        text=True,
        check=True,
    )
    otio_doc = json.loads(open(f"{WS}/cli_m8_timeline.otio").read())
    assert otio_doc["OTIO_SCHEMA"] == "Timeline.1"
    assert len(otio_doc["tracks"]["children"][0]["children"]) == 2

    # 2f. M9 Full Production Interchange: .blend 504.13, .usda, .exr, .qoi, .hdr (all 14 formats!)
    for fname in ("cli_m9.blend", "cli_m9.usda", "cli_m9.exr", "cli_m9.qoi", "cli_m9.hdr"):
        subprocess.run([REGI, "eval", script_bracket, "--out", fname], cwd=WS, capture_output=True, text=True, check=True)
    bdata = open(f"{WS}/cli_m9.blend", "rb").read()
    assert bdata[:17] == b"BLENDER17-01v0504" and b"SDNA" in bdata and b"ENDB" in bdata
    udata = open(f"{WS}/cli_m9.usda").read()
    assert udata.startswith("#usda 1.0") and 'def Mesh "Part_0"' in udata and 'def Mesh "Part_1"' in udata
    edata = open(f"{WS}/cli_m9.exr", "rb").read()
    assert edata[:4] == b"\x76\x2f\x31\x01" and len(edata) > 2_000_000
    qdata = open(f"{WS}/cli_m9.qoi", "rb").read()
    assert qdata[:4] == b"qoif" and struct.unpack_from(">II", qdata, 4) == (512, 512) and qdata[-8:] == b"\x00\x00\x00\x00\x00\x00\x00\x01"
    hdata = open(f"{WS}/cli_m9.hdr", "rb").read()
    assert hdata.startswith(b"#?RADIANCE\n") and b"-Y 512 +X 512\n" in hdata and len(hdata) > 1_000_000

    # 4. Milestone 1D: Protocol hardening, multi-PNG inline, atomic nested publish, sync staleness, auto-lint, --log & CLI upgrades
    ws1d = f"{WS}/m1d"
    os.makedirs(ws1d, exist_ok=True)
    log_path = f"{ws1d}/session.jsonl"
    reqs_1d = [
        # 0: Unknown MCP tool MUST return isError:true and NOT run export!
        {"jsonrpc": "2.0", "id": 100, "method": "tools/call", "params": {"name": "bogus_tool", "arguments": {"spec": "must_not_exist.glb"}}},
        # 1: Initial eval + TWO inline PNGs in out[]
        {
            "jsonrpc": "2.0",
            "id": 101,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": "units mm; Block=box(20mm,16mm,10mm)|mat(steel); ?observe()",
                    "out": ["a.png", "b_iso.png"],
                },
            },
        },
        # 2: Invalid rev:"r999" on inspect -> isError:true
        {"jsonrpc": "2.0", "id": 102, "method": "tools/call", "params": {"name": "inspect", "arguments": {"id": "Block", "rev": "r999"}}},
        # 3: Invalid rev:"r999" on export -> isError:true
        {"jsonrpc": "2.0", "id": 103, "method": "tools/call", "params": {"name": "export", "arguments": {"spec": "bad.glb", "rev": "r999"}}},
        # 4: path_trace (underscore!) export works!
        {"jsonrpc": "2.0", "id": 104, "method": "tools/call", "params": {"name": "export", "arguments": {"spec": "out_path_trace.png"}}},
        # 5: view + size options (256x256 back view!)
        {"jsonrpc": "2.0", "id": 105, "method": "tools/call", "params": {"name": "export", "arguments": {"spec": "back_256.png", "view": "back", "size": 256}}},
        # 6: Nested subdir atomic WAL publish!
        {"jsonrpc": "2.0", "id": 106, "method": "tools/call", "params": {"name": "export", "arguments": {"spec": "out/sub/nested.glb"}}},
        # 7: Mutate post-render -> sync: staleness MUST appear!
        {"jsonrpc": "2.0", "id": 107, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "Block=box(24mm,16mm,10mm)|mat(copper); Cap=box(10mm,10mm,6mm)|move((35mm,0mm,0mm))|mat(gold);"}}},
        # 8: inspect(since:"r1") -> lists ~Block (modified) and +Cap (added)!
        {"jsonrpc": "2.0", "id": 108, "method": "tools/call", "params": {"name": "inspect", "arguments": {"since": "r1"}}},
        # 9: Re-render via eval(out:[...]) -> sync: staleness MUST clear!
        {"jsonrpc": "2.0", "id": 109, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "?observe()", "out": ["fresh.png"]}}},
        # 10: Overlapping parts -> auto-lint warning MUST appear!
        {"jsonrpc": "2.0", "id": 110, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "Overlap=box(20mm,20mm,20mm)|move((5mm,0mm,0mm))|mat(red);"}}},
        # 11: Validate tx ID mismatch even when tx1 is open!
        {"jsonrpc": "2.0", "id": 111, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "begin"}}},
        {"jsonrpc": "2.0", "id": 112, "method": "tools/call", "params": {"name": "eval", "arguments": {"tx": "tx999", "src": "Z=box(5mm,5mm,5mm);"}}},
        {"jsonrpc": "2.0", "id": 113, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "abort", "tx": "tx1"}}},
    ]
    payload_1d = "".join(json.dumps(x) + "\n" for x in reqs_1d)
    # Append an oversized >1 MiB frame followed by a normal ping to test clean -32600 drain + recovery!
    payload_1d += '{"jsonrpc":"2.0","id":114,"method":"ping","pad":"' + ("A" * 1_100_000) + '"}\n'
    payload_1d += '{"jsonrpc":"2.0","id":115,"method":"ping"}\n'

    p1d = subprocess.run([REGI, "mcp", "--log", log_path], cwd=ws1d, input=payload_1d, capture_output=True, text=True, check=True)
    l1d = [json.loads(ln) for ln in p1d.stdout.splitlines()]
    assert len(l1d) == 16, f"expected 16 responses, got {len(l1d)}"

    # Unknown tool rejected
    assert l1d[0]["result"]["isError"] is True
    assert "unknown tool" in l1d[0]["result"]["content"][0]["text"]
    assert not os.path.exists(f"{ws1d}/must_not_exist.glb")

    # 2 inline PNGs in out:["a.png", "b_iso.png"]
    assert not l1d[1]["result"].get("isError"), l1d[1]
    c_multi = l1d[1]["result"]["content"]
    assert len(c_multi) == 3, f"expected 1 text + 2 images, got {len(c_multi)}"
    assert c_multi[1]["type"] == "image" and c_multi[2]["type"] == "image"
    assert base64.b64decode(c_multi[1]["data"]) == open(f"{ws1d}/a.png", "rb").read()
    assert base64.b64decode(c_multi[2]["data"]) == open(f"{ws1d}/b_iso.png", "rb").read()
    assert "lint:" not in c_multi[0]["text"] and "sync:" not in c_multi[0]["text"]

    # Invalid rev:"r999" rejected on inspect & export
    assert l1d[2]["result"]["isError"] is True and "invalid_rev" in l1d[2]["result"]["content"][0]["text"]
    assert l1d[3]["result"]["isError"] is True and "invalid_rev" in l1d[3]["result"]["content"][0]["text"]
    assert not os.path.exists(f"{ws1d}/bad.glb")

    # path_trace PNG + view:back + size:256 + nested subdir atomic GLB
    assert not l1d[4]["result"].get("isError"), l1d[4]
    pt_png = open(f"{ws1d}/out_path_trace.png", "rb").read()
    assert pt_png[:8] == b"\x89PNG\r\n\x1a\n" and len(pt_png) > 1000
    assert not l1d[5]["result"].get("isError"), l1d[5]
    b256 = open(f"{ws1d}/back_256.png", "rb").read()
    assert b256[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack_from(">II", b256, 16) == (256, 256)
    assert not l1d[6]["result"].get("isError"), l1d[6]
    nglb = open(f"{ws1d}/out/sub/nested.glb", "rb").read()
    assert struct.unpack_from("<III", nglb, 0) == (0x46546C67, 2, len(nglb))

    # sync: staleness appears after mutating post-render
    t_stale = l1d[7]["result"]["content"][0]["text"]
    assert "sync: rev=r2" in t_stale and "render=r1(stale)" in t_stale and "export=r1(stale)" in t_stale, t_stale

    # inspect(since:"r1") lists real ~Block and +Cap diffs
    t_diff = l1d[8]["result"]["content"][0]["text"]
    assert "~Block" in t_diff and "+Cap" in t_diff, t_diff

    # Re-rendering clears render staleness (only export=r1(stale) remains until re-exported; test fresh render)
    t_fresh = l1d[9]["result"]["content"][0]["text"]
    assert "render=" not in t_fresh, t_fresh

    # Overlapping parts trigger auto-lint warning
    t_ov = l1d[10]["result"]["content"][0]["text"]
    assert "lint:" in t_ov and "overlapping" in t_ov, t_ov

    # Invalid tx:"tx999" rejected even while tx1 is open
    assert not l1d[11]["result"].get("isError")
    assert l1d[12]["result"]["isError"] is True and "invalid_tx" in l1d[12]["result"]["content"][0]["text"]
    assert not l1d[13]["result"].get("isError")

    # Oversized >1 MiB frame -> -32600 + clean recovery on id:115 ping
    assert l1d[14]["error"]["code"] == -32600, l1d[14]
    assert l1d[15]["id"] == 115 and l1d[15]["result"] == {}, l1d[15]

    # Opt-in JSONL telemetry log
    log_entries = [json.loads(ln) for ln in open(log_path).read().splitlines()]
    assert len(log_entries) == 14
    assert log_entries[0]["tool"] == "bogus_tool" and log_entries[0]["ok"] is False
    assert log_entries[1]["tool"] == "eval" and log_entries[1]["ok"] is True and log_entries[1]["rev"] == 1

    # 5. CLI Upgrades: --help / -h, stderr errors, eval -, eval <file.regi> with repeatable --out, spec --topic, lint
    h1 = subprocess.run([REGI, "--help"], capture_output=True, text=True, check=True)
    assert "Usage: regigigas" in h1.stdout and h1.stderr == ""
    h2 = subprocess.run([REGI, "-h"], capture_output=True, text=True, check=True)
    assert "Usage: regigigas" in h2.stdout
    bad_cmd = subprocess.run([REGI, "unknown_subcmd"], capture_output=True, text=True)
    assert bad_cmd.returncode == 1 and bad_cmd.stdout == "" and "Usage:" in bad_cmd.stderr

    r_stdin = subprocess.run(
        [REGI, "eval", "-"],
        cwd=ws1d,
        input="units mm; StdinBox=box(12mm,12mm,12mm); ?observe()",
        capture_output=True,
        text=True,
        check=True,
    )
    assert "StdinBox:" in r_stdin.stdout and "WT=ok" in r_stdin.stdout

    regi_file = f"{ws1d}/part.regi"
    open(regi_file, "w").write("units mm; FileBox=box(15mm,10mm,8mm); ?observe()\n")
    r_file = subprocess.run(
        [REGI, "eval", regi_file, "--out", "multi_a.obj", "--out", "multi_b.stl"],
        cwd=ws1d,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "FileBox:" in r_file.stdout
    assert os.path.getsize(f"{ws1d}/multi_a.obj") > 100
    assert os.path.getsize(f"{ws1d}/multi_b.stl") > 84

    r_spec = subprocess.run([REGI, "spec", "--topic", "mesh"], capture_output=True, text=True, check=True)
    spec_doc = json.loads(r_spec.stdout)
    assert spec_doc["topic"] == "mesh"

    r_lint_ok = subprocess.run(
        [REGI, "lint", "units mm; Clean=box(10mm,10mm,10mm);"],
        cwd=ws1d,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "lint: OK" in r_lint_ok.stdout

    r_lint_bad = subprocess.run(
        [REGI, "lint", "units mm; A=box(20mm,20mm,20mm); B=box(20mm,20mm,20mm)|move((5mm,0mm,0mm));"],
        cwd=ws1d,
        capture_output=True,
        text=True,
    )
    assert r_lint_bad.returncode == 1 and "overlapping" in r_lint_bad.stdout

    # 6. Wave 4C: Malformed base: CAS rejection, unknown tx action, native .step/.stp AP214 & true linear HDR f32 .exr/.hdr
    ws4c = f"{WS}/w4c"
    os.makedirs(ws4c, exist_ok=True)

    # 6a. CLI --out cli_model.step produces valid ISO 10303-21 AP214
    r_step_cli = subprocess.run(
        [REGI, "eval", script_bracket, "--out", "cli_model.step", "--out", "cli_model.stp"],
        cwd=ws4c,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "rev=r1 parts=2" in r_step_cli.stdout, r_step_cli.stdout
    for sname in ("cli_model.step", "cli_model.stp"):
        stxt = open(f"{ws4c}/{sname}", "r", encoding="ascii").read()
        for tok in ("ISO-10303-21;", "MANIFOLD_SOLID_BREP", "CLOSED_SHELL", "COLOUR_RGB", "END-ISO-10303-21;"):
            assert tok in stxt, f"missing {tok} in {sname}"

    # 6b. MCP session: malformed base:, unknown tx action, out:["model.step", "pathtrace.exr", "pathtrace.hdr"]
    reqs_4c = [
        {
            "jsonrpc": "2.0",
            "id": 200,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": "units mm; Block=box(20mm,16mm,10mm)|mat(white); ?observe()",
                    "out": ["model.step", "pathtrace.exr", "pathtrace.hdr"],
                },
            },
        },
        # Malformed base: strings MUST return isError:true and NEVER fall through to ANY_BASE!
        {"jsonrpc": "2.0", "id": 201, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "Leak1=box(5mm,5mm,5mm);", "base": "bogus"}}},
        {"jsonrpc": "2.0", "id": 202, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "Leak2=box(5mm,5mm,5mm);", "base": "r-1"}}},
        {"jsonrpc": "2.0", "id": 203, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "Leak3=box(5mm,5mm,5mm);", "base": "r2junk"}}},
        {"jsonrpc": "2.0", "id": 204, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "Leak4=box(5mm,5mm,5mm);", "base": "r"}}},
        {"jsonrpc": "2.0", "id": 205, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "Leak5=box(5mm,5mm,5mm);", "base": ""}}},
        # Verify none of the malformed-base calls mutated head (still rev=r1, parts=1!)
        {"jsonrpc": "2.0", "id": 206, "method": "tools/call", "params": {"name": "inspect", "arguments": {"since": "r0"}}},
        # Unknown tx action MUST return isError:true with "unknown tx action" and NOT mention "cancel"!
        {"jsonrpc": "2.0", "id": 207, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "bogus_action"}}},
    ]
    p4c = subprocess.run(
        [REGI, "mcp"],
        cwd=ws4c,
        input="".join(json.dumps(x) + "\n" for x in reqs_4c),
        capture_output=True,
        text=True,
        check=True,
    )
    l4c = [json.loads(ln) for ln in p4c.stdout.splitlines()]
    assert len(l4c) == 8, f"expected 8 responses, got {len(l4c)}"
    assert not l4c[0]["result"].get("isError"), l4c[0]

    # Validate MCP .step export
    mcp_step = open(f"{ws4c}/model.step", "r", encoding="ascii").read()
    for tok in ("ISO-10303-21;", "MANIFOLD_SOLID_BREP", "CLOSED_SHELL", "COLOUR_RGB", "END-ISO-10303-21;"):
        assert tok in mcp_step, f"missing {tok} in MCP model.step"

    # Validate true HDR path-traced OpenEXR 2.0 (.exr) & Radiance RGBE (.hdr)
    pt_exr = open(f"{ws4c}/pathtrace.exr", "rb").read()
    assert pt_exr[:4] == b"\x76\x2f\x31\x01" and len(pt_exr) > 100_000, f"bad pathtrace.exr len={len(pt_exr)}"
    # Parse OpenEXR 2.0 header + scanline data to confirm true HDR linear f16 radiance (> 1.0)
    off = 8
    while pt_exr[off] != 0:
        off = pt_exr.index(0, off) + 1  # attribute name
        off = pt_exr.index(0, off) + 1  # attribute type
        attr_sz = struct.unpack_from("<I", pt_exr, off)[0]
        off += 4 + attr_sz
    off += 1  # terminating empty attribute name
    first_off = struct.unpack_from("<Q", pt_exr, off)[0]
    peak_exr = 0.0
    pos = first_off
    for _ in range(128):
        _y, plen = struct.unpack_from("<ii", pt_exr, pos)
        pos += 8
        # Planar A, B, G, R (each 128 f16 half-floats = 256 bytes); skip A (first 256 bytes)
        vals = struct.unpack_from(f"<{128 * 3}e", pt_exr, pos + 256)
        row_max = max(vals)
        if row_max > peak_exr:
            peak_exr = row_max
        pos += plen
    assert peak_exr > 1.0, f"expected true HDR linear radiance > 1.0 in pathtrace.exr, got {peak_exr}"

    pt_hdr = open(f"{ws4c}/pathtrace.hdr", "rb").read()
    assert pt_hdr.startswith(b"#?RADIANCE\n") and b"-Y 128 +X 128\n" in pt_hdr, "bad pathtrace.hdr header"

    # Malformed base: strings all rejected with invalid_rev and ZERO state mutation
    for idx in range(1, 6):
        assert l4c[idx]["result"]["isError"] is True, f"malformed base #{idx} bypassed CAS: {l4c[idx]}"
        assert "invalid_rev" in l4c[idx]["result"]["content"][0]["text"], l4c[idx]
    since_4c = l4c[6]["result"]["content"][0]["text"]
    assert "head r1 records=1" in since_4c and "Leak" not in since_4c, since_4c

    # Unknown tx action rejected with "unknown tx action" and NOT "cancel"
    assert l4c[7]["result"]["isError"] is True, l4c[7]
    bad_act_txt = l4c[7]["result"]["content"][0]["text"]
    assert "unknown tx action" in bad_act_txt and "cancel" not in bad_act_txt.lower(), bad_act_txt

    # 7. Wave 4 integration: staged-tx savepoint UAF regression, tx abort session restore,
    #    del(), load(.obj/.stl), batch at:[...], ?section(), ?features()
    ws4i = "/tmp/opencode/regigigas_e2e_w4i"
    shutil.rmtree(ws4i, ignore_errors=True)
    os.makedirs(ws4i, exist_ok=True)
    reqs_4i = [
        # Repro #1 (staged tx savepoint rollback + 6 commits + pinned r1 export — formerly SIGSEGV!)
        {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "begin"}}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "eval", "arguments": {"tx": "tx1", "src": "units mm; A=box(10mm,10mm,10mm)"}}},
        {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "eval", "arguments": {"tx": "tx1", "src": "B=box(20mm,20mm,20mm); Bad=plane(10mm,10mm)"}}},
        {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "commit", "tx": "tx1"}}},
        {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "C=box(30mm,30mm,30mm)"}}},
        {"jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "D=box(40mm,40mm,40mm)"}}},
        {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "E=box(50mm,50mm,50mm)"}}},
        {"jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "F=box(60mm,60mm,60mm)"}}},
        {"jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": {"name": "export", "arguments": {"spec": "r1.obj", "rev": "r1"}}},
        {"jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": {"name": "export", "arguments": {"spec": "r1.stl", "rev": "r1"}}},
        # Repro #7 (tx abort must restore units & let vars)
        {"jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "units mm; let w=20; Keep=box(w,10,10); ?observe()"}}},
        {"jsonrpc": "2.0", "id": 12, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "begin"}}},
        {"jsonrpc": "2.0", "id": 13, "method": "tools/call", "params": {"name": "eval", "arguments": {"tx": "tx1", "src": "units m; let w=500; let leaked=42; Tmp=box(1,1,1)"}}},
        {"jsonrpc": "2.0", "id": 14, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "abort", "tx": "tx1"}}},
        {"jsonrpc": "2.0", "id": 15, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "After=box(w,10,10); ?observe()"}}},
        {"jsonrpc": "2.0", "id": 16, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "BadLeak=box(leaked,10,10)"}}},
        # Wave 4B end-to-end: load(.obj & .stl), del(), batch at:[...], ?section(), ?features()
        {"jsonrpc": "2.0", "id": 17, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "units mm; ImpObj=load(\"r1.obj\"); ImpStl=load(\"r1.stl\"); del(F); _p=cyl(2mm,20mm); Plate=box(40mm,20mm,6mm)|cut(_p, at:[(-10mm,0,0),(10mm,0,0)]); ?section(Plate, 0); ?features(Plate); ?observe()"}}},
    ]
    p4i = subprocess.run(
        [REGI, "mcp"], cwd=ws4i, input="".join(json.dumps(x) + "\n" for x in reqs_4i), capture_output=True, text=True, check=True
    )
    l4i = [json.loads(l) for l in p4i.stdout.splitlines()]
    assert len(l4i) == len(reqs_4i), len(l4i)
    assert l4i[2]["result"]["isError"] is True, l4i[2]
    assert not l4i[3]["result"].get("isError"), l4i[3]
    assert not l4i[8]["result"].get("isError") and os.path.exists(f"{ws4i}/r1.obj"), l4i[8]
    assert sum(1 for l in open(f"{ws4i}/r1.obj").read().splitlines() if l.startswith("v ")) == 8
    # tx abort restored units=mm & w=20, and rejected leaked var
    after_txt = l4i[14]["result"]["content"][0]["text"]
    assert "After: V=8 F=12 WT=ok NM=0 B=0 g=0" in after_txt and "size=(0.02,0.01,0.01)" in after_txt, after_txt
    assert l4i[15]["result"]["isError"] is True, l4i[15]
    # load(.obj/.stl), del(F), at:[...] g=2, ?section, ?features
    e2e_txt = l4i[16]["result"]["content"][0]["text"]
    assert not l4i[16]["result"].get("isError"), l4i[16]
    assert "ImpObj: V=8 F=12 WT=ok NM=0 B=0" in e2e_txt, e2e_txt
    assert "ImpStl: V=8 F=12 WT=ok NM=0 B=0" in e2e_txt, e2e_txt
    assert "\nF:" not in e2e_txt, e2e_txt
    assert "Plate:" in e2e_txt and "WT=ok NM=0 B=0 g=2" in e2e_txt, e2e_txt
    assert "section(Plate, z=0): loops=3" in e2e_txt, e2e_txt
    assert "features(Plate):" in e2e_txt, e2e_txt

    # 8. Wave 6B: Rubber-Duck Review #2 regressions + spec --gbnf + Wave 5C E2E
    ws6b = "/tmp/opencode/regigigas_e2e_w6b"
    shutil.rmtree(ws6b, ignore_errors=True)
    os.makedirs(ws6b, exist_ok=True)

    # 8a. CLI regigigas spec --gbnf
    r_gbnf = subprocess.run([REGI, "spec", "--gbnf"], capture_output=True, text=True, check=True)
    assert r_gbnf.stderr == "", r_gbnf.stderr
    assert r_gbnf.stdout.startswith('root ::= ws stmt (ws ";" ws stmt)* ws ";"? ws\n'), r_gbnf.stdout[:120]
    for gtok in ("pipe", "gear", "extrude2d", "revolve", "for", "range", "sdf.box", "drawing.ribbon", "cloth_drape"):
        assert gtok in r_gbnf.stdout, f"missing {gtok} in GBNF grammar"

    # 8b. Repro #1a (non-tx eval during open tx1 + tx abort + NewCyl -> ZERO UAF/aliasing!)
    #     + Empty-scene .step error + Repro #2 (u64 overflow) + Repro #5 (missing tx action)
    reqs_6b_a = [
        # Empty-scene .step export -> clear "empty scene or invalid export"
        {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "export", "arguments": {"spec": "empty.step"}}},
        # Repro #1a
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "units mm; Base=box(10,10,10)"}}},
        {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "begin"}}},
        {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "CommittedWhileTxOpen=box(20,20,20)"}}},
        {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "abort", "tx": "tx1"}}},
        {"jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "NewCyl=cyl(5,15)|move((40,0,0)); ?observe()"}}},
        # Repro #2: u64 overflow / ANY_BASE in _parse_rev_str
        {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "Ov1=box(5,5,5)", "base": "r18446744073709551615"}}},
        {"jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "Ov2=box(5,5,5)", "base": "r18446744073709551619"}}},
        # Repro #5: tx with {} missing action -> non-empty error
        {"jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": {"name": "tx", "arguments": {}}},
    ]
    p6ba = subprocess.run(
        [REGI, "mcp"], cwd=ws6b, input="".join(json.dumps(x) + "\n" for x in reqs_6b_a), capture_output=True, text=True, check=True
    )
    l6ba = [json.loads(l) for l in p6ba.stdout.splitlines()]
    assert len(l6ba) == len(reqs_6b_a), len(l6ba)
    assert l6ba[0]["result"]["isError"] is True and "empty scene or invalid export" in l6ba[0]["result"]["content"][0]["text"], l6ba[0]
    obs_1a = l6ba[5]["result"]["content"][0]["text"]
    assert not l6ba[5]["result"].get("isError"), l6ba[5]
    assert "CommittedWhileTxOpen: V=8 F=12 WT=ok NM=0 B=0" in obs_1a, obs_1a
    assert "NewCyl:" in obs_1a and "WT=ok NM=0 B=0" in obs_1a, obs_1a
    assert l6ba[6]["result"]["isError"] is True and "invalid_rev" in l6ba[6]["result"]["content"][0]["text"], l6ba[6]
    assert l6ba[7]["result"]["isError"] is True and "invalid_rev" in l6ba[7]["result"]["content"][0]["text"], l6ba[7]
    assert l6ba[8]["result"]["isError"] is True and "missing required argument" in l6ba[8]["result"]["content"][0]["text"], l6ba[8]

    # 8c. Repro #1b (non-tx eval isolation while tx1 open + tx commit CAS conflict rollback + tx commit macro/var transfer)
    reqs_6b_b = [
        {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "units mm; let w=20; Base=box(10,10,10)"}}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "begin"}}},
        {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "eval", "arguments": {"tx": "tx1", "src": "units m; let w=500; let tx_only=99; Staged=box(1,1,1)"}}},
        {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "Other=box(5,5,5)|move((30,0,0)); ?observe()"}}},
        {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "commit", "tx": "tx1"}}},
        {"jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "After=box(w,10,10)|move((60,0,0)); ?observe()"}}},
        {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "BadLeak=box(tx_only,10,10)"}}},
        # Clean tx commit MUST persist units/let/def macros to subsequent non-tx evals
        {"jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "begin"}}},
        {"jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": {"name": "eval", "arguments": {"tx": "tx1", "src": "def dbl(x) = x * 2; let k=12; TxPart=box(dbl(k),10,10)|move((100,0,0))"}}},
        {"jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "commit", "tx": "tx1"}}},
        {"jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "PostTx=box(dbl(k),8,8)|move((140,0,0)); ?observe()"}}},
    ]
    p6bb = subprocess.run(
        [REGI, "mcp"], cwd=ws6b, input="".join(json.dumps(x) + "\n" for x in reqs_6b_b), capture_output=True, text=True, check=True
    )
    l6bb = [json.loads(l) for l in p6bb.stdout.splitlines()]
    assert len(l6bb) == len(reqs_6b_b), len(l6bb)
    other_txt = l6bb[3]["result"]["content"][0]["text"]
    m_other = re.search(r"Other: V=8 F=12 WT=ok NM=0 B=0 g=0 vol=([0-9eE.+\-]+) size=\(([0-9eE.+\-]+),([0-9eE.+\-]+),([0-9eE.+\-]+)\)", other_txt)
    assert m_other and abs(float(m_other.group(2)) - 0.005) < 1e-6 and abs(float(m_other.group(3)) - 0.005) < 1e-6, other_txt
    assert l6bb[4]["result"]["isError"] is True and "conflict" in l6bb[4]["result"]["content"][0]["text"], l6bb[4]
    after_1b = l6bb[5]["result"]["content"][0]["text"]
    m_after = re.search(r"After: V=8 F=12 WT=ok NM=0 B=0 g=0 vol=([0-9eE.+\-]+) size=\(([0-9eE.+\-]+),([0-9eE.+\-]+),([0-9eE.+\-]+)\)", after_1b)
    assert m_after and abs(float(m_after.group(2)) - 0.02) < 1e-6 and abs(float(m_after.group(3)) - 0.01) < 1e-6, after_1b
    assert l6bb[6]["result"]["isError"] is True, l6bb[6]
    assert not l6bb[9]["result"].get("isError"), l6bb[9]
    post_tx = l6bb[10]["result"]["content"][0]["text"]
    assert not l6bb[10]["result"].get("isError"), l6bb[10]
    m_post = re.search(r"PostTx: V=8 F=12 WT=ok NM=0 B=0 g=0 vol=([0-9eE.+\-]+) size=\(([0-9eE.+\-]+),([0-9eE.+\-]+),([0-9eE.+\-]+)\)", post_tx)
    assert m_post and abs(float(m_post.group(2)) - 0.024) < 1e-6 and abs(float(m_post.group(3)) - 0.008) < 1e-6, post_tx

    # 8d. Wave 5C E2E: 1-turn bolt-circle flange (g=7 WT=ok) + gear + pipe + def macro!
    script_w5c = (
        "units mm; "
        "def pitch_r(z, m) = z * m / 2; "
        "def hole(r) = cyl(r, 20mm); "
        "def boss_plate(w, r) = box(w, w, 6mm) | cut(hole(r)); "
        "Flange = box(60mm, 60mm, 8mm) | cut(cyl(8mm, 20mm)) | "
        "cut(cyl(3mm, 20mm), at:[(20mm*cos(2*pi*i/6), 20mm*sin(2*pi*i/6), 0) for i in range(6)]) | mat(steel); "
        "Gear = gear(12, 2mm, 8mm, bore:4mm) | move((80mm, 0, 0)) | mat(brass); "
        "Pipe = pipe(r_out:20mm, r_in:12mm, h:40mm, seg:24) | move((-80mm, 0, 0)) | mat(copper); "
        "MacroPlate = boss_plate(pitch_r(20, 4mm), 4mm) | move((0, 80mm, 0)) | mat(gold); "
        "?observe(); ?lint()"
    )
    rw5c = subprocess.run(
        [REGI, "eval", script_w5c],
        cwd=ws6b,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "rev=r1 parts=4" in rw5c.stdout, rw5c.stdout
    assert "Flange:" in rw5c.stdout and "WT=ok NM=0 B=0 g=7" in rw5c.stdout, rw5c.stdout
    assert "Gear:" in rw5c.stdout and "WT=ok NM=0 B=0 g=1" in rw5c.stdout, rw5c.stdout
    assert "Pipe:" in rw5c.stdout and "WT=ok NM=0 B=0 g=1" in rw5c.stdout, rw5c.stdout
    assert "MacroPlate:" in rw5c.stdout and "WT=ok NM=0 B=0 g=1" in rw5c.stdout, rw5c.stdout
    assert "lint: OK" in rw5c.stdout, rw5c.stdout

    # 9. Wave 7B: Rubber-Duck Review #3 regressions (all 4 blocking + 3 should-fix)
    ws7b = "/tmp/opencode/regigigas_e2e_w7b"
    shutil.rmtree(ws7b, ignore_errors=True)
    os.makedirs(ws7b, exist_ok=True)

    # 9a. tx_sess + shared MeshExtra* Variants A, B, C (formerly SIGSEGV -11!)
    reqs_9a = [
        {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "A = box(10,10,10) | uv_unwrap()"}}},
        # Variant A: _tmp copies shared MeshExtra* inside tx1 -> abort -> export a.glb
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "begin"}}},
        {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "eval", "arguments": {"tx": "tx1", "src": "_tmp = A | move((10,0,0))"}}},
        {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "abort", "tx": "tx1"}}},
        {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "export", "arguments": {"spec": "a.glb"}}},
        # Variant B: uv_unwrap() allocated inside tx1 -> commit -> export uv_tx.glb
        {"jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "begin"}}},
        {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "eval", "arguments": {"tx": "tx1", "src": "B = A | uv_unwrap()"}}},
        {"jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "commit", "tx": "tx1"}}},
        {"jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": {"name": "export", "arguments": {"spec": "uv_tx.glb"}}},
        # Variant C: shared MeshExtra* + strict-check rollback inside tx1 -> abort -> export rb_tx.glb
        {"jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "begin"}}},
        {"jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": {"name": "eval", "arguments": {"tx": "tx1", "src": "C = A | move((10,0,0)); Bad = plane(10,10)"}}},
        {"jsonrpc": "2.0", "id": 12, "method": "tools/call", "params": {"name": "tx", "arguments": {"action": "abort", "tx": "tx1"}}},
        {"jsonrpc": "2.0", "id": 13, "method": "tools/call", "params": {"name": "export", "arguments": {"spec": "rb_tx.glb"}}},
    ]
    p9a = subprocess.run(
        [REGI, "mcp"], cwd=ws7b, input="".join(json.dumps(x) + "\n" for x in reqs_9a), capture_output=True, text=True, check=True
    )
    l9a = [json.loads(l) for l in p9a.stdout.splitlines()]
    assert len(l9a) == len(reqs_9a), len(l9a)
    for idx in (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12):
        assert not l9a[idx]["result"].get("isError"), f"9a req #{idx} failed: {l9a[idx]}"
    assert l9a[10]["result"]["isError"] is True, l9a[10]
    for gname in ("a.glb", "uv_tx.glb", "rb_tx.glb"):
        gdata = open(f"{ws7b}/{gname}", "rb").read()
        assert struct.unpack_from("<III", gdata, 0) == (0x46546C67, 2, len(gdata)), f"invalid {gname}"

    # 9b. sdf_cut & sdf_onion manifold + fast (WT=ok NM=0 B=0)
    sdf_scripts = [
        "units mm; A = sdf.box(20,20,10) | sdf_cut(sdf.cyl(4,20), 1); ?observe()",
        "units mm; A = sdf.sphere(12) | sdf_onion(2); ?observe()",
        "units mm; A = sphere(12) | sdf_onion(2); ?observe()",
    ]
    for s_sdf in sdf_scripts:
        r_sdf = subprocess.run(
            [REGI, "eval", s_sdf], cwd=ws7b, capture_output=True, text=True, check=True, timeout=15
        )
        assert "A:" in r_sdf.stdout and "WT=ok NM=0 B=0" in r_sdf.stdout, f"{s_sdf} -> {r_sdf.stdout}"

    # 9c. def macro redefinition atomic rollback on failed eval
    reqs_9c = [
        {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "units mm; def f(x) = x + 1; A = box(f(9), 10, 10); ?observe()"}}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "def f(x) = x + 100; Bad = plane(10, 10)"}}},
        {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "B = box(f(9), 10, 10) | move((30,0,0)); ?observe()"}}},
    ]
    p9c = subprocess.run(
        [REGI, "mcp"], cwd=ws7b, input="".join(json.dumps(x) + "\n" for x in reqs_9c), capture_output=True, text=True, check=True
    )
    l9c = [json.loads(l) for l in p9c.stdout.splitlines()]
    assert len(l9c) == len(reqs_9c), len(l9c)
    assert not l9c[0]["result"].get("isError"), l9c[0]
    txt_9c_a = l9c[0]["result"]["content"][0]["text"]
    assert "A: V=8 F=12 WT=ok NM=0 B=0 g=0" in txt_9c_a and "size=(0.01,0.01,0.01)" in txt_9c_a, txt_9c_a
    assert l9c[1]["result"]["isError"] is True, l9c[1]
    assert not l9c[2]["result"].get("isError"), l9c[2]
    txt_9c_b = l9c[2]["result"]["content"][0]["text"]
    assert "B: V=8 F=12 WT=ok NM=0 B=0 g=0" in txt_9c_b and "size=(0.01,0.01,0.01)" in txt_9c_b and "0.109" not in txt_9c_b, txt_9c_b

    # 9d. decimate >9k verts + reject negative cell + spec --gbnf exact parser parity
    reqs_9d = [
        {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "D = sphere(10) | subsurf() | subsurf() | subsurf() | decimate(0.1); ?observe()"}}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "BadDec = sphere(10) | decimate(-1)"}}},
    ]
    p9d = subprocess.run(
        [REGI, "mcp"], cwd=ws7b, input="".join(json.dumps(x) + "\n" for x in reqs_9d), capture_output=True, text=True, check=True, timeout=30
    )
    l9d = [json.loads(l) for l in p9d.stdout.splitlines()]
    assert len(l9d) == len(reqs_9d), len(l9d)
    assert not l9d[0]["result"].get("isError"), l9d[0]
    txt_9d = l9d[0]["result"]["content"][0]["text"]
    assert "D:" in txt_9d and "WT=ok NM=0 B=0" in txt_9d, txt_9d
    assert l9d[1]["result"]["isError"] is True, l9d[1]

    r_gbnf_9d = subprocess.run([REGI, "spec", "--gbnf"], capture_output=True, text=True, check=True)
    assert "[*/%]" in r_gbnf_9d.stdout, r_gbnf_9d.stdout
    assert '("mod.")?' in r_gbnf_9d.stdout, r_gbnf_9d.stdout
    assert '"range" "(" ws expr (ws "," ws expr)? ws ")"' in r_gbnf_9d.stdout, r_gbnf_9d.stdout
    assert '(ws "," ws expr (ws "," ws expr)?)?' not in r_gbnf_9d.stdout, r_gbnf_9d.stdout
    mat_arg_lines = [ln for ln in r_gbnf_9d.stdout.splitlines() if ln.startswith("mat-arg ::=")]
    assert len(mat_arg_lines) == 1 and "string" in mat_arg_lines[0], mat_arg_lines

    # 10. Milestone 4: Analytic B-Rep STEP, Blender 5.4 Native DNA, & Wave 9 End-to-End Domain Scripting
    ws_m4 = "/tmp/opencode/regigigas_e2e_m4"
    shutil.rmtree(ws_m4, ignore_errors=True)
    os.makedirs(ws_m4, exist_ok=True)

    # 10a. Analytic B-Rep .step via CLI (box, cyl, pipe, cone, sphere)
    step_cases = [
        ("m4_box.step", "units m; P=box(4, 2, 1);", ("=PLANE(",), 6),
        ("m4_cyl.step", "units m; P=cyl(1, 2);", ("=CYLINDRICAL_SURFACE(", "=CIRCLE("), None),
        ("m4_pipe.step", "units m; P=pipe(1, 0.5, 2);", ("=CYLINDRICAL_SURFACE(", "=FACE_BOUND("), None),
        ("m4_cone.step", "units m; P=cone(1, 2);", ("=CONICAL_SURFACE(",), None),
        ("m4_sphere.step", "units m; P=sphere(1);", ("=SPHERICAL_SURFACE(",), None),
    ]
    for sfile, sscript, req_toks, exact_af in step_cases:
        subprocess.run([REGI, "eval", sscript, "--out", sfile], cwd=ws_m4, capture_output=True, text=True, check=True)
        stxt = open(f"{ws_m4}/{sfile}", "r", encoding="ascii").read()
        for tok in req_toks:
            assert tok in stxt, f"missing {tok} in {sfile}"
        if exact_af is not None:
            af_cnt = stxt.count("=ADVANCED_FACE(")
            assert af_cnt == exact_af, f"{sfile}: expected {exact_af} ADVANCED_FACEs, got {af_cnt}"

    # 10b. Blender 5.4 Native DNA .blend via MCP (header + LargeBHead8 blocks + DNA1 structs)
    reqs_10b = [
        {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": "units m; Cube=box(1, 1, 1)|mat(copper); ?observe()",
                    "out": ["m4_dna504.blend"],
                },
            },
        },
    ]
    p10b = subprocess.run(
        [REGI, "mcp"], cwd=ws_m4, input="".join(json.dumps(x) + "\n" for x in reqs_10b), capture_output=True, text=True, check=True
    )
    l10b = [json.loads(ln) for ln in p10b.stdout.splitlines()]
    assert len(l10b) == 1 and not l10b[0]["result"].get("isError"), l10b
    b504 = open(f"{ws_m4}/m4_dna504.blend", "rb").read()
    assert b504.startswith(b"BLENDER17-01v0504"), b504[:24]
    bhead_codes = set()
    dna1_payload = b""
    boff = 17
    while boff + 32 <= len(b504):
        bcode, _sdna_nr, _old, blen, _nr = struct.unpack_from("<4sIQqq", b504, boff)
        boff += 32
        bhead_codes.add(bcode)
        if bcode == b"DNA1":
            dna1_payload = b504[boff : boff + blen]
        boff += max(blen, 0)
        if bcode == b"ENDB":
            break
    for req_code in (b"GLOB", b"SC\x00\x00", b"DATA", b"OB\x00\x00", b"ME\x00\x00", b"MA\x00\x00", b"DNA1", b"ENDB"):
        assert req_code in bhead_codes, f"missing BHead {req_code!r} in {sorted(bhead_codes)}"
    assert b"GR\x00\x00" not in bhead_codes, "master_collection must be embedded DATA owned by SC, not top-level GR"
    for req_dna in (
        b"FileGlobal",
        b"Scene",
        b"Collection",
        b"Object",
        b"Mesh",
        b"Material",
        b"AttributeStorage",
        b"Attribute",
        b"AttributeArray",
        b"CustomDataLayer",
    ):
        assert req_dna in dna1_payload, f"missing {req_dna!r} in DNA1"

    # 10c. Scripted camera, light, comp driving real Path Tracer PNG & HDR EXR
    reqs_10c = [
        {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": "units m; Hero=sphere(0.5)|mat(copper);",
                    "out": ["m4_pathtrace_base.png"],
                },
            },
        },
        {
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": (
                        "units m; Hero=sphere(0.5)|mat(copper); "
                        "camera(0.8, -0.8, 0.8, 0, 0, 0, 35); "
                        "light(2, -2, 3, 12, 1, 1, 0.4); "
                        'comp("exposure", 1.2); comp("aces2");'
                    ),
                    "out": ["m4_pathtrace_custom.png", "m4_pathtrace_custom.exr"],
                },
            },
        },
    ]
    p10c = subprocess.run(
        [REGI, "mcp"], cwd=ws_m4, input="".join(json.dumps(x) + "\n" for x in reqs_10c), capture_output=True, text=True, check=True
    )
    l10c = [json.loads(ln) for ln in p10c.stdout.splitlines()]
    assert len(l10c) == 2 and not l10c[0]["result"].get("isError") and not l10c[1]["result"].get("isError"), l10c
    pt_base_png = open(f"{ws_m4}/m4_pathtrace_base.png", "rb").read()
    pt_cust_png = open(f"{ws_m4}/m4_pathtrace_custom.png", "rb").read()
    assert pt_base_png[:8] == b"\x89PNG\r\n\x1a\n" and len(pt_base_png) > 1000
    assert pt_cust_png[:8] == b"\x89PNG\r\n\x1a\n" and len(pt_cust_png) > 1000
    assert hashlib.sha256(pt_base_png).hexdigest() != hashlib.sha256(pt_cust_png).hexdigest(), "scripted camera/light/comp had no effect on pathtrace PNG"
    pt_cust_exr = open(f"{ws_m4}/m4_pathtrace_custom.exr", "rb").read()
    assert pt_cust_exr[:4] == b"\x76\x2f\x31\x01" and len(pt_cust_exr) > 100_000

    # 10d. Scripted rig.bone + rig.key + rig.constrain + | rig.pose(10) -> real .bvh
    reqs_10d = [
        {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": (
                        "units m; "
                        "rig.bone(-1, 0, 0, 0, 0, 0, 1); "
                        "rig.bone(0, 0, 0, 1, 0, 0, 2); "
                        "rig.bone(1, 0, 0, 2, 0, 0, 3); "
                        "rig.key(1, 0, 0, 0, 0); "
                        "rig.key(1, 20, 0, 0, 90); "
                        "Arm=box(0.4, 0.4, 2.8)|move((0, 0, 1.4))|subsurf(1)|rig.pose(10)|mat(copper); "
                        'rig.constrain(1, "limit_rot", -30, 30); '
                        "?observe()"
                    ),
                    "out": ["m4_rig.bvh"],
                },
            },
        },
    ]
    p10d = subprocess.run(
        [REGI, "mcp"], cwd=ws_m4, input="".join(json.dumps(x) + "\n" for x in reqs_10d), capture_output=True, text=True, check=True
    )
    l10d = [json.loads(ln) for ln in p10d.stdout.splitlines()]
    assert len(l10d) == 1 and not l10d[0]["result"].get("isError"), l10d
    assert "Arm:" in l10d[0]["result"]["content"][0]["text"] and "WT=ok NM=0 B=0" in l10d[0]["result"]["content"][0]["text"]
    bvh_txt = open(f"{ws_m4}/m4_rig.bvh", "r", encoding="ascii").read()
    for btok in ("HIERARCHY", "ROOT Bone_0", "JOINT Bone_1", "JOINT Bone_2", "MOTION"):
        assert btok in bvh_txt, f"missing {btok} in m4_rig.bvh:\n{bvh_txt}"
    bvh_lines = bvh_txt.splitlines()
    ft_idx = next(i for i, ln in enumerate(bvh_lines) if ln.startswith("Frame Time:"))
    mot_vals = [float(x) for x in bvh_lines[ft_idx + 1].split()]
    assert len(mot_vals) == 12, f"expected 12 channels for 3 bones, got {len(mot_vals)}: {mot_vals}"
    assert 25.0 < abs(mot_vals[6]) <= 30.5, f"expected clamped Bone_1 Zrot near 30 deg, got {mot_vals[6]}"

    # 10e. Scripted seq.strip -> real .otio
    reqs_10e = [
        {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": 'units m; Stage=box(1, 1, 1)|mat(gold); seq.strip(0, 48, 1, "Intro"); seq.strip(48, 72, 1, "Hero");',
                    "out": ["m4_seq.otio"],
                },
            },
        },
    ]
    p10e = subprocess.run(
        [REGI, "mcp"], cwd=ws_m4, input="".join(json.dumps(x) + "\n" for x in reqs_10e), capture_output=True, text=True, check=True
    )
    l10e = [json.loads(ln) for ln in p10e.stdout.splitlines()]
    assert len(l10e) == 1 and not l10e[0]["result"].get("isError"), l10e
    otio_m4 = json.loads(open(f"{ws_m4}/m4_seq.otio", "r", encoding="utf-8").read())
    assert otio_m4["OTIO_SCHEMA"] == "Timeline.1", otio_m4
    clips_m4 = otio_m4["tracks"]["children"][0]["children"]
    assert [(c["name"], c["source_range"]["duration"]["value"]) for c in clips_m4] == [("Intro", 48), ("Hero", 72)], clips_m4

    # 10f. Scripted stroke_pts, fluid_sim, cloth_drape, geo_field, scatter, draw_fx, rigid_sim
    reqs_10f = [
        {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": (
                        "units m; "
                        "StrokePts=stroke_pts(0, 0, 0, 0.1, 1, 0, 0.5, 0.1, 2, 0, 0, 0.1)|mat(gold); "
                        "Fluid=fluid_sim(16, 4)|move((3, 0, 0))|mat(blue); "
                        "Pin=box(0.2, 0.2, 0.2)|move((-4, 0, 0)); "
                        "Scat=box(4, 4, 0.2)|scatter(Pin, 6, 42)|move((0, 4, 0))|mat(copper); "
                        "Rigid=box(1, 1, 1)|move((0, -4, 2))|rigid_sim(30, 1.5, 0, 0)|mat(steel); "
                        'Flipped=box(1, 1, 1)|move((2, 0, 0))|draw_fx("flip", 0)|mat(red); '
                        "Cloth=box(1, 1, 1)|subsurf(2)|cloth_drape(0.4, 0.3, 2.0, 10)|move((6, 0, 0))|mat(terracotta); "
                        'Field=box(2, 2, 0.2)|subsurf(2)|geo_field("z", 0.2, 3.0)|move((6, 4, 0))|mat(brass); '
                        'Wave=box(1, 1, 1)|draw_fx("wave", 0.2, 2.0)|move((6, -4, 0))|mat(green); '
                        "?observe()"
                    ),
                },
            },
        },
    ]
    p10f = subprocess.run(
        [REGI, "mcp"], cwd=ws_m4, input="".join(json.dumps(x) + "\n" for x in reqs_10f), capture_output=True, text=True, check=True, timeout=30
    )
    l10f = [json.loads(ln) for ln in p10f.stdout.splitlines()]
    assert len(l10f) == 1 and not l10f[0]["result"].get("isError"), l10f
    obs_10f = l10f[0]["result"]["content"][0]["text"]
    for pname in ("StrokePts", "Fluid", "Scat", "Rigid", "Flipped"):
        m_wt = re.search(rf"{pname}: V=(\d+) F=(\d+) WT=ok NM=0 B=0", obs_10f)
        assert m_wt and int(m_wt.group(1)) > 0 and int(m_wt.group(2)) > 0, f"{pname} not WT=ok NM=0 B=0:\n{obs_10f}"
    for pname in ("Cloth", "Field", "Wave"):
        m_geo = re.search(rf"{pname}: V=(\d+) F=(\d+)", obs_10f)
        assert m_geo and int(m_geo.group(1)) > 0 and int(m_geo.group(2)) > 0, f"{pname} missing valid geometry:\n{obs_10f}"

    # 10g. spec --gbnf Wave 9 parity check
    r_gbnf_m4 = subprocess.run([REGI, "spec", "--gbnf"], capture_output=True, text=True, check=True)
    for w9tok in (
        "camera", "light", "comp", "seq.strip", "rig.bone", "rig.key", "rig.constrain",
        "stroke_pts", "fluid_sim", "cloth_drape", "geo_field", "scatter", "draw_fx", "rigid_sim", "rig.pose",
    ):
        assert w9tok in r_gbnf_m4.stdout, f"missing {w9tok} in spec --gbnf"

    # 10h. Review #4B hardening regressions (scatter overflow cap, cloth_drape steps cap,
    #      top-down camera gimbal lock fix, degenerate camera/rig.key/seq.strip/limit_rot/stroke_pts
    #      rejection, and 50-iter uv_unwrap()|scatter() MeshExtra leak check)
    ws_r4 = "/tmp/opencode/regigigas_e2e_r4"
    shutil.rmtree(ws_r4, ignore_errors=True)
    os.makedirs(ws_r4, exist_ok=True)
    reqs_10h = [
        # 1: top-down camera (0,0,5)->(0,0,0) renders real multi-color view (not flat 1-color!)
        {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": (
                        "units m; "
                        "Floor=box(4, 4, 0.2)|move((0, 0, -0.4))|mat(blue); "
                        "B=box(1.0, 1.0, 1.0)|move((0.3, 0.2, 0.2))|mat(red); "
                        "rig.bone(-1, 0, 0, 0, 0, 0, 1); "
                        "camera(0, 0, 5, 0, 0, 0, 45);"
                    ),
                    "out": ["r4_pathtrace_topdown.png"],
                },
            },
        },
        # 2: scatter huge overflow count rejected cleanly (no SIGSEGV!)
        {
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {"src": "units m; BadScat=box(1, 1, 1)|scatter(B, 288230376151711744)"},
            },
        },
        # 3: cloth_drape steps=50000 rejected quickly
        {
            "jsonrpc": "2.0",
            "id": 3,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {"src": "units m; BadCloth=box(1, 1, 1)|cloth_drape(0.4, 0.3, 0.0, 50000)"},
            },
        },
        # 4: degenerate camera(1,1,1,1,1,1) rejected
        {
            "jsonrpc": "2.0",
            "id": 4,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {"src": "camera(1, 1, 1, 1, 1, 1)"},
            },
        },
        # 5: negative frame in rig.key rejected
        {
            "jsonrpc": "2.0",
            "id": 5,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {"src": "rig.key(0, -5, 0, 0, 30)"},
            },
        },
        # 6: 32-bit end_frame overflow in seq.strip rejected
        {
            "jsonrpc": "2.0",
            "id": 6,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {"src": 'seq.strip(2000000000, 2000000000, 1, "ovf")'},
            },
        },
        # 7: inverted limit_rot(45, -45) rejected
        {
            "jsonrpc": "2.0",
            "id": 7,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {"src": 'rig.constrain(0, "limit_rot", 45, -45)'},
            },
        },
        # 8: stroke_pts trailing comma rejected
        {
            "jsonrpc": "2.0",
            "id": 8,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {"src": "units m; BadStrk=stroke_pts(0, 0, 0, 0.1, 1, 0, 0, 0.1,)"},
            },
        },
    ]
    t_r4 = time.perf_counter()
    p10h = subprocess.run(
        [REGI, "mcp"],
        cwd=ws_r4,
        input="".join(json.dumps(x) + "\n" for x in reqs_10h),
        capture_output=True,
        text=True,
        check=True,
        timeout=30,
    )
    r4_sec = time.perf_counter() - t_r4
    assert r4_sec < 20.0, f"Review #4B rejection/topdown suite took too long: {r4_sec:.2f}s"
    l10h = [json.loads(ln) for ln in p10h.stdout.splitlines()]
    assert len(l10h) == len(reqs_10h), l10h
    assert not l10h[0]["result"].get("isError"), l10h[0]
    for err_idx in range(1, len(reqs_10h)):
        assert l10h[err_idx]["result"].get("isError") is True, f"Review #4B case #{err_idx + 1} should fail: {l10h[err_idx]}"

    # Decode r4_pathtrace_topdown.png and verify non-flat multi-color top-down render
    td_png = open(f"{ws_r4}/r4_pathtrace_topdown.png", "rb").read()
    assert td_png[:8] == b"\x89PNG\r\n\x1a\n" and len(td_png) > 2000, f"topdown PNG too small ({len(td_png)} B)"
    td_w, td_h, td_bd, td_ct = struct.unpack_from(">IIBB", td_png, 16)
    assert td_w > 0 and td_h > 0 and td_bd == 8 and td_ct in (2, 6), (td_w, td_h, td_bd, td_ct)
    td_bpp = 3 if td_ct == 2 else 4
    td_idats = []
    pos = 8
    while pos + 8 <= len(td_png):
        clen, ctype = struct.unpack_from(">I4s", td_png, pos)
        pos += 8
        if ctype == b"IDAT":
            td_idats.append(td_png[pos : pos + clen])
        pos += clen + 4
        if ctype == b"IEND":
            break
    td_raw = zlib.decompress(b"".join(td_idats))
    stride = td_w * td_bpp
    prev_row = bytearray(stride)
    td_colors = set()
    for y in range(td_h):
        ro = y * (1 + stride)
        flt = td_raw[ro]
        row = bytearray(td_raw[ro + 1 : ro + 1 + stride])
        if flt == 1:
            for i in range(td_bpp, stride):
                row[i] = (row[i] + row[i - td_bpp]) & 0xFF
        elif flt == 2:
            for i in range(stride):
                row[i] = (row[i] + prev_row[i]) & 0xFF
        elif flt == 3:
            for i in range(stride):
                a = row[i - td_bpp] if i >= td_bpp else 0
                row[i] = (row[i] + ((a + prev_row[i]) >> 1)) & 0xFF
        elif flt == 4:
            for i in range(stride):
                a = row[i - td_bpp] if i >= td_bpp else 0
                b = prev_row[i]
                c = prev_row[i - td_bpp] if i >= td_bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                row[i] = (row[i] + pr) & 0xFF
        for x in range(0, stride, td_bpp):
            td_colors.add((row[x], row[x + 1], row[x + 2]))
        prev_row = row
    assert len(td_colors) > 32, f"top-down camera render collapsed to {len(td_colors)} unique color(s)"

    # 50 iterations of uv_unwrap() | scatter(...) in a persistent MCP process must stay leak-free!
    def _proc_vmrss_kb(pid: int) -> int:
        with open(f"/proc/{pid}/status", "r", encoding="ascii") as sf:
            for line in sf:
                if line.startswith("VmRSS:"):
                    return int(line.split()[1])
        return 0

    proc_leak = subprocess.Popen(
        [REGI, "mcp"],
        cwd=ws_r4,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        assert proc_leak.stdin is not None and proc_leak.stdout is not None
        leak_src = "units m; _p=box(0.2, 0.2, 0.2); _s=box(2, 2, 0.2)|subsurf(2)|uv_unwrap()|scatter(_p, 4, 7)"
        for it in range(5):
            req = {"jsonrpc": "2.0", "id": it + 1, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": leak_src}}}
            proc_leak.stdin.write(json.dumps(req) + "\n")
            proc_leak.stdin.flush()
            resp = json.loads(proc_leak.stdout.readline())
            assert not resp["result"].get("isError"), resp
        rss_before = _proc_vmrss_kb(proc_leak.pid)
        for it in range(50):
            req = {"jsonrpc": "2.0", "id": 100 + it, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": leak_src}}}
            proc_leak.stdin.write(json.dumps(req) + "\n")
            proc_leak.stdin.flush()
            resp = json.loads(proc_leak.stdout.readline())
            assert not resp["result"].get("isError"), resp
        rss_after = _proc_vmrss_kb(proc_leak.pid)
        proc_leak.stdin.close()
        proc_leak.wait(timeout=10)
        assert proc_leak.returncode == 0, f"leak check MCP exited {proc_leak.returncode}"
        assert rss_after - rss_before < 512, f"uv_unwrap()|scatter() leaked memory: VmRSS {rss_before}kB -> {rss_after}kB (+{rss_after - rss_before}kB)"
    finally:
        if proc_leak.poll() is None:
            proc_leak.kill()
            proc_leak.wait()

    # 11. Milestone 8: Live Zero-Cap Bifrost 3D CAD Studio Renderer (CLI + MCP eval & export view:"bifrost" + inline PNG)
    ws_m8 = "/tmp/opencode/regigigas_e2e_m8_bifrost"
    shutil.rmtree(ws_m8, ignore_errors=True)
    os.makedirs(ws_m8, exist_ok=True)
    script_bifrost = "units mm; B=box(20mm,15mm,10mm)|mat(copper); ?observe()"
    r_bf_cli = subprocess.run(
        [REGI, "eval", script_bifrost, "--out", "bifrost_cli.png"],
        cwd=ws_m8,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "rev=r1 parts=1" in r_bf_cli.stdout and "WT=ok" in r_bf_cli.stdout, r_bf_cli.stdout
    bf_cli_png = open(f"{ws_m8}/bifrost_cli.png", "rb").read()
    assert bf_cli_png[:8] == b"\x89PNG\r\n\x1a\n" and len(bf_cli_png) > 1000, f"bad bifrost_cli.png len={len(bf_cli_png)}"
    assert struct.unpack_from(">II", bf_cli_png, 16) == (512, 512)

    reqs_m8 = [
        {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": script_bifrost,
                    "out": ["bifrost_out.png"],
                    "inline": True,
                },
            },
        },
        {
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": {
                "name": "export",
                "arguments": {
                    "spec": "bifrost_view_256.png",
                    "view": "bifrost",
                    "size": 256,
                    "inline": True,
                },
            },
        },
    ]
    pm8 = subprocess.run(
        [REGI, "mcp"],
        cwd=ws_m8,
        input="".join(json.dumps(x) + "\n" for x in reqs_m8),
        capture_output=True,
        text=True,
        check=True,
    )
    lm8 = [json.loads(ln) for ln in pm8.stdout.splitlines()]
    assert len(lm8) == 2 and not lm8[0]["result"].get("isError") and not lm8[1]["result"].get("isError"), lm8

    # MCP eval with out:["bifrost_out.png"] -> valid PNG on disk, bit-identical to CLI, AND inline MCP image block
    bf_mcp_png = open(f"{ws_m8}/bifrost_out.png", "rb").read()
    assert bf_mcp_png[:8] == b"\x89PNG\r\n\x1a\n" and len(bf_mcp_png) > 1000
    assert bf_mcp_png == bf_cli_png, "CLI and MCP Bifrost PNGs must be bit-for-bit identical"
    c_bf0 = lm8[0]["result"]["content"]
    assert len(c_bf0) == 2 and c_bf0[1]["type"] == "image" and c_bf0[1]["mimeType"] == "image/png", c_bf0
    assert base64.b64decode(c_bf0[1]["data"]) == bf_mcp_png

    # MCP export with explicit view:"bifrost", size:256, inline:True -> valid 256x256 PNG + inline block
    bf_256_png = open(f"{ws_m8}/bifrost_view_256.png", "rb").read()
    assert bf_256_png[:8] == b"\x89PNG\r\n\x1a\n" and len(bf_256_png) > 1000
    assert struct.unpack_from(">II", bf_256_png, 16) == (256, 256)
    c_bf1 = lm8[1]["result"]["content"]
    assert len(c_bf1) == 2 and c_bf1[1]["type"] == "image" and c_bf1[1]["mimeType"] == "image/png", c_bf1
    assert base64.b64decode(c_bf1[1]["data"]) == bf_256_png

    # 12. Milestone 9: Direct CLI Image->TEX1 (`regigigas tex`), Semantic Manifest->SPK1 (`regigigas pack`), and Corphish (`compress`/`decompress`)
    subprocess.run(
        [REGI, "tex", f"{ws_m8}/bifrost_view_256.png", "--out", f"{ws_m8}/baked_bc7.tex", "--fmt", "bc7", "--cs", "srgb", "--mip", "auto", "--comp", "zstd"],
        check=True,
    )
    tex_bc7 = open(f"{ws_m8}/baked_bc7.tex", "rb").read()
    assert tex_bc7[:4] == b"TEX1" and len(tex_bc7) > 128, f"bad baked_bc7.tex len={len(tex_bc7)}"

    subprocess.run(
        [REGI, "tex", f"{ws_m8}/bifrost_view_256.png", "--out", f"{ws_m8}/baked_rgba8.tex", "--fmt", "rgba8", "--cs", "srgb", "--mip", "albedo", "--comp", "lz4"],
        check=True,
    )
    tex_rgba8 = open(f"{ws_m8}/baked_rgba8.tex", "rb").read()
    assert tex_rgba8[:4] == b"TEX1" and len(tex_rgba8) > 128

    open(f"{ws_m8}/manifest.toml", "w").write(
        '[[entry]]\npath = "textures/hero_bc7.tex"\nfile = "baked_bc7.tex"\n\n'
        '[[entry]]\npath = "textures/hero_bc7_alias.tex"\nfile = "baked_bc7.tex"\n\n'
        '[[entry]]\npath = "textures/hero_rgba8.tex"\nfile = "baked_rgba8.tex"\ncomp = "lz4"\n'
    )
    subprocess.run(
        [REGI, "pack", f"{ws_m8}/manifest.toml", "--out", f"{ws_m8}/zone_bundle.spk", "--comp", "zstd"],
        check=True,
    )
    spk_bytes = open(f"{ws_m8}/zone_bundle.spk", "rb").read()
    assert spk_bytes[:4] == b"SPK1" and len(spk_bytes) > 128

    subprocess.run(
        [REGI, "compress", f"{ws_m8}/zone_bundle.spk", "--out", f"{ws_m8}/zone_bundle.spk.crph", "--tier", "vicegrip", "--facade", "auto"],
        check=True,
    )
    crph_bytes = open(f"{ws_m8}/zone_bundle.spk.crph", "rb").read()
    assert crph_bytes[:4] == b"CRPH" and len(crph_bytes) > 16
    subprocess.run(
        [REGI, "decompress", f"{ws_m8}/zone_bundle.spk.crph", "--out", f"{ws_m8}/zone_bundle.roundtrip.spk"],
        check=True,
    )
    assert open(f"{ws_m8}/zone_bundle.roundtrip.spk", "rb").read() == spk_bytes

    # Reload each native mesh export, including text faces and the packed model.
    subprocess.run(
        [REGI, "eval", "Part=box(1,2,3)", "--out", "part.mex", "--out", "part.mexb", "--out", "part.spk"],
        cwd=ws_m8, check=True, capture_output=True,
    )
    for ext in ("mex", "mexb", "spk"):
        result = subprocess.run(
            [REGI, "eval", f'Part=load("part.{ext}"); ?observe()'],
            cwd=ws_m8, check=True, capture_output=True, text=True,
        )
        assert "V=8 F=12 WT=ok NM=0 B=0 g=0 vol=6 size=(1,2,3)" in result.stdout, result

    # A real bound texture, not the default 512-square render, must survive packing.
    subprocess.run(
        [REGI, "eval", 'Part=load("part.mexb")|tex("baked_rgba8.tex")|tex("baked_bc7.tex",1)',
         "--out", "bound_rgba8.tex", "--out", "bound.spk"], cwd=ws_m8, check=True, capture_output=True,
    )
    subprocess.run(
        [REGI, "eval", 'Part=load("bound.spk")', "--out", "restored_rgba8.tex", "--out", "restored.spk"],
        cwd=ws_m8, check=True, capture_output=True,
    )
    for name in ("bound_rgba8.tex", "restored_rgba8.tex"):
        with open(f"{ws_m8}/{name}", "rb") as f:
            assert struct.unpack_from("<II", f.read(20), 12) == (256, 256)
    with open(f"{ws_m8}/restored.spk", "rb") as f:
        assert b"assets/blend_layer1.tex" in f.read()

    for src in ('Bad=load("zone_bundle.spk")', 'Bad=load("part.mexb")|tex("part.mexb")'):
        failed = subprocess.run([REGI, "eval", src, "--out", "bad.mexb"], cwd=ws_m8, capture_output=True)
        assert failed.returncode > 0 and not os.path.exists(f"{ws_m8}/bad.mexb"), failed

    # 13. Regigigas #5: Native multi-UV TEXCOORD_0..3 -> MEX_SEC_VEXTRA + >64-mesh uncapped CLI/MCP export
    ws_uv4 = f"{WS}/uv4_uncapped"
    os.makedirs(ws_uv4, exist_ok=True)
    uv4_pos = struct.pack("<9f", 0, 0, 0, 1, 0, 0, 0, 1, 0)
    uv4_c0 = struct.pack("<6f", 0.1, 0.2, 0.3, 0.4, 0.5, 0.6)
    uv4_c1 = struct.pack("<6f", 1.1, 1.2, 1.3, 1.4, 1.5, 1.6)
    uv4_c2 = struct.pack("<6f", 2.1, 2.2, 2.3, 2.4, 2.5, 2.6)
    uv4_c3 = struct.pack("<6f", 3.1, 3.2, 3.3, 3.4, 3.5, 3.6)
    uv4_idx = struct.pack("<3HH", 0, 1, 2, 0)
    uv4_bin = uv4_pos + uv4_c0 + uv4_c1 + uv4_c2 + uv4_c3 + uv4_idx
    uv4_gltf = {
        "asset": {"version": "2.0"},
        "buffers": [{"byteLength": len(uv4_bin)}],
        "bufferViews": [
            {"buffer": 0, "byteOffset": 0, "byteLength": 36},
            {"buffer": 0, "byteOffset": 36, "byteLength": 24},
            {"buffer": 0, "byteOffset": 60, "byteLength": 24},
            {"buffer": 0, "byteOffset": 84, "byteLength": 24},
            {"buffer": 0, "byteOffset": 108, "byteLength": 24},
            {"buffer": 0, "byteOffset": 132, "byteLength": 6},
        ],
        "accessors": [
            {"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"},
            {"bufferView": 1, "componentType": 5126, "count": 3, "type": "VEC2"},
            {"bufferView": 2, "componentType": 5126, "count": 3, "type": "VEC2"},
            {"bufferView": 3, "componentType": 5126, "count": 3, "type": "VEC2"},
            {"bufferView": 4, "componentType": 5126, "count": 3, "type": "VEC2"},
            {"bufferView": 5, "componentType": 5123, "count": 3, "type": "SCALAR"},
        ],
        "meshes": [
            {
                "primitives": [
                    {
                        "attributes": {
                            "POSITION": 0,
                            "TEXCOORD_0": 1,
                            "TEXCOORD_1": 2,
                            "TEXCOORD_2": 3,
                            "TEXCOORD_3": 4,
                        },
                        "indices": 5,
                    }
                ]
            }
        ],
    }
    uv4_jb = json.dumps(uv4_gltf, separators=(",", ":")).encode("utf-8")
    uv4_jb += b" " * ((4 - len(uv4_jb) % 4) % 4)
    uv4_bb = uv4_bin + b"\x00" * ((4 - len(uv4_bin) % 4) % 4)
    uv4_hdr = struct.pack("<4sII", b"glTF", 2, 12 + 8 + len(uv4_jb) + 8 + len(uv4_bb))
    open(f"{ws_uv4}/uv4.glb", "wb").write(
        uv4_hdr + struct.pack("<I4s", len(uv4_jb), b"JSON") + uv4_jb + struct.pack("<I4s", len(uv4_bb), b"BIN\x00") + uv4_bb
    )
    script_80 = "units m\n" + "\n".join(f'M{i}=load("uv4.glb")' for i in range(80)) + "\n"
    open(f"{ws_uv4}/scene80.regi", "w").write(script_80)
    subprocess.run(
        [REGI, "eval", "scene80.regi", "--out", "scene80.mexb"],
        cwd=ws_uv4,
        capture_output=True,
        text=True,
        check=True,
    )
    mex80 = open(f"{ws_uv4}/scene80.mexb", "rb").read()
    assert mex80[:4] == b"MEX1"
    sec_cnt80 = struct.unpack_from("<H", mex80, 12)[0]
    sec_off80 = struct.unpack_from("<Q", mex80, 40)[0]
    vc80, mc80 = struct.unpack_from("<II", mex80, 96)
    assert vc80 == 240 and mc80 == 80, f"80-mesh export truncated: vc={vc80} mc={mc80}"
    vextra80 = None
    for si in range(sec_cnt80):
        sk, sf, bo, bl, ec, es = struct.unpack_from("<IIQQII", mex80, sec_off80 + si * 32)
        if sk == 4:
            vextra80 = (sf, bo, bl, ec, es)
            break
    assert vextra80 is not None and vextra80[3] == 240 and vextra80[4] == 32, vextra80
    first_row = struct.unpack_from("<8f", mex80, vextra80[1])
    for got, want in zip(first_row, (0.1, 0.2, 1.1, 1.2, 2.1, 2.2, 3.1, 3.2)):
        assert abs(got - want) < 1e-6, f"VEXTRA mismatch: {first_row}"

    print(
        f"PASS: test_e2e_mcp ({os.path.getsize(REGI)} B binary; CLI bevel+CSG+4-view PNG in {cli_ms:.1f}ms; "
        f"M5-M9 sculpt+IK+cloth+drawing+Comp/Seq+OTIO+.blend504+.usda+.exr+.qoi+.hdr+.step WT=ok; "
        f"true HDR EXR peak={peak_exr:.2f}; WAL1 + openat2 jail + CAS + O(1) restore + M1D/W4C/W4I/W6B/W7B/M4/M8-Bifrost/M9-AssetCLI)"
    )


if __name__ == "__main__":
    main()
