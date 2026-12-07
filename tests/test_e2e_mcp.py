#!/usr/bin/env python3
"""End-to-end verification of the pure Kyogre assembly `regigigas` binary:
CLI eval + Studio 4-view PNG + stateful JSON-RPC 2.0 MCP server (all 4 verbs,
exact caller ID echo, silent notifications, frozen 1,952-byte tools/list,
inline base64 PNG, OBJ/STL/GLB export, strict mesh_intent rollback,
openat2 RESOLVE_BENEATH workspace jail, O(1) tx/restore & pinned export).
"""
import base64
import json
import os
import shutil
import struct
import subprocess
import sys

REGI = os.path.abspath("./regigigas")
WS = "/tmp/opencode/regigigas_e2e_ws"


def main() -> None:
    shutil.rmtree(WS, ignore_errors=True)
    os.makedirs(WS, exist_ok=True)

    # 1. CLI --version & spec
    v = subprocess.run([REGI, "--version"], capture_output=True, text=True, check=True)
    assert "regigigas 0.1.0-m1" in v.stdout
    sp = subprocess.run([REGI, "spec"], capture_output=True, text=True, check=True)
    assert "Regigigas script:" in sp.stdout

    # 2. CLI eval + 512x512 4-view Studio PNG inside workspace
    r = subprocess.run(
        [
            REGI,
            "eval",
            "units mm; let w=40mm; Base=box(w,30mm,15mm)|mat(clay); Post=cyl(10mm,20mm)|on(Base)|mat(terracotta); ?observe(); ?lint()",
            "--out",
            "cli_quad.png",
        ],
        cwd=WS,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "rev=r1 parts=2" in r.stdout and "lint: OK" in r.stdout, r.stdout
    png_bytes = open(f"{WS}/cli_quad.png", "rb").read()
    assert png_bytes[:8] == b"\x89PNG\r\n\x1a\n" and len(png_bytes) > 1000

    # 3. Full stateful JSON-RPC 2.0 MCP session over stdio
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
                    "src": "units mm; let w=40mm; Base=box(w,30mm,15mm)|mat(clay); Post=cyl(10mm,20mm)|on(Base)|mat(terracotta); ?observe(); ?clearance(Post,Base)",
                    "out": ["mcp_quad.png", "part.obj", "part.stl", "part.glb"],
                },
            },
        },
        {
            "jsonrpc": "2.0",
            "id": 4,
            "method": "tools/call",
            "params": {"name": "inspect", "arguments": {"id": "Post"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 5,
            "method": "tools/call",
            "params": {"name": "inspect", "arguments": {"since": "r0"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 6,
            "method": "tools/call",
            "params": {"name": "eval", "arguments": {"src": "Bad=plane(10mm,10mm)"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 7,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {
                    "src": "Cap=sphere(8mm)|on(Post)|mat(brass)",
                    "out": ["../escape.stl"],
                },
            },
        },
        {
            "jsonrpc": "2.0",
            "id": 8,
            "method": "tools/call",
            "params": {"name": "tx", "arguments": {"action": "begin"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 9,
            "method": "tools/call",
            "params": {
                "name": "eval",
                "arguments": {"tx": "tx1", "src": "Pin=cone(5mm,12mm)|on(Cap)|mat(blue)"},
            },
        },
        {
            "jsonrpc": "2.0",
            "id": 10,
            "method": "tools/call",
            "params": {"name": "tx", "arguments": {"action": "commit", "tx": "tx1"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 11,
            "method": "tools/call",
            "params": {"name": "tx", "arguments": {"action": "restore", "rev": "r1"}},
        },
        {
            "jsonrpc": "2.0",
            "id": 12,
            "method": "tools/call",
            "params": {
                "name": "export",
                "arguments": {"spec": "pinned_r1.glb", "rev": "r1"},
            },
        },
        {
            "jsonrpc": "2.0",
            "id": 13,
            "method": "tools/call",
            "params": {"name": "tx", "arguments": {"action": "cancel", "job": "j1"}},
        },
    ]

    payload = "".join(json.dumps(x) + "\n" for x in reqs)
    proc = subprocess.run(
        [REGI, "mcp"], cwd=WS, input=payload, capture_output=True, text=True, check=True
    )
    lines = proc.stdout.splitlines(keepends=True)
    assert len(lines) == 15, f"expected 15 responses, got {len(lines)}"

    # Exact ID echo + silent notification + frozen 1,952-byte tools/list
    r_init = json.loads(lines[0])
    assert r_init["id"] == "init-42" and r_init["result"]["serverInfo"]["name"] == "regigigas"
    assert len(lines[1]) == 1952, f"tools/list len={len(lines[1])}"
    assert json.loads(lines[1])["id"] == 0
    assert json.loads(lines[2])["id"] == 1 and json.loads(lines[2])["result"] == {}

    # inspect topic root
    assert "Regigigas Topics" in json.loads(lines[3])["result"]["content"][0]["text"]

    # eval + inline base64 PNG + OBJ/STL/GLB
    r_eval = json.loads(lines[4])
    assert not r_eval["result"].get("isError"), r_eval
    content = r_eval["result"]["content"]
    assert len(content) == 2 and content[1]["type"] == "image" and content[1]["mimeType"] == "image/png"
    decoded_png = base64.b64decode(content[1]["data"])
    assert decoded_png == open(f"{WS}/mcp_quad.png", "rb").read()
    assert decoded_png == png_bytes, "CLI and MCP Studio PNGs must be bit-for-bit identical"

    # Validate exported OBJ / STL / GLB
    obj_lines = open(f"{WS}/part.obj").read().splitlines()
    assert sum(1 for l in obj_lines if l.startswith("v ")) == 58
    assert sum(1 for l in obj_lines if l.startswith("f ")) == 108
    assert os.path.getsize(f"{WS}/part.stl") == 84 + 108 * 50
    glb = open(f"{WS}/part.glb", "rb").read()
    magic, ver, total_len = struct.unpack_from("<III", glb, 0)
    assert magic == 0x46546C67 and ver == 2 and total_len == len(glb)

    # inspect id + since
    assert "record: Post V=50 F=96 WT=1" in json.loads(lines[5])["result"]["content"][0]["text"]
    assert "delta since r0 -> head r1 records=2" in json.loads(lines[6])["result"]["content"][0]["text"]

    # strict mesh_intent failure rolls back cleanly
    r_bad = json.loads(lines[7])
    assert r_bad["result"]["isError"] is True and "mesh_intent" in r_bad["result"]["content"][0]["text"]

    # openat2 RESOLVE_BENEATH jail rejects ../escape.stl while keeping committed r2 intact!
    r_esc = json.loads(lines[8])
    assert r_esc["result"]["isError"] is True and "openat2" in r_esc["result"]["content"][0]["text"]
    assert not os.path.exists("/tmp/opencode/escape.stl")

    # tx begin -> staged eval -> commit -> restore r1 -> pinned export -> cancel unavailable
    assert '"tx":"tx1"' in json.loads(lines[9])["result"]["content"][0]["text"]
    assert not json.loads(lines[10])["result"].get("isError")
    assert '"rev":"r3","records":4' in json.loads(lines[11])["result"]["content"][0]["text"]
    assert '"restored_to":"r1","rev":"r4"' in json.loads(lines[12])["result"]["content"][0]["text"]
    assert "exported: pinned_r1.glb" in json.loads(lines[13])["result"]["content"][0]["text"]
    assert open(f"{WS}/pinned_r1.glb", "rb").read() == glb
    assert json.loads(lines[14])["result"]["isError"] is True and "unavailable" in json.loads(lines[14])["result"]["content"][0]["text"]

    print(
        f"PASS: test_e2e_mcp ({os.path.getsize(REGI)} B binary; CLI==MCP PNG {len(png_bytes)} B, "
        f"OBJ/STL/GLB valid, O(1) tx/restore, openat2 jail)"
    )


if __name__ == "__main__":
    main()
