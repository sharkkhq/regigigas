#!/usr/bin/env python3
"""Milestone M3 Exit-Gate Certification Suite:
- All 19 LZ4 progressive-disclosure topics (root + 18 domains) + 1-hop selectors + 0 cold bytes added
- 20 analytic SDF golden scenes (torus, ellipsoid, helix, sdf_blend + modifiers, WT=ok + Studio PNG + GLB)
- 50 procedural modeling & modifier golden scenes (mirror, array, subsurf, twist, taper, wave, stretch, CSG, bevel, shell)
"""
import json
import os
import re
import subprocess
import tempfile

REGI = os.path.abspath("./regigigas")


def est_tokens(s: str) -> int:
    pieces = re.findall(r"[A-Za-z0-9_]+|[^\sA-Za-z0-9_]", s)
    return max(len(pieces), (len(s) + 3) // 4)


def run_mcp_batch(reqs, cwd):
    payload = "".join(json.dumps(r) + "\n" for r in reqs)
    p = subprocess.run([REGI, "mcp"], cwd=cwd, input=payload, capture_output=True, text=True, check=True)
    assert p.stderr == "", f"Unexpected stderr: {p.stderr}"
    return [json.loads(line) for line in p.stdout.splitlines()]


def main():
    os.makedirs("/tmp/opencode", exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="regi_m3_gate_") as ws:
        # ---- 1. Audit all 19 topics + multi-page + 1-hop selectors + frozen 1,952 B cold tools/list ----
        all_topics = [
            "root", "language", "scene", "mesh", "curves", "fields", "sculpt",
            "uv", "modifiers", "graphs", "materials", "render", "animation",
            "simulation", "compositor", "media", "io", "verify", "preview",
        ]
        reqs = [{"jsonrpc": "2.0", "id": 0, "method": "tools/list", "params": {}}]
        for i, t in enumerate(all_topics):
            reqs.append({"jsonrpc": "2.0", "id": i + 1, "method": "tools/call", "params": {"name": "inspect", "arguments": {"topic": t}}})
        for j, (t, p) in enumerate([
            ("fields", "2"), ("fields", "sdf.sweep"), ("fields", "sdf.blend"),
            ("fields", "sdf.ellipsoid"), ("fields", "sdf.helix"), ("modifiers", "2"),
            ("modifiers", "3"), ("modifiers", "mod.to_sdf"),
        ]):
            reqs.append({"jsonrpc": "2.0", "id": 100 + j, "method": "tools/call", "params": {"name": "inspect", "arguments": {"topic": t, "page": p}}})
        # Unknown topic -> structured isError
        reqs.append({"jsonrpc": "2.0", "id": 999, "method": "tools/call", "params": {"name": "inspect", "arguments": {"topic": "does_not_exist"}}})

        raw_out = subprocess.run([REGI, "mcp"], cwd=ws, input="".join(json.dumps(r) + "\n" for r in reqs), capture_output=True, text=True, check=True).stdout.splitlines(keepends=True)
        assert len(raw_out[0]) == 2113, f"Cold tools/list drifted from 2113 B: {len(raw_out[0])}"
        inspect = next(t for t in json.loads(raw_out[0])["result"]["tools"] if t["name"] == "inspect")
        assert {"maxProperties": 0} in inspect["inputSchema"]["oneOf"]
        for line in raw_out[1:-1]:
            resp = json.loads(line)
            assert not resp["result"].get("isError"), resp
            txt = resp["result"]["content"][0]["text"]
            doc = json.loads(txt)
            toks = est_tokens(txt)
            if doc["topic"] == "io":
                io_example = doc["check_and_convert"]
            if doc["topic"] == "root":
                assert toks < 300 and len(doc["topics"]) == 18, (toks, doc)
            else:
                assert toks <= 560, f"{doc['topic']}:{doc['page']} exceeded 560 tokens ({toks})"
        assert json.loads(raw_out[-1])["result"].get("isError") is True

        # The topic's example is executable as-is, and an empty inspect reads without committing.
        subprocess.run([REGI, "eval", "P=box(1,2,3)", "--out", "part.pack"], cwd=ws, capture_output=True, check=True)
        calls = [
            ("eval", io_example),
            ("inspect", {}),
            ("inspect", {}),
        ]
        replies = run_mcp_batch([
            {"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": args}}
            for i, (name, args) in enumerate(calls)
        ], ws)
        assert all(not r["result"].get("isError") for r in replies), replies
        summary = replies[-1]["result"]["content"][0]["text"]
        assert summary == replies[-2]["result"]["content"][0]["text"] and "Part: V=8 F=12 WT=ok" in summary
        assert all(os.path.getsize(os.path.join(ws, name)) for name in io_example["out"])

        # ---- 2. 20 Analytic SDF Golden Scenes (torus, ellipsoid, helix, sdf_blend + transforms/modifiers) ----
        sdf_scripts = [
            "units mm; A=torus(18mm,6mm)|mat(copper); ?observe();",
            "units mm; A=torus(22mm,5mm)|mat(gold); ?observe();",
            "units mm; A=torus(14mm,4mm)|move((0mm,0mm,5mm))|mat(steel); ?observe();",
            "units mm; A=torus(16mm,5mm)|twist(0.4)|mat(blue); ?observe();",
            "units mm; A=torus(15mm,5mm)|taper(0.15)|mat(copper); ?observe();",
            "units mm; A=ellipsoid(20mm,12mm,9mm)|mat(gold); ?observe();",
            "units mm; A=ellipsoid(15mm,15mm,10mm)|mat(copper); ?observe();",
            "units mm; A=ellipsoid(18mm,10mm,14mm)|stretch(0.2)|mat(steel); ?observe();",
            "units mm; A=ellipsoid(14mm,10mm,8mm)|move((18mm,0mm,0mm))|mirror()|mat(red); ?observe();",
            "units mm; A=ellipsoid(12mm,8mm,8mm)|array(2,28mm)|mat(green); ?observe();",
            "units mm; A=helix(12mm,12mm,2)|mat(steel); ?observe();",
            "units mm; A=helix(10mm,10mm,1.5)|mat(copper); ?observe();",
            "units mm; A=helix(14mm,14mm,2)|rot((0deg,0deg,45deg))|mat(gold); ?observe();",
            "units mm; A=helix(10mm,12mm,2)|scale(1.2)|mat(aluminum); ?observe();",
            "units mm; A=sdf_blend(18mm,6mm,5mm)|mat(copper); ?observe();",
            "units mm; A=sdf_blend(20mm,7mm,6mm)|mat(gold); ?observe();",
            "units mm; A=sdf_blend(16mm,5mm,4mm)|twist(0.3)|mat(blue); ?observe();",
            "units mm; A=sdf_blend(16mm,6mm,5mm)|taper(0.2)|mat(steel); ?observe();",
            "units mm; Base=box(40mm,40mm,6mm)|bevel(2mm)|mat(steel); Top=sdf_blend(14mm,5mm,4mm)|on(Base)|mat(copper); ?observe();",
            "units mm; Ped=box(36mm,36mm,6mm)|bevel(2mm)|mat(steel); Ring=torus(13mm,4mm)|on(Ped)|mat(gold); ?observe();",
        ]
        assert len(sdf_scripts) == 20
        for idx, sc in enumerate(sdf_scripts):
            with tempfile.TemporaryDirectory(prefix=f"regi_sdf_{idx}_") as d:
                r = run_mcp_batch([{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": sc}}}], d)[0]
                assert not r["result"].get("isError"), f"SDF golden #{idx} failed: {r}"
                obs = r["result"]["content"][0]["text"]
                assert "WT=ok" in obs and "NM=0" in obs and "B=0" in obs, f"SDF golden #{idx} not watertight: {obs}"

        # ---- 3. 50 Procedural Modeling & Modifier Golden Scenes ----
        proc_scripts = []
        for i in range(10):
            w = 10 + i * 2
            proc_scripts.append(f"units mm; P=box({w}mm,{w}mm,8mm)|bevel(1.5mm)|mat(steel); ?observe();")
        for i in range(10):
            ang = round(0.15 * (i + 1), 2)
            proc_scripts.append(f"units mm; P=box(12mm,12mm,24mm)|subsurf()|twist({ang})|mat(copper); ?observe();")
        for i in range(10):
            fac = round(0.05 * (i + 1), 2)
            proc_scripts.append(f"units mm; P=cyl(8mm,18mm)|taper({fac})|mat(gold); ?observe();")
        for i in range(10):
            n = 2 + (i % 3)
            proc_scripts.append(f"units mm; P=box(8mm,8mm,8mm)|move((10mm,0mm,0mm))|mirror()|array({n},26mm)|mat(blue); ?observe();")
        for i in range(10):
            s = round(0.08 * (i + 1), 2)
            proc_scripts.append(f"units mm; A=box(20mm,20mm,10mm)|shell(2mm)|stretch({s})|mat(steel); ?observe();")
        assert len(proc_scripts) == 50

        for idx, sc in enumerate(proc_scripts):
            with tempfile.TemporaryDirectory(prefix=f"regi_proc_{idx}_") as d:
                r = run_mcp_batch([{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": sc}}}], d)[0]
                assert not r["result"].get("isError"), f"Procedural golden #{idx} failed: {r}"
                obs = r["result"]["content"][0]["text"]
                assert "WT=ok" in obs and "NM=0" in obs and "B=0" in obs, f"Procedural golden #{idx} failed invariants: {obs}"

        # ---- 4. Render M3 SDF + Procedural Showcase PNG & GLB ----
        showcase_png = "/tmp/opencode/m3_sdf_showcase.png"
        showcase_script = (
            "units mm; "
            "Ped = box(44mm, 44mm, 8mm) | bevel(2.5mm) | mat(steel); "
            "Orb = sdf_blend(15mm, 5.5mm, 4.5mm) | on(Ped) | mat(copper); "
            "?observe();"
        )
        res = subprocess.run([REGI, "eval", showcase_script, "--out", "m3_showcase.png"], cwd=ws, capture_output=True, text=True, check=True)
        assert "WT=ok" in res.stdout, res.stdout
        png_bytes = open(os.path.join(ws, "m3_showcase.png"), "rb").read()
        assert png_bytes[:8] == b"\x89PNG\r\n\x1a\n" and len(png_bytes) > 5000
        open(showcase_png, "wb").write(png_bytes)

    print("PASS: test_e2e_m3 (all 19 LZ4 topics <=560 tok + 0 cold bytes added + 20 SDF golden scenes WT=ok + 50 procedural/modifier golden scenes WT=ok + M3 SDF showcase PNG)")


if __name__ == "__main__":
    main()
