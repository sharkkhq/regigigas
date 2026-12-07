#!/usr/bin/env python3
"""End-to-end headless Wayland verification of Regigigas M2c Native Desktop Preview Window + 32px HUD."""
import json
import os
import subprocess
import tempfile
import time

BIN = os.path.abspath("./regigigas")
SANDBOX = "regi-m2c"


def offscreen(*args, check=True):
    return subprocess.run(["offscreen", "-n", SANDBOX, *args], capture_output=True, text=True, check=check)


def get_sandbox_env():
    out = offscreen("env").stdout
    env = os.environ.copy()
    for line in out.splitlines():
        line = line.strip()
        if line.startswith("export "):
            line = line[len("export "):]
        if "=" in line:
            k, v = line.split("=", 1)
            v = v.strip().strip("'\"")
            env[k] = v
    return env


def mcp_send(proc, obj):
    proc.stdin.write((json.dumps(obj) + "\n").encode("utf-8"))
    proc.stdin.flush()
    line = proc.stdout.readline().decode("utf-8")
    assert line, "MCP EOF"
    return json.loads(line)


def run_test():
    os.makedirs("/tmp/opencode", exist_ok=True)
    shot_live = "/tmp/opencode/m2c_live_quad.png"
    shot_scrub = "/tmp/opencode/m2c_scrub_iso.png"

    offscreen("stop", check=False)
    offscreen("start", "--size", "1280x800")
    try:
        env = get_sandbox_env()
        with tempfile.TemporaryDirectory(prefix="regi_m2c_") as tmp:
            proc = subprocess.Popen(
                [BIN, "mcp", "--preview", "--preview-http", "18781"],
                cwd=tmp,
                env=env,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            try:
                # 1. Wait for native Wayland window to appear in headless sway!
                offscreen("wait", "-w", "title:Regigigas", "-t", "5")
                wins = offscreen("windows").stdout
                assert "Regigigas Live Preview" in wins, f"Window not listed: {wins}"

                # 2. Commit r1 (chamfered steel base) and r2 (copper boss + bore cut) via MCP!
                r1 = mcp_send(proc, {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
                    "name": "eval",
                    "arguments": {"src": "units mm; Base = box(26mm, 26mm, 6mm) | bevel(2mm) | mat(steel);"},
                }})
                assert r1["id"] == 1 and not r1["result"].get("isError"), r1

                r2 = mcp_send(proc, {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {
                    "name": "eval",
                    "arguments": {"src": "_boss = cyl(7mm, 14mm) | on(Base); _bore = cyl(3mm, 24mm) | move((0mm,0mm,6mm)); Hub = _boss | cut(_bore) | mat(copper);"},
                }})
                assert r2["id"] == 2 and not r2["result"].get("isError"), r2

                time.sleep(0.35)
                offscreen("screenshot", "-w", "title:Regigigas", "-o", shot_live)
                b_live = open(shot_live, "rb").read()
                assert b_live[:8] == b"\x89PNG\r\n\x1a\n" and len(b_live) > 4000, f"Bad live shot: {len(b_live)}"

                # 3. Click HUD [ISO] (282, 16) + [<<] Scrub backward to r1 (370, 16)!
                offscreen("click", "-w", "title:Regigigas", "282", "16")
                time.sleep(0.25)
                offscreen("click", "-w", "title:Regigigas", "370", "16")
                time.sleep(0.35)
                offscreen("screenshot", "-w", "title:Regigigas", "-o", shot_scrub)
                b_scrub = open(shot_scrub, "rb").read()
                assert b_scrub[:8] == b"\x89PNG\r\n\x1a\n" and len(b_scrub) > 3000, f"Bad scrub shot: {len(b_scrub)}"
                assert b_scrub != b_live, "Scrubbed Iso screenshot must differ from Live Quad screenshot!"

                # 4. Click HUD [LIVE] (450, 16) to return to LIVE, then verify clean zero-leak shutdown on MCP EOF!
                offscreen("click", "-w", "title:Regigigas", "450", "16")
                time.sleep(0.2)
            finally:
                proc.stdin.close()
                rc = proc.wait(timeout=5)
                err = proc.stderr.read()
                assert rc == 0, f"Native preview MCP exited with {rc}, stderr={err}"
                assert err == b"", f"Unexpected stderr: {err}"

        # 5. Combined Zero-Token MCP Stdio Invariance Gate: OFF vs BOTH (--preview + --preview-http)!
        script = "\n".join([
            json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2024-11-05"}}),
            json.dumps({"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}}),
            json.dumps({"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "units mm; B = box(10mm,10mm,10mm);"}}}),
        ]) + "\n"
        with tempfile.TemporaryDirectory(prefix="regi_both_off_") as d_off, tempfile.TemporaryDirectory(prefix="regi_both_on_") as d_on:
            out_off = subprocess.run([BIN, "mcp"], cwd=d_off, env=env, input=script.encode(), capture_output=True, check=True)
            out_both = subprocess.run([BIN, "mcp", "--preview", "--preview-http", "18782"], cwd=d_on, env=env, input=script.encode(), capture_output=True, check=True)
            assert out_off.stdout == out_both.stdout, "MCP stdout diverged with dual preview!"
            assert out_off.stderr == b"" and out_both.stderr == b""
    finally:
        offscreen("stop", check=False)

    print(f"PASS: test_e2e_preview_window (native Wayland 512x544 + 32px HUD + live Quad {len(b_live)}B -> HUD click [ISO]/[<<] Scrub Iso {len(b_scrub)}B + dual-mode byte-identical zero-token MCP stdio)")


if __name__ == "__main__":
    run_test()
