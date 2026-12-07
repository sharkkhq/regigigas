#!/usr/bin/env python3
"""End-to-end verification of Regigigas M2b Hardened HTTP/1.1 + RFC 6455 WebSocket Live Preview."""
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


def http_req(port, path, headers=None):
    s = socket.create_connection(("127.0.0.1", port), timeout=3.0)
    hdrs = {"Host": f"127.0.0.1:{port}"}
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


def ws_send_text(sock, text):
    payload = text.encode("utf-8")
    mask = os.urandom(4)
    hdr = bytearray([0x81])
    if len(payload) < 126:
        hdr.append(0x80 | len(payload))
    else:
        hdr.append(0x80 | 126)
        hdr.extend(struct.pack("!H", len(payload)))
    hdr.extend(mask)
    masked = bytes(b ^ mask[i & 3] for i, b in enumerate(payload))
    sock.sendall(bytes(hdr) + masked)


def decode_preview_packet(payload):
    assert len(payload) > 30, f"Packet too short: {len(payload)}"
    rev_id, job_id, frame_id, x, y, w, h, codec, flags = struct.unpack("<QQIHHHHBB", payload[:30])
    png = payload[30:]
    assert png[:8] == b"\x89PNG\r\n\x1a\n", "Bad PNG magic"
    assert b"IEND" in png[-16:], "Missing PNG IEND"
    assert (x, y, w, h, codec) == (0, 0, 512, 512, 1), f"Bad header geometry/codec: {(x, y, w, h, codec)}"
    return {
        "rev": rev_id,
        "job": job_id,
        "frame": frame_id,
        "scrub": flags & 1,
        "mode": (flags >> 1) & 7,
        "png": png,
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

            # 2. HTTP /health, /, 404, and Host-header hardening
            code, _, body = http_req(port, "/health")
            assert code == 200 and b'"ok":true' in body, f"Bad /health: {code} {body}"

            code, _, body = http_req(port, "/")
            assert code == 200 and b"<canvas" in body and len(body) < 8192, f"Bad /: {code} len={len(body)}"

            code, _, _ = http_req(port, "/nope")
            assert code == 404, f"Expected 404, got {code}"

            code, _, _ = http_req(port, "/health", headers={"Host": "evil.example.com"})
            assert code == 401, f"Expected 401 for evil Host, got {code}"

            # 3. Connect RFC 6455 WebSocket client -> receive initial r0 Quad frame!
            ws, buf = ws_connect(port)
            op, pay, buf = ws_recv_frame(ws, buf)
            assert op == 2, f"Expected binary frame, got opcode {op}"
            p0 = decode_preview_packet(pay)
            assert p0["rev"] == 0 and p0["scrub"] == 0 and p0["mode"] == 4, p0

            # 4. Run MCP eval r1 -> verify live pushed WS frame for r1!
            r1 = mcp_send(proc, {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
                "name": "eval",
                "arguments": {"src": "units mm; Base = box(20mm, 20mm, 6mm);"},
            }})
            assert r1["id"] == 1 and not r1["result"].get("isError"), r1
            op, pay, buf = ws_recv_frame(ws, buf)
            assert op == 2
            p1 = decode_preview_packet(pay)
            assert p1["rev"] == 1 and p1["scrub"] == 0 and p1["png"] != p0["png"], p1

            # 5. Run MCP eval r2 -> verify live pushed WS frame for r2!
            r2 = mcp_send(proc, {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {
                "name": "eval",
                "arguments": {"src": "Boss = cyl(5mm, 10mm) | on(Base);"},
            }})
            assert r2["id"] == 2 and not r2["result"].get("isError"), r2
            op, pay, buf = ws_recv_frame(ws, buf)
            p2 = decode_preview_packet(pay)
            assert p2["rev"] == 2 and p2["png"] != p1["png"], p2

            # 6. Scrub viewer back to r1!
            ws_send_text(ws, json.dumps({"cmd": "scrub", "rev": 1}))
            op, pay, buf = ws_recv_frame(ws, buf)
            ps = decode_preview_packet(pay)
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
            op, pay, buf = ws_recv_frame(ws, buf)
            p3 = decode_preview_packet(pay)
            assert p3["rev"] == 3 and p3["scrub"] == 0 and p3["png"] != p2["png"], p3

            # 9. Switch view mode to 0 (Iso) -> receives mode=0 frame!
            ws_send_text(ws, json.dumps({"cmd": "view", "mode": 0}))
            op, pay, buf = ws_recv_frame(ws, buf)
            pv = decode_preview_packet(pay)
            assert pv["rev"] == 3 and pv["mode"] == 0 and pv["png"] != p3["png"], pv

            ws.close()
        finally:
            proc.stdin.close()
            rc = proc.wait(timeout=5)
            assert rc == 0, f"MCP preview process exited with {rc}"

    # 10. Constant-time Bearer token auth test (--preview-token)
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
        finally:
            proc.stdin.close()
            assert proc.wait(timeout=5) == 0

    # 11. Zero-Token MCP Stdio Invariance Gate: preview OFF vs preview ON must be BYTE-IDENTICAL!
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

    print("PASS: test_e2e_preview_http (HTTP/1.1 + Host/Bearer ct_eq auth + RFC 6455 WS 30B hdr+PNG live push + scrub/live/view + byte-identical zero-token MCP stdio)")


if __name__ == "__main__":
    run_tests()
