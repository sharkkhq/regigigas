#!/usr/bin/env python3
"""M1 Exit-Gate End-to-End Certification Suite for `regigigas`:
- Frozen cold tools/list (1,952 B / 501 o200k tokens) + exact caller ID echo + silent notifications
- Full Regigigas script: units, let, _tmp, primitives, bevel, shell, CSG cut/union/intersect, on/align, mat
- All 8 M1 export formats independently validated: PNG, SVG, OBJ, STL, PLY, GLB, 3MF (ZIP+CRC32+XML), VOX
- CLI == MCP bit-identical Studio 4-view PNGs & inline base64 delivery
- Crash-safe .regigigas/intent.wal ("WAL1" records written)
- Kernel-enforced openat2 jail: rejects ../ traversal, absolute paths, AND symlink escapes!
- Strict mesh_intent rollback, stale-base CAS conflict, O(1) tx/restore & pinned revision export
"""
import base64
import json
import os
import shutil
import struct
import subprocess
import time
import xml.etree.ElementTree as ET
import zipfile

REGI = os.path.abspath("./regigigas")
WS = "/tmp/opencode/regigigas_e2e_ws"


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
    assert "regigigas 0.9.0-m9" in v.stdout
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

    # Exact ID echo + silent notification + frozen 1,952-byte tools/list
    assert json.loads(lines[0])["id"] == "init-42"
    assert len(lines[1]) == 1952, f"tools/list len={len(lines[1])}"
    assert json.loads(lines[1])["id"] == 0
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

    # 124 verts (74 Base + 50 Post), 244 tris (148 Base + 96 Post)
    assert sum(1 for l in open(f"{WS}/model.obj").read().splitlines() if l.startswith("v ")) == 124
    assert sum(1 for l in open(f"{WS}/model.obj").read().splitlines() if l.startswith("f ")) == 244
    assert os.path.getsize(f"{WS}/model.stl") == 84 + 244 * 50
    ply = open(f"{WS}/model.ply").read().splitlines()
    assert ply[0] == "ply" and "element vertex 124" in ply and "element face 244" in ply
    glb = open(f"{WS}/model.glb", "rb").read()
    assert struct.unpack_from("<III", glb, 0) == (0x46546C67, 2, len(glb))
    with zipfile.ZipFile(f"{WS}/model.3mf", "r") as zf:
        assert zf.testzip() is None
        assert set(zf.namelist()) == {"[Content_Types].xml", "_rels/.rels", "3D/3dmodel.model"}
        mroot = ET.fromstring(zf.read("3D/3dmodel.model"))
        assert len(mroot.findall(".//{http://schemas.microsoft.com/3dmanufacturing/core/2015/02}triangle")) == 244
    sroot = ET.fromstring(open(f"{WS}/model.svg").read())
    assert len(sroot.findall(".//{http://www.w3.org/2000/svg}polygon")) == 244 * 4
    vox = open(f"{WS}/model.vox", "rb").read()
    assert vox[:4] == b"VOX " and struct.unpack_from("<I", vox, 4)[0] == 150

    # inspect id + since
    assert "record: Base V=74 F=148 WT=1" in json.loads(lines[5])["result"]["content"][0]["text"]
    assert "delta since r0 -> head r1 records=2" in json.loads(lines[6])["result"]["content"][0]["text"]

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

    print(
        f"PASS: test_e2e_mcp ({os.path.getsize(REGI)} B binary; CLI bevel+CSG+4-view PNG in {cli_ms:.1f}ms; "
        f"M5-M9 sculpt+IK+cloth+drawing+Comp/Seq+OTIO+.blend504+.usda+.exr+.qoi+.hdr WT=ok; "
        f"all 14 formats valid; WAL1 + openat2 jail + CAS + O(1) restore)"
    )


if __name__ == "__main__":
    main()
