#!/usr/bin/env python3
"""End-to-end verification of Regigigas Hardened HTTP/1.1 + RFC 6455 WebSocket Live Studio Preview."""
import base64
import hashlib
import json
import os
import socket
import struct
import subprocess
import tempfile
import time

BIN = os.path.abspath("./regigigas")
WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def http_req(port, path, headers=None, include_default_host=True):
    s = socket.create_connection(("127.0.0.1", port), timeout=3.0)
    hdrs = {"Host": f"127.0.0.1:{port}"} if include_default_host else {}
    if headers:
        hdrs.update(headers)
    req = f"GET {path} HTTP/1.1\r\n" + "".join(f"{k}: {v}\r\n" for k, v in hdrs.items()) + "\r\n"
    s.sendall(req.encode("ascii"))
    chunks = []
    while True:
        b = s.recv(65536)
        if not b:
            break
        chunks.append(b)
    s.close()
    raw = b"".join(chunks)
    head, _, body = raw.partition(b"\r\n\r\n")
    status_line = head.split(b"\r\n", 1)[0].decode("ascii", "replace")
    code = int(status_line.split()[1])
    return code, head, body


def ws_connect(port, path="/ws", extra_headers=None):
    s = socket.create_connection(("127.0.0.1", port), timeout=5.0)
    key = base64.b64encode(os.urandom(16)).decode("ascii")
    expected_accept = base64.b64encode(hashlib.sha1((key + WS_GUID).encode("ascii")).digest()).decode("ascii")
    hdrs = {
        "Host": f"127.0.0.1:{port}",
        "Upgrade": "websocket",
        "Connection": "Upgrade",
        "Sec-WebSocket-Key": key,
        "Sec-WebSocket-Version": "13",
    }
    if extra_headers:
        hdrs.update(extra_headers)
    req = f"GET {path} HTTP/1.1\r\n" + "".join(f"{k}: {v}\r\n" for k, v in hdrs.items()) + "\r\n"
    s.sendall(req.encode("ascii"))
    buf = b""
    while b"\r\n\r\n" not in buf:
        c = s.recv(4096)
        assert c, "EOF during WS upgrade"
        buf += c
    head, _, rest = buf.partition(b"\r\n\r\n")
    head_txt = head.decode("ascii")
    assert "101 Switching Protocols" in head_txt, f"Expected 101, got: {head_txt}"
    assert f"Sec-WebSocket-Accept: {expected_accept}" in head_txt, f"Bad accept key: {head_txt}"
    return s, rest


def ws_recv_exact(sock, buf, n):
    while len(buf) < n:
        c = sock.recv(65536)
        assert c, "Unexpected EOF on WS socket"
        buf += c
    return buf[:n], buf[n:]


def ws_recv_frame(sock, buf):
    hdr, buf = ws_recv_exact(sock, buf, 2)
    b0, b1 = hdr[0], hdr[1]
    opcode = b0 & 0x0F
    masked = (b1 & 0x80) != 0
    assert not masked, "Server->client WS frames must not be masked"
    plen = b1 & 0x7F
    if plen == 126:
        ext, buf = ws_recv_exact(sock, buf, 2)
        plen = struct.unpack("!H", ext)[0]
    elif plen == 127:
        ext, buf = ws_recv_exact(sock, buf, 8)
        plen = struct.unpack("!Q", ext)[0]
    payload, buf = ws_recv_exact(sock, buf, plen)
    return opcode, payload, buf


def ws_recv_binary(sock, buf):
    """Receive next binary (opcode=2) frame, collecting any interleaved text HUD JSON frames."""
    huds = []
    while True:
        op, pay, buf = ws_recv_frame(sock, buf)
        if op == 1:
            huds.append(json.loads(pay.decode("utf-8")))
        elif op == 2:
            return pay, buf, huds
        else:
            raise AssertionError(f"Unexpected WS opcode {op}")


def ws_encode_client_frame(opcode, payload_bytes):
    mask = os.urandom(4)
    hdr = bytearray([0x80 | opcode])
    if len(payload_bytes) < 126:
        hdr.append(0x80 | len(payload_bytes))
    else:
        hdr.append(0x80 | 126)
        hdr.extend(struct.pack("!H", len(payload_bytes)))
    hdr.extend(mask)
    masked = bytes(b ^ mask[i & 3] for i, b in enumerate(payload_bytes))
    return bytes(hdr) + masked


def ws_send_text(sock, text):
    sock.sendall(ws_encode_client_frame(0x1, text.encode("utf-8")))


def decode_preview_packet(payload, expected_codec=1):
    assert len(payload) > 30, f"Packet too short: {len(payload)}"
    rev_id, job_id, frame_id, x, y, w, h, codec, flags = struct.unpack("<QQIHHHHBB", payload[:30])
    img = payload[30:]
    assert (x, y, w, h, codec) == (0, 0, 512, 512, expected_codec), (
        f"Bad header geometry/codec: {(x, y, w, h, codec)} != expected codec {expected_codec}"
    )
    if codec == 1:
        assert img[:8] == b"\x89PNG\r\n\x1a\n", "Bad PNG magic"
        assert b"IEND" in img[-16:], "Missing PNG IEND"
    elif codec == 2:
        assert img[:4] == b"qoif", f"Bad QOI magic: {img[:4]!r}"
        qw, qh, qch, qcs = struct.unpack("!IIBB", img[4:14])
        assert (qw, qh, qch, qcs) == (512, 512, 4, 0), f"Bad QOI header: {(qw, qh, qch, qcs)}"
        assert img[-8:] == b"\x00\x00\x00\x00\x00\x00\x00\x01", "Missing QOI end marker"
    return {
        "rev": rev_id,
        "job": job_id,
        "frame": frame_id,
        "codec": codec,
        "scrub": flags & 1,
        "mode": (flags >> 1) & 7,
        "png": img,
        "img": img,
    }


def wait_port(port):
    for _ in range(50):
        try:
            code, _, _ = http_req(port, "/health")
            if code == 200:
                return
        except OSError:
            time.sleep(0.05)
    raise RuntimeError(f"Preview HTTP port {port} did not become ready")


def mcp_send(proc, obj):
    proc.stdin.write((json.dumps(obj) + "\n").encode("utf-8"))
    proc.stdin.flush()
    line = proc.stdout.readline().decode("utf-8")
    assert line, "MCP EOF"
    return json.loads(line)


def run_tests():
    with tempfile.TemporaryDirectory(prefix="regi_m2b_") as tmp:
        # 1. Start MCP server with --preview-http 18765
        port = 18765
        proc = subprocess.Popen(
            [BIN, "mcp", "--preview-http", str(port)],
            cwd=tmp,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        try:
            wait_port(port)

            # 2. HTTP /health, /, 404, and strict Host/Origin hardening (403 Forbidden)
            code, _, body = http_req(port, "/health")
            assert code == 200 and b'"ok":true' in body, f"Bad /health: {code} {body}"

            code, _, body = http_req(port, "/")
            assert code == 200 and b"<canvas" in body and b"dqoi" in body and len(body) < 8192, (
                f"Bad /: {code} len={len(body)}"
            )

            code, _, _ = http_req(port, "/nope")
            assert code == 404, f"Expected 404, got {code}"

            code, _, _ = http_req(port, "/health", headers={"Host": "evil.example.com"})
            assert code == 403, f"Expected 403 for evil Host, got {code}"

            code, _, _ = http_req(port, "/health", headers={"Host": "localhost.evil.com"})
            assert code == 403, f"Expected 403 for localhost.evil.com Host, got {code}"

            code, _, _ = http_req(port, "/health", include_default_host=False)
            assert code == 403, f"Expected 403 for missing Host, got {code}"

            code, _, _ = http_req(port, "/ws", headers={"Origin": "https://evil.example.com"})
            assert code == 403, f"Expected 403 for evil Origin on /ws, got {code}"

            # 3. Connect RFC 6455 WebSocket client (with valid localhost Origin) -> receive initial r0 Quad PNG frame!
            ws, buf = ws_connect(port, extra_headers={"Origin": f"http://localhost:{port}"})
            op, pay, buf = ws_recv_frame(ws, buf)
            assert op == 2, f"Expected binary frame, got opcode {op}"
            p0 = decode_preview_packet(pay, expected_codec=1)
            assert p0["rev"] == 0 and p0["scrub"] == 0 and p0["mode"] == 4, p0

            # 4. Run MCP eval r1 -> verify live pushed HUD telemetry JSON + WS binary frame for r1!
            r1 = mcp_send(proc, {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
                "name": "eval",
                "arguments": {"src": "units mm; Base = box(20mm, 20mm, 6mm);"},
            }})
            assert r1["id"] == 1 and not r1["result"].get("isError"), r1
            pay, buf, huds1 = ws_recv_binary(ws, buf)
            p1 = decode_preview_packet(pay, expected_codec=1)
            assert p1["rev"] == 1 and p1["scrub"] == 0 and p1["png"] != p0["png"], p1
            assert any(h.get("type") == "hud" and h.get("rev") == 1 for h in huds1), (
                f"Expected HUD telemetry frame for r1, got: {huds1}"
            )

            # 5. Run MCP eval r2 -> verify live pushed HUD + WS frame for r2!
            r2 = mcp_send(proc, {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {
                "name": "eval",
                "arguments": {"src": "Boss = cyl(5mm, 10mm) | on(Base);"},
            }})
            assert r2["id"] == 2 and not r2["result"].get("isError"), r2
            pay, buf, huds2 = ws_recv_binary(ws, buf)
            p2 = decode_preview_packet(pay, expected_codec=1)
            assert p2["rev"] == 2 and p2["png"] != p1["png"], p2
            assert any(h.get("type") == "hud" and h.get("rev") == 2 for h in huds2), huds2

            # 6. Scrub viewer back to r1!
            ws_send_text(ws, json.dumps({"cmd": "scrub", "rev": 1}))
            pay, buf, _ = ws_recv_binary(ws, buf)
            ps = decode_preview_packet(pay, expected_codec=1)
            assert ps["rev"] == 1 and ps["scrub"] == 1 and ps["png"] == p1["png"], ps

            # 7. Commit r3 while viewer is scrubbed at r1 -> viewer must NOT jump away from r1!
            r3 = mcp_send(proc, {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {
                "name": "eval",
                "arguments": {"src": "Cap = box(8mm, 8mm, 4mm) | on(Boss);"},
            }})
            assert r3["id"] == 3 and not r3["result"].get("isError"), r3
            ws.settimeout(0.25)
            try:
                extra = ws.recv(64)
                raise AssertionError(f"Scrubbed client unexpectedly received pushed bytes: {len(extra)}")
            except socket.timeout:
                pass
            ws.settimeout(5.0)

            # 8. Return to LIVE -> immediately receives r3!
            ws_send_text(ws, json.dumps({"cmd": "live"}))
            pay, buf, _ = ws_recv_binary(ws, buf)
            p3 = decode_preview_packet(pay, expected_codec=1)
            assert p3["rev"] == 3 and p3["scrub"] == 0 and p3["png"] != p2["png"], p3

            # 9. Switch view mode to 0 (Iso) -> receives mode=0 frame!
            ws_send_text(ws, json.dumps({"cmd": "view", "mode": 0}))
            pay, buf, _ = ws_recv_binary(ws, buf)
            pv = decode_preview_packet(pay, expected_codec=1)
            assert pv["rev"] == 3 and pv["mode"] == 0 and pv["png"] != p3["png"], pv

            # 10. Per-quadrant workspace command (Q1 -> Wireframe ws=1) + Preset 2 (Agent Diff) + Cam orbit + Solo!
            ws_send_text(ws, json.dumps({"cmd": "quad", "q": 1, "ws": 1, "src": 0}))
            pay, buf, _ = ws_recv_binary(ws, buf)
            pq = decode_preview_packet(pay, expected_codec=1)
            assert pq["rev"] == 3 and pq["mode"] == 4 and pq["png"] != p3["png"], pq

            ws_send_text(ws, json.dumps({"cmd": "preset", "id": 2}))
            pay, buf, _ = ws_recv_binary(ws, buf)
            pd = decode_preview_packet(pay, expected_codec=1)
            assert pd["rev"] == 3 and pd["mode"] == 4 and pd["png"] != pq["png"], pd

            ws_send_text(ws, json.dumps({"cmd": "cam", "q": 0, "dyaw": 25, "dpitch": 10, "dzoom": 2}))
            pay, buf, _ = ws_recv_binary(ws, buf)
            pc = decode_preview_packet(pay, expected_codec=1)
            assert pc["rev"] == 3 and pc["mode"] == 4 and pc["png"] != pd["png"], pc

            ws_send_text(ws, json.dumps({"cmd": "layout", "solo": 0, "sync": 3}))
            pay, buf, _ = ws_recv_binary(ws, buf)
            pl = decode_preview_packet(pay, expected_codec=1)
            assert pl["rev"] == 3 and pl["mode"] == 4 and pl["png"] != pc["png"], pl

            # 11. Switch codec to QOI (codec=2) -> verify valid qoif binary frame with header codec==2!
            ws_send_text(ws, json.dumps({"cmd": "codec", "codec": 2}))
            pay, buf, _ = ws_recv_binary(ws, buf)
            pqoi = decode_preview_packet(pay, expected_codec=2)
            assert pqoi["rev"] == 3 and pqoi["codec"] == 2 and pqoi["mode"] == 4, pqoi

            # 12. Pipelined WS RX frames: send PING + JSON command in a single write -> PONG + QOI frame!
            pipelined = (
                ws_encode_client_frame(0x9, b"ping-42")
                + ws_encode_client_frame(0x1, json.dumps({"cmd": "layout", "solo": -1, "sync": 0}).encode("utf-8"))
            )
            ws.sendall(pipelined)
            op_p, pay_p, buf = ws_recv_frame(ws, buf)
            assert op_p == 0xA and pay_p == b"ping-42", f"Expected PONG 'ping-42', got op={op_p} pay={pay_p!r}"
            pay, buf, _ = ws_recv_binary(ws, buf)
            pqoi2 = decode_preview_packet(pay, expected_codec=2)
            assert pqoi2["rev"] == 3 and pqoi2["codec"] == 2 and pqoi2["img"] != pqoi["img"], pqoi2

            # 13. Deduplicated frame cache: second WS client on initial connect gets exact cached r3 Quad PNG + initial HUD!
            ws2, buf2 = ws_connect(port)
            op2, pay2, buf2 = ws_recv_frame(ws2, buf2)
            assert op2 == 2
            p2_init = decode_preview_packet(pay2, expected_codec=1)
            assert p2_init["rev"] == 3 and p2_init["png"] == p3["png"], "Cache hit should match r3 Classic Quad PNG"
            op2_h, pay2_h, buf2 = ws_recv_frame(ws2, buf2)
            assert op2_h == 1, f"Expected initial HUD text frame on /ws connect, got opcode {op2_h}"
            hud2_init = json.loads(pay2_h.decode("utf-8"))
            assert hud2_init.get("type") == "hud" and hud2_init.get("rev") == 3, hud2_init
            ws2.close()

            ws.close()
        finally:
            proc.stdin.close()
            rc = proc.wait(timeout=5)
            assert rc == 0, f"MCP preview process exited with {rc}"

    # 14. Constant-time Bearer token & ?token= query-param auth test (--preview-token)
    with tempfile.TemporaryDirectory(prefix="regi_m2b_auth_") as tmp:
        port_auth = 18766
        proc = subprocess.Popen(
            [BIN, "mcp", "--preview-http", str(port_auth), "--preview-token", "tok-regigigas-42"],
            cwd=tmp,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        try:
            time.sleep(0.15)
            code, _, _ = http_req(port_auth, "/health")
            assert code == 401, f"Missing token must be 401, got {code}"
            code, _, _ = http_req(port_auth, "/health", headers={"Authorization": "Bearer wrong-token-0000"})
            assert code == 401, f"Wrong token must be 401, got {code}"
            code, _, body = http_req(port_auth, "/health", headers={"Authorization": "Bearer tok-regigigas-42"})
            assert code == 200 and b'"ok":true' in body, f"Valid token failed: {code} {body}"

            # GET /?token= query-param auth for real browser navigation
            code, _, _ = http_req(port_auth, "/")
            assert code == 401, f"Missing token on / must be 401, got {code}"
            code, _, _ = http_req(port_auth, "/?token=wrong-token-0000")
            assert code == 401, f"Wrong /?token= must be 401, got {code}"
            code, _, body = http_req(port_auth, "/?token=tok-regigigas-42")
            assert code == 200 and b"<canvas" in body, f"Valid /?token= failed: {code} len={len(body)}"

            # /ws?token= query-param auth + initial HUD frame
            code, _, _ = http_req(port_auth, "/ws?token=wrong-token-0000")
            assert code == 401, f"Wrong ?token= must be 401, got {code}"
            ws_tok, buf_tok = ws_connect(port_auth, path="/ws?token=tok-regigigas-42")
            op, pay, buf_tok = ws_recv_frame(ws_tok, buf_tok)
            assert op == 2
            decode_preview_packet(pay, expected_codec=1)
            op_h, pay_h, buf_tok = ws_recv_frame(ws_tok, buf_tok)
            assert op_h == 1, f"Expected initial HUD text frame on /ws?token= connect, got opcode {op_h}"
            hud_tok = json.loads(pay_h.decode("utf-8"))
            assert hud_tok.get("type") == "hud" and hud_tok.get("rev") == 0, hud_tok
            ws_tok.close()
        finally:
            proc.stdin.close()
            assert proc.wait(timeout=5) == 0

    # 15. Zero-Token MCP Stdio Invariance Gate: preview OFF vs preview ON must be BYTE-IDENTICAL!
    script = "\n".join([
        json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2024-11-05"}}),
        json.dumps({"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}}),
        json.dumps({"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "eval", "arguments": {"src": "units mm; B = box(10mm,10mm,10mm);"}}}),
        json.dumps({"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "inspect", "arguments": {"topic": "scene"}}}),
    ]) + "\n"

    with tempfile.TemporaryDirectory(prefix="regi_inv_off_") as d_off, tempfile.TemporaryDirectory(prefix="regi_inv_on_") as d_on:
        out_off = subprocess.run([BIN, "mcp"], cwd=d_off, input=script.encode(), capture_output=True, check=True)
        out_on = subprocess.run([BIN, "mcp", "--preview-http", "18767"], cwd=d_on, input=script.encode(), capture_output=True, check=True)
        assert out_off.stdout == out_on.stdout, f"MCP stdout diverged!\nOFF:\n{out_off.stdout}\nON:\n{out_on.stdout}"
        assert out_off.stderr == b"" and out_on.stderr == b"", f"Unexpected stderr: {out_on.stderr}"

    print("PASS: test_e2e_preview_http (HTTP/1.1 + strict Host/Origin 403 + Bearer/?token= ct_eq + RFC 6455 pipelined WS + QOI/PNG + 4-quad workspaces/presets/cam/solo + frame cache + HUD telemetry + zero-token MCP stdio)")


if __name__ == "__main__":
    run_tests()
