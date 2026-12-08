// src/l7_runtime/preview/browser.asm — Layer 7: Hardened Non-Blocking HTTP/1.1 + RFC 6455 WebSocket Live Viewport
// Dependencies: src/l0_abi/core.asm, src/l2_core/store.asm, src/l4_render/studio.asm, src/l5_lang/eval.asm,
//               src/l7_runtime/preview/events.asm, std/{mem,str,json}.asm, std/net/{http,ws}.asm,
//               std/os/{linux,linux_proc,epoll_linux,net_linux,thread_linux}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Security & Hardening:
//   - Loopback default (127.0.0.1:<port>); Host validation; optional constant-time Bearer token (mem.ct_eq).
//   - Hard caps: <= 8 concurrent clients, <= 8 KiB HTTP headers, <= 64 KiB WS frames, RFC 6455 masking enforced.
//   - Zero-leak bounded ViewerLease per WS client (<= 2 pinned Revisions, released idempotently on close/shutdown).
//   - Frozen 30-byte LE binary WS frame header + Studio 512x512 PNG payload.

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/store.asm" as store
import "src/l4_render/studio.asm" as studio
import "src/l5_lang/eval.asm" as ev
import "src/l7_runtime/preview/events.asm" as pev
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as str
import "std/atomic.asm" as atom
import "std/json.asm" as js
import "std/net/http.asm" as http
import "std/net/ws.asm" as ws
import "std/os/linux.asm" as linux
import "std/os/epoll_linux.asm" as epl
import "std/os/net_linux.asm" as net
import "std/os/thread_linux.asm" as thr

if_arch x86
    bits 64
end

// ---- Constants ----
BRW_MAX_CLIENTS     = 8
BRW_MAX_HDR         = 8192
BRW_MAX_WS_FRAME    = 65536
BRW_IPV4_LOOPBACK   = 0x0100007F        // 127.0.0.1 in network byte order
BRW_WS_HDR_LEN      = 30                // Frozen 30-byte LE binary header
BRW_CODEC_PNG       = 1

BRW_CL_FREE         = 0
BRW_CL_HTTP         = 1
BRW_CL_WS           = 2

// Epoll user_data tags
BRW_TAG_LISTEN      = 1
BRW_TAG_EFD         = 2
BRW_TAG_CLIENT_BASE = 16                // 16 + slot_idx (0..7)

// Workspace mmap layout (2 MiB = 2,097,152 B):
//   [0 .. 1024):         BrwClient[8] (8 * 128 B = 1024 B)
//   [4096 .. 69632):     Per-client recv buffers (8 * 8192 = 65536 B)
//   [73728 .. 729088):   Binary packet scratch (30 B hdr + <= 600 KiB PNG = 655360 B)
//   [729088 .. 1449984): WS encoded frame scratch (720896 B)
//   [1449984 .. 1515520): HTTP response scratch (65536 B)
//   [1572864 .. 1638400): Dedicated 64 KiB thread stack (top = base + 1638400)
BRW_WORK_BYTES      = 1638400
BRW_OFF_CLIENTS     = 0
BRW_OFF_RECV        = 4096
BRW_OFF_PKT         = 73728
BRW_OFF_WS_OUT      = 729088
BRW_OFF_HTTP_OUT    = 1449984
BRW_OFF_STACK_TOP   = 1638400

// ---- Per-Client Connection Slot (128 bytes) ----
struct BrwClient, layout=c
    lease:    u8[64]                    // +0   pev.ViewerLease (<= 2 pinned Revisions!)
    fd:       i32                       // +64  socket fd (-1 if free)
    state:    u32                       // +68  BRW_CL_*
    recv_len: u32                       // +72
    frame_id: u32                       // +76  monotonic binary frame counter
    dirty:    u32                       // +80  1 = needs render & push
    _pad0:    u32                       // +84
    _pad1:    u8[40]                    // +88..127
end
assert BrwClient.SIZE == 128

// ---- Browser Preview Server State (256 bytes, caller-owned) ----
struct BrowserPreview, layout=c
    st:         u64                     // +0   *store.Store
    bus:        u64                     // +8   *pev.PreviewBus
    work_base:  u64                     // +16  1.6 MiB mmap workspace
    token_ptr:  u64                     // +24  optional bearer token ptr (0 = none)
    token_len:  u64                     // +32
    listen_fd:  i32                     // +40
    epfd:       i32                     // +44
    ctid:       u32                     // +48  4-byte aligned thread tid/futex word
    started:    u32                     // +52  1 = background thread running
    port:       u16                     // +56
    _pad0:      u16                     // +58
    active_cnt: u32                     // +60  connected client count
    fb:         u8[96]                  // +64  studio.StudioFb (private to browser thread!)
    _reserved:  u8[96]                  // +160..255
end
assert BrowserPreview.SIZE == 256
assert BrowserPreview.ctid == 48
assert BrowserPreview.fb == 64

// ---- Contracts ----

contract browser_preview_start
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

contract browser_preview_stop
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 384
    stack_net 0
end

contract browser_thread_main
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

// Internal helpers
contract _brw_close_client
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

contract _brw_send_frame
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2048
    stack_net 0
end

contract _brw_handle_http
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2560
    stack_net 0
end

contract _brw_handle_ws
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 3328
    stack_net 0
end

region rodata
s_ct_html:      byte "text/html; charset=utf-8", 0
s_ct_json:      byte "application/json", 0
s_ct_text:      byte "text/plain", 0
s_path_root:    byte "/"
s_path_health:  byte "/health"
s_path_ws:      byte "/ws"
s_hdr_ws_key:   byte "Sec-WebSocket-Key"
s_hdr_auth:     byte "Authorization"
s_hdr_host:     byte "Host"
s_bearer_pre:   byte "Bearer "
s_host_127:     byte "127.0.0.1"
s_host_local:   byte "localhost"

s_body_health:  byte "{\"ok\":true,\"service\":\"regigigas-preview\"}"
s_body_health_end:
s_body_404:     byte "not found"
s_body_401:     byte "unauthorized"
s_body_400:     byte "bad request"
s_body_503:     byte "server busy"

s_k_cmd:        byte "cmd", 0
s_k_mode:       byte "mode", 0
s_k_rev:        byte "rev", 0
s_c_view:       byte "view", 0
s_c_scrub:      byte "scrub", 0
s_c_live:       byte "live", 0

// Embedded < 2.2 KiB HTML5 Canvas Live Viewport (served at GET /)
s_html_index:
    byte "<!doctype html><html><head><meta charset=utf-8><title>Regigigas Live Preview</title><style>body{margin:0;background:#181b20;color:#d8dee9;font:13px monospace;display:flex;flex-direction:column;align-items:center;padding:10px}.hud{display:flex;gap:6px;align-items:center;margin-bottom:8px;flex-wrap:wrap}button{background:#2a303a;color:#e5e9f0;border:1px solid #434c5e;padding:4px 8px;cursor:pointer;font:12px monospace}button:hover{background:#3b4252}canvas{border:1px solid #3b4252;background:#22262c}</style></head><body><div class=hud><span id=st>connecting...</span><button onclick=sv(0)>Iso</button><button onclick=sv(1)>Front</button><button onclick=sv(2)>Right</button><button onclick=sv(3)>Top</button><button onclick=sv(4)>Quad</button><button onclick=sc(-1)>&lt;&lt;</button><button onclick=sc(1)>&gt;&gt;</button><button onclick=sl()>LIVE</button></div><canvas id=c width=512 height=512></canvas><script>const c=document.getElementById('c').getContext('2d'),st=document.getElementById('st');let rev=0,ws;function conn(){ws=new WebSocket((location.protocol=='https:'?'wss://':'ws://')+location.host+'/ws');ws.binaryType='arraybuffer';ws.onopen=()=>{st.textContent='live'};ws.onclose=()=>{st.textContent='reconnecting...';setTimeout(conn,1000)};ws.onmessage=async e=>{if(e.data instanceof ArrayBuffer&&e.data.byteLength>30){const dv=new DataView(e.data);rev=Number(dv.getBigUint64(0,true));const fl=dv.getUint8(29),sc=(fl&1)!=0,md=(fl>>1)&7;st.textContent=(sc?'SCRUB ':'LIVE ')+'r'+rev+' mode='+md;const bm=await createImageBitmap(new Blob([e.data.slice(30)],{type:'image/png'}));c.drawImage(bm,0,0)}}}function sv(m){ws&&ws.send(JSON.stringify({cmd:'view',mode:m}))}function sc(d){ws&&ws.send(JSON.stringify({cmd:'scrub',rev:Math.max(0,rev+d)}))}function sl(){ws&&ws.send(JSON.stringify({cmd:'live'}))}conn();</script></body></html>"
s_html_index_end:
end

region text

// ---- Helper: Close Client & Release Bounded ViewerLease (Zero Leaks!) ----

// _brw_close_client(arg0=*BrowserPreview, arg1=slot_idx)
align 4
_brw_close_client:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, align 16
            let bsrv @ abi.s0, bcl @ abi.s1
            bsrv = a0
            bcl = a1
            bcl <<= 7                    // * 128 (BrwClient.SIZE)
            t0 = mem64[bsrv + BrowserPreview.work_base]
            bcl += t0

            // Release bounded ViewerLease (idempotent, <= 2 pins)
            a0 = bcl
            a1 = mem64[bsrv + BrowserPreview.st]
            invoke pev.viewer_lease_release_all

            t0 = mem32[bcl + BrwClient.state]
            if t0 ~= BRW_CL_FREE then
                a2 = mem32[bcl + BrwClient.fd]
                if a2 >=s 0 then
                    a0 = mem32[bsrv + BrowserPreview.epfd]
                    a1 = sys.EPOLL_CTL_DEL
                    a3 = 0
                    a4 = 0
                    invoke epl.epoll_ctl
                    a0 = mem32[bcl + BrwClient.fd]
                    invoke linux.close
                end
                t0 = -1
                mem32[bcl + BrwClient.fd] = t0:32
                t0 = BRW_CL_FREE
                mem32[bcl + BrwClient.state] = t0:32
                mem32[bcl + BrwClient.recv_len] = t0:32
                mem32[bcl + BrwClient.dirty] = t0:32
                t0 = mem32[bsrv + BrowserPreview.active_cnt]
                if t0 >u 0 then
                    t0 -= 1
                    mem32[bsrv + BrowserPreview.active_cnt] = t0:32
                end
            end
        end
        ret
    end

// ---- Helper: Render Client's Active Revision & Send Frozen 30-Byte Header + PNG WS Binary Frame ----

// _brw_send_frame(arg0=*BrowserPreview, arg1=slot_idx) -> ret0=REGI_OK / REGI_ERR_IO
align 4
_brw_send_frame:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(meshes: u64[64], png_len: u64, pkt_p: u64, ws_p: u64), align 16
            let bsrv @ abi.s0, bcl @ abi.s1, rev @ abi.s2, mcnt @ abi.s3
            bsrv = a0
            bcl = a1
            bcl <<= 7
            t0 = mem64[bsrv + BrowserPreview.work_base]
            bcl += t0

            a0 = bcl
            invoke pev.viewer_lease_active_rev
            if r0 == 0 then
                r0 = abi0.REGI_OK
            else
                rev = r0
                a0 = rev
                addr_stack @a1, frame.meshes
                a2 = 64
                invoke ev.eval_collect_meshes
                mcnt = r0

                // Render into bsrv.fb according to client's lease.view_mode (0..3 single, 4=quad)
                t0 = mem32[bcl + pev.ViewerLease.view_mode]
                a0 = bsrv
                a0 += BrowserPreview.fb
                addr_stack @a1, frame.meshes
                a2 = mcnt
                if t0 == 4 then
                    invoke studio.studio_render_quad_png
                else
                    a3 = t0
                    invoke studio.studio_render_single_png
                end

                if r1 ~= 0 then
                    r0 = abi0.REGI_ERR_IO
                else
                    mem64[stack + frame.png_len] = r0

                    // Assemble frozen 30-byte LE binary header + PNG payload in work_base + BRW_OFF_PKT
                    t0 = mem64[bsrv + BrowserPreview.work_base]
                    movi @t1, BRW_OFF_PKT
                    t0 += t1
                    mem64[stack + frame.pkt_p] = t0

                    t1 = mem64[rev + abi0.Revision.revision_id]
                    mem64[t0] = t1                      // [0..7] revision_id
                    t1 = 0
                    mem64[t0 + 8] = t1                  // [8..15] job_id = 0
                    t1 = mem32[bcl + BrwClient.frame_id]
                    t1 += 1
                    mem32[bcl + BrwClient.frame_id] = t1:32
                    mem32[t0 + 16] = t1:32              // [16..19] frame_id
                    t1 = 0
                    mem16[t0 + 20] = t1                 // [20..21] x = 0
                    mem16[t0 + 22] = t1                 // [22..23] y = 0
                    t1 = 512
                    mem16[t0 + 24] = t1                 // [24..25] w = 512
                    mem16[t0 + 26] = t1                 // [26..27] h = 512
                    t1 = BRW_CODEC_PNG
                    mem8[t0 + 28] = t1                  // [28] codec = 1 (PNG)
                    t1 = mem32[bcl + pev.ViewerLease.view_mode]
                    t1 <<= 1
                    a0 = mem32[bcl + pev.ViewerLease.scrub_active]
                    a0 &= 1
                    t1 |= a0
                    mem8[t0 + 29] = t1                  // [29] flags = (view_mode<<1)|scrub_active

                    // Copy PNG payload right after 30-byte header
                    a0 = t0
                    a0 += BRW_WS_HDR_LEN
                    a1 = mem64[bsrv + BrowserPreview.fb + studio.StudioFb.png_out]
                    a2 = mem64[stack + frame.png_len]
                    invoke mem.copy

                    // Wrap in unmasked server->client RFC 6455 binary WebSocket frame!
                    t0 = mem64[bsrv + BrowserPreview.work_base]
                    movi @t1, BRW_OFF_WS_OUT
                    t0 += t1
                    mem64[stack + frame.ws_p] = t0

                    a0 = ws.WS_FIN | ws.WS_OP_BIN
                    a1 = 0
                    a2 = mem64[stack + frame.pkt_p]
                    a3 = mem64[stack + frame.png_len]
                    a3 += BRW_WS_HDR_LEN
                    a4 = t0
                    movi @a5, 720896
                    invoke ws.ws_encode_frame
                    if r1 == 0 then
                        r0 = abi0.REGI_ERR_CAP
                    else
                        a2 = r0
                        a0 = mem32[bcl + BrwClient.fd]
                        a1 = mem64[stack + frame.ws_p]
                        invoke net.net_send_all
                        if r0 <s 0 then
                            r0 = abi0.REGI_ERR_IO
                        else
                            t0 = 0
                            mem32[bcl + BrwClient.dirty] = t0:32
                            r0 = abi0.REGI_OK
                        end
                    end
                end
            end
        end
        ret
    end

// ---- HTTP/1.1 Request Handler (GET /, GET /health, GET /ws Upgrade + Auth/Host Hardening) ----

// _brw_handle_http(arg0=*BrowserPreview, arg1=slot_idx) -> ret0=1 keep / 0 close
align 4
_brw_handle_http:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(req: u8[72], accept28: u8[32], slot_i: u64, auth_ok: u64, key_p: u64, key_l: u64), align 16
            let bsrv @ abi.s0, bcl @ abi.s1, rbuf @ abi.s2, hbuf @ abi.s3
            bsrv = a0
            mem64[stack + frame.slot_i] = a1

            bcl = a1
            bcl <<= 7
            t0 = mem64[bsrv + BrowserPreview.work_base]
            bcl += t0

            rbuf = a1
            rbuf <<= 13                     // * 8192 (BRW_MAX_HDR)
            rbuf += t0
            movi @t1, BRW_OFF_RECV
            rbuf += t1

            hbuf = t0
            movi @t1, BRW_OFF_HTTP_OUT
            hbuf += t1

            // Parse HTTP/1.1 request
            a0 = rbuf
            a1 = mem32[bcl + BrwClient.recv_len]
            addr_stack @a2, frame.req
            invoke http.http_parse_request
            if r0 == http.HTTP_INCOMPLETE then
                r0 = 1
            elseif r0 ~= http.HTTP_OK then
                r0 = 0
            else
                // 1. Validate Host header on loopback (must begin with 127.0.0.1 or localhost if present)
                t0 = 1
                mem64[stack + frame.auth_ok] = t0
                addr_stack @a0, frame.req
                a1 = mem32[a0 + http.HttpRequest.hdr_end]
                a0 = rbuf
                addr @a2, s_hdr_host
                a3 = 4
                invoke http.http_find_header
                if r0 ~= 0 then
                    if r1 >=u 9 then
                        mem64[stack + frame.key_p] = r0
                        a0 = r0
                        addr @a1, s_host_127
                        a2 = 9
                        invoke mem.eq
                        if r0 == 0 then
                            a0 = mem64[stack + frame.key_p]
                            addr @a1, s_host_local
                            a2 = 9
                            invoke mem.eq
                            if r0 == 0 then
                                t0 = 0
                                mem64[stack + frame.auth_ok] = t0
                            end
                        end
                    else
                        t0 = 0
                        mem64[stack + frame.auth_ok] = t0
                    end
                end

                // 2. If --preview-token configured, verify "Authorization: Bearer <token>" via constant-time mem.ct_eq!
                t0 = mem64[stack + frame.auth_ok]
                if t0 ~= 0 then
                    t1 = mem64[bsrv + BrowserPreview.token_len]
                    if t1 >u 0 then
                        addr_stack @a0, frame.req
                        a1 = mem32[a0 + http.HttpRequest.hdr_end]
                        a0 = rbuf
                        addr @a2, s_hdr_auth
                        a3 = 13
                        invoke http.http_find_header
                        // Expect "Bearer " (7 bytes) + token_len
                        t0 = mem64[bsrv + BrowserPreview.token_len]
                        t0 += 7
                        if r0 == 0 then
                            t1 = 0
                            mem64[stack + frame.auth_ok] = t1
                        elseif r1 ~= t0 then
                            t1 = 0
                            mem64[stack + frame.auth_ok] = t1
                        else
                            mem64[stack + frame.key_p] = r0
                            a0 = r0
                            addr @a1, s_bearer_pre
                            a2 = 7
                            invoke mem.eq
                            if r0 == 0 then
                                t1 = 0
                                mem64[stack + frame.auth_ok] = t1
                            else
                                a0 = mem64[stack + frame.key_p]
                                a0 += 7
                                a1 = mem64[bsrv + BrowserPreview.token_ptr]
                                a2 = mem64[bsrv + BrowserPreview.token_len]
                                invoke mem.ct_eq
                                if r0 == 0 then
                                    t1 = 0
                                    mem64[stack + frame.auth_ok] = t1
                                end
                            end
                        end
                    end
                end

                t0 = mem64[stack + frame.auth_ok]
                if t0 == 0 then
                    a0 = hbuf
                    movi @a1, 65536
                    a2 = 401
                    addr @a3, s_ct_text
                    addr @a4, s_body_401
                    a5 = 12
                    invoke http.http_build_response
                    if r0 >s 0 then
                        a2 = r0
                        a0 = mem32[bcl + BrwClient.fd]
                        a1 = hbuf
                        invoke net.net_send_all
                    end
                    r0 = 0
                else
                    // Route GET /, GET /health, GET /ws
                    addr_stack @t0, frame.req
                    a0 = mem32[t0 + http.HttpRequest.path_off]
                    a0 += rbuf
                    a1 = mem32[t0 + http.HttpRequest.path_len]
                    mem64[stack + frame.key_p] = a0
                    mem64[stack + frame.key_l] = a1

                    // Check "/"
                    if a1 == 1 then
                        t1 = mem8[a0]
                        if t1 == '/' then
                            a0 = hbuf
                            movi @a1, 65536
                            a2 = 200
                            addr @a3, s_ct_html
                            addr @a4, s_html_index
                            addr @a5, s_html_index_end
                            a5 -= a4
                            invoke http.http_build_response
                            if r0 >s 0 then
                                a2 = r0
                                a0 = mem32[bcl + BrwClient.fd]
                                a1 = hbuf
                                invoke net.net_send_all
                            end
                            r0 = 0
                        else
                            r0 = 0
                        end
                    else
                        // Check "/ws"
                        if a1 == 3 then
                            addr @a1, s_path_ws
                            a2 = 3
                            invoke mem.eq
                            if r0 ~= 0 then
                                // RFC 6455 Upgrade: find Sec-WebSocket-Key -> ws_accept_key -> 101 Switching Protocols!
                                addr_stack @a0, frame.req
                                a1 = mem32[a0 + http.HttpRequest.hdr_end]
                                a0 = rbuf
                                addr @a2, s_hdr_ws_key
                                a3 = 17
                                invoke http.http_find_header
                                if r0 == 0 then
                                    r0 = 0
                                else
                                    a1 = r1
                                    a0 = r0
                                    addr_stack @a2, frame.accept28
                                    a3 = 32
                                    invoke ws.ws_accept_key
                                    if r1 == 0 then
                                        r0 = 0
                                    else
                                        addr_stack @a0, frame.accept28
                                        a1 = hbuf
                                        movi @a2, 65536
                                        invoke http.http_build_ws_upgrade_response
                                        if r0 <s 0 then
                                            r0 = 0
                                        else
                                            a2 = r0
                                            a0 = mem32[bcl + BrwClient.fd]
                                            a1 = hbuf
                                            invoke net.net_send_all
                                            if r0 <s 0 then
                                                r0 = 0
                                            else
                                                // Promote client to BRW_CL_WS, sync bounded ViewerLease & push initial frame!
                                                t0 = BRW_CL_WS
                                                mem32[bcl + BrwClient.state] = t0:32
                                                t0 = 0
                                                mem32[bcl + BrwClient.recv_len] = t0:32
                                                t0 = 4                  // default Quad 4-view!
                                                mem32[bcl + pev.ViewerLease.view_mode] = t0:32

                                                a0 = bcl
                                                a1 = mem64[bsrv + BrowserPreview.st]
                                                invoke pev.viewer_lease_sync_live

                                                a0 = bsrv
                                                a1 = mem64[stack + frame.slot_i]
                                                invoke _brw_send_frame
                                                if r0 ~= 0 then
                                                    r0 = 0
                                                else
                                                    r0 = 1
                                                end
                                            end
                                        end
                                    end
                                end
                            else
                                r0 = 0
                            end
                        elseif a1 == 7 then
                            addr @a1, s_path_health
                            a2 = 7
                            invoke mem.eq
                            if r0 ~= 0 then
                                a0 = hbuf
                                movi @a1, 65536
                                a2 = 200
                                addr @a3, s_ct_json
                                addr @a4, s_body_health
                                addr @a5, s_body_health_end
                                a5 -= a4
                                invoke http.http_build_response
                                if r0 >s 0 then
                                    a2 = r0
                                    a0 = mem32[bcl + BrwClient.fd]
                                    a1 = hbuf
                                    invoke net.net_send_all
                                end
                            end
                            r0 = 0
                        else
                            a0 = hbuf
                            movi @a1, 65536
                            a2 = 404
                            addr @a3, s_ct_text
                            addr @a4, s_body_404
                            a5 = 9
                            invoke http.http_build_response
                            if r0 >s 0 then
                                a2 = r0
                                a0 = mem32[bcl + BrwClient.fd]
                                a1 = hbuf
                                invoke net.net_send_all
                            end
                            r0 = 0
                        end
                    end
                end
            end
        end
        ret
    end

// ---- RFC 6455 WebSocket Frame Handler (Interactive View / Scrub / Live / Ping / Close) ----

// _brw_handle_ws(arg0=*BrowserPreview, arg1=slot_idx) -> ret0=1 keep / 0 close
align 4
_brw_handle_ws:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(wf: u8[24], doc: u8[32], toks: u8[768], pong_buf: u8[160], slot_i: u64, total_f: u64, pay_p: u64, pay_l: u64), align 16
            let bsrv @ abi.s0, bcl @ abi.s1, rbuf @ abi.s2, docp @ abi.s3
            bsrv = a0
            mem64[stack + frame.slot_i] = a1

            bcl = a1
            bcl <<= 7
            t0 = mem64[bsrv + BrowserPreview.work_base]
            bcl += t0

            rbuf = a1
            rbuf <<= 13
            rbuf += t0
            movi @t1, BRW_OFF_RECV
            rbuf += t1
            addr_stack @docp, frame.doc

            a0 = rbuf
            a1 = mem32[bcl + BrwClient.recv_len]
            addr_stack @a2, frame.wf
            invoke ws.ws_decode_header
            if r0 == ws.WS_INCOMPLETE then
                r0 = 1
            elseif r0 ~= ws.WS_OK then
                r0 = 0
            else
                // Enforce RFC 6455 client masking & <= 8000 B command payload cap
                addr_stack @t0, frame.wf
                t1 = mem8[t0 + ws.WsFrame.masked]
                a0 = mem64[t0 + ws.WsFrame.payload_len]
                a1 = mem64[t0 + ws.WsFrame.hdr_len]
                a2 = a0
                a2 += a1
                mem64[stack + frame.total_f] = a2
                mem64[stack + frame.pay_l] = a0
                a1 += rbuf
                mem64[stack + frame.pay_p] = a1

                if t1 == 0 then
                    r0 = 0
                else
                    movi @t1, 8192
                    if a2 >u t1 then
                        r0 = 0
                    else
                    t1 = mem32[bcl + BrwClient.recv_len]
                    if t1 <u a2 then
                        r0 = 1
                    else
                        // Unmask payload in-place
                        a0 = mem64[stack + frame.pay_p]
                        a1 = mem64[stack + frame.pay_l]
                        addr_stack @t0, frame.wf
                        a2 = mem32[t0 + ws.WsFrame.mask_key]
                        invoke ws.ws_unmask

                        addr_stack @t0, frame.wf
                        t1 = mem8[t0 + ws.WsFrame.opcode]
                        if t1 == ws.WS_OP_CLOSE then
                            r0 = 0
                        elseif t1 == ws.WS_OP_PING then
                            a0 = ws.WS_FIN | ws.WS_OP_PONG
                            a1 = 0
                            a2 = mem64[stack + frame.pay_p]
                            a3 = mem64[stack + frame.pay_l]
                            if a3 >u 125 then
                                a3 = 125
                            end
                            addr_stack @a4, frame.pong_buf
                            a5 = 160
                            invoke ws.ws_encode_frame
                            if r1 ~= 0 then
                                a2 = r0
                                a0 = mem32[bcl + BrwClient.fd]
                                addr_stack @a1, frame.pong_buf
                                invoke net.net_send_all
                            end
                            t0 = 0
                            mem32[bcl + BrwClient.recv_len] = t0:32
                            r0 = 1
                        elseif t1 == ws.WS_OP_TEXT then
                            // Parse JSON command: {"cmd":"view"|"scrub"|"live", ...}
                            a0 = mem64[stack + frame.pay_p]
                            a1 = mem64[stack + frame.pay_l]
                            addr_stack @a2, frame.toks
                            a3 = 32
                            a4 = docp
                            invoke js.json_parse
                            if r0 ~= 0 then
                                a0 = docp
                                a1 = 0
                                addr @a2, s_k_cmd
                                invoke js.json_obj_get
                                if r0 >=s 0 then
                                    mem64[stack + frame.pay_l] = r0
                                    a1 = r0
                                    a0 = docp
                                    addr @a2, s_c_view
                                    invoke js.json_tok_str_eq
                                    if r0 ~= 0 then
                                        a0 = docp
                                        a1 = 0
                                        addr @a2, s_k_mode
                                        invoke js.json_obj_get
                                        if r0 >=s 0 then
                                            a1 = r0
                                            a0 = docp
                                            invoke js.json_as_u32
                                            if r0 ~= 0 then
                                                if r1 <=u 4 then
                                                    mem32[bcl + pev.ViewerLease.view_mode] = r1:32
                                                    t0 = 1
                                                    mem32[bcl + BrwClient.dirty] = t0:32
                                                end
                                            end
                                        end
                                    else
                                        a0 = docp
                                        a1 = mem64[stack + frame.pay_l]
                                        addr @a2, s_c_scrub
                                        invoke js.json_tok_str_eq
                                        if r0 ~= 0 then
                                            a0 = docp
                                            a1 = 0
                                            addr @a2, s_k_rev
                                            invoke js.json_obj_get
                                            if r0 >=s 0 then
                                                a1 = r0
                                                a0 = docp
                                                invoke js.json_as_u32
                                                if r0 ~= 0 then
                                                    a2 = r1
                                                    a0 = bcl
                                                    a1 = mem64[bsrv + BrowserPreview.st]
                                                    invoke pev.viewer_lease_scrub
                                                    if r0 ~= 0 then
                                                        t0 = 1
                                                        mem32[bcl + BrwClient.dirty] = t0:32
                                                    end
                                                end
                                            end
                                        else
                                            a0 = docp
                                            a1 = mem64[stack + frame.pay_l]
                                            addr @a2, s_c_live
                                            invoke js.json_tok_str_eq
                                            if r0 ~= 0 then
                                                a0 = bcl
                                                a1 = mem64[bsrv + BrowserPreview.st]
                                                invoke pev.viewer_lease_set_live
                                                t0 = 1
                                                mem32[bcl + BrwClient.dirty] = t0:32
                                            end
                                        end
                                    end
                                end
                            end

                            // Shift any remaining buffered bytes & immediately push updated frame if dirty!
                            t0 = mem32[bcl + BrwClient.recv_len]
                            t1 = mem64[stack + frame.total_f]
                            t0 -= t1
                            mem32[bcl + BrwClient.recv_len] = t0:32
                            if t0 >u 0 then
                                a0 = rbuf
                                a1 = rbuf
                                a1 += t1
                                a2 = t0
                                invoke mem.copy
                            end

                            t0 = mem32[bcl + BrwClient.dirty]
                            if t0 ~= 0 then
                                a0 = bsrv
                                a1 = mem64[stack + frame.slot_i]
                                invoke _brw_send_frame
                            end
                            r0 = 1
                        else
                            t0 = 0
                            mem32[bcl + BrwClient.recv_len] = t0:32
                            r0 = 1
                        end
                    end
                end
            end
        end
        end
        ret
    end

// ---- Background Epoll Event Loop Thread ----

// browser_thread_main(arg0=*BrowserPreview)
align 4
browser_thread_main:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(evs: u8[256], nev: i64, ei: u64, slot: u64, cfd: i64, ev_tmp: u8[64]), align 16
            let bsrv @ abi.s0, chn @ abi.s1, bcl @ abi.s2, i @ abi.s3
            bsrv = a0
            chn = mem64[bsrv + BrowserPreview.bus]
            chn += pev.PreviewChan.SIZE         // channel 1 = PREVIEW_CHAN_HTTP

            repeat
                // Check atomic shutdown flag
                a0 = mem64[bsrv + BrowserPreview.bus]
                a0 += pev.PreviewBus.stop_flag
                invoke atom.atomic_load_acq_u32
                if r0 ~= 0 then
                    break
                end

                // epoll_wait up to 16 events with 100ms timeout
                a0 = mem32[bsrv + BrowserPreview.epfd]
                addr_stack @a1, frame.evs
                a2 = 16
                a3 = 100
                invoke epl.epoll_wait
                if r0 >s 0 then
                    mem64[stack + frame.nev] = r0
                    t0 = 0
                    mem64[stack + frame.ei] = t0
                    t1 = mem64[stack + frame.nev]
                    while t0 <u t1 do
                        // EvResult is 16 bytes: events(+0), data(+8)
                        t1 = t0
                        t1 <<= 4
                        addr_stack @a0, frame.evs
                        a0 += t1
                        a1 = mem64[a0 + epl.EvResult.data]
                        if a1 == BRW_TAG_LISTEN then
                            // Accept incoming TCP client!
                            a0 = mem32[bsrv + BrowserPreview.listen_fd]
                            a1 = 1              // SOCK_NONBLOCK
                            invoke net.net_tcp_accept
                            if r0 >=s 0 then
                                mem64[stack + frame.cfd] = r0
                                // Find free BrwClient slot (0..7)
                                i = 0
                                while i <u BRW_MAX_CLIENTS do
                                    bcl = i
                                    bcl <<= 7
                                    t0 = mem64[bsrv + BrowserPreview.work_base]
                                    bcl += t0
                                    t1 = mem32[bcl + BrwClient.state]
                                    if t1 == BRW_CL_FREE then
                                        break
                                    end
                                    i += 1
                                end
                                if i >=u BRW_MAX_CLIENTS then
                                    a0 = mem64[stack + frame.cfd]
                                    invoke linux.close
                                else
                                    a0 = bcl
                                    invoke pev.viewer_lease_init
                                    a0 = mem64[stack + frame.cfd]
                                    mem32[bcl + BrwClient.fd] = a0:32
                                    t0 = BRW_CL_HTTP
                                    mem32[bcl + BrwClient.state] = t0:32
                                    t0 = 0
                                    mem32[bcl + BrwClient.recv_len] = t0:32
                                    mem32[bcl + BrwClient.frame_id] = t0:32
                                    mem32[bcl + BrwClient.dirty] = t0:32
                                    t0 = mem32[bsrv + BrowserPreview.active_cnt]
                                    t0 += 1
                                    mem32[bsrv + BrowserPreview.active_cnt] = t0:32

                                    a0 = mem32[bsrv + BrowserPreview.epfd]
                                    a1 = sys.EPOLL_CTL_ADD
                                    a2 = mem64[stack + frame.cfd]
                                    a3 = sys.EPOLLIN | sys.EPOLLHUP
                                    a4 = i
                                    a4 += BRW_TAG_CLIENT_BASE
                                    invoke epl.epoll_ctl
                                end
                            end
                        elseif a1 == BRW_TAG_EFD then
                            // PreviewBus woke us! Drain channel & sync all live WS clients!
                            a0 = chn
                            invoke pev.preview_chan_drain_efd
                            repeat
                                a0 = chn
                                addr_stack @a1, frame.ev_tmp
                                invoke pev.preview_chan_pop
                            until r0 == 0

                            i = 0
                            while i <u BRW_MAX_CLIENTS do
                                bcl = i
                                bcl <<= 7
                                t0 = mem64[bsrv + BrowserPreview.work_base]
                                bcl += t0
                                t1 = mem32[bcl + BrwClient.state]
                                if t1 == BRW_CL_WS then
                                    // Sync live_rev; push updated frame ONLY if live_rev actually changed and client is NOT scrubbing!
                                    t0 = mem64[bcl + pev.ViewerLease.live_rev]
                                    mem64[stack + frame.cfd] = t0
                                    a0 = bcl
                                    a1 = mem64[bsrv + BrowserPreview.st]
                                    invoke pev.viewer_lease_sync_live
                                    t1 = mem64[stack + frame.cfd]
                                    if r0 ~= t1 then
                                        t0 = mem32[bcl + pev.ViewerLease.scrub_active]
                                        if t0 == 0 then
                                            a0 = bsrv
                                            a1 = i
                                            invoke _brw_send_frame
                                            if r0 ~= 0 then
                                                a0 = bsrv
                                                a1 = i
                                                invoke _brw_close_client
                                            end
                                        end
                                    end
                                end
                                i += 1
                            end
                        elseif a1 >=u BRW_TAG_CLIENT_BASE then
                            a1 -= BRW_TAG_CLIENT_BASE
                            mem64[stack + frame.slot] = a1
                            if a1 <u BRW_MAX_CLIENTS then
                                bcl = a1
                                bcl <<= 7
                                t0 = mem64[bsrv + BrowserPreview.work_base]
                                bcl += t0
                                t1 = mem32[bcl + BrwClient.state]
                                if t1 ~= BRW_CL_FREE then
                                    // Read available bytes into client's 8 KiB recv buffer
                                    a2 = mem32[bcl + BrwClient.recv_len]
                                    movi @t0, BRW_MAX_HDR
                                    if a2 >=u t0 then
                                        a0 = bsrv
                                        a1 = mem64[stack + frame.slot]
                                        invoke _brw_close_client
                                    else
                                        a1 = mem64[stack + frame.slot]
                                        a1 <<= 13
                                        t0 = mem64[bsrv + BrowserPreview.work_base]
                                        a1 += t0
                                        movi @t0, BRW_OFF_RECV
                                        a1 += t0
                                        a1 += a2
                                        movi @t0, BRW_MAX_HDR
                                        t0 -= a2
                                        a2 = t0
                                        a0 = mem32[bcl + BrwClient.fd]
                                        invoke net.net_recv_some
                                        if r0 <=s 0 then
                                            // EOF or fatal socket error -> release lease & close!
                                            t0 = -sys.EAGAIN
                                            if r0 ~= t0 then
                                                a0 = bsrv
                                                a1 = mem64[stack + frame.slot]
                                                invoke _brw_close_client
                                            end
                                        else
                                            t0 = mem32[bcl + BrwClient.recv_len]
                                            t0 += r0
                                            mem32[bcl + BrwClient.recv_len] = t0:32
                                            t1 = mem32[bcl + BrwClient.state]
                                            a0 = bsrv
                                            a1 = mem64[stack + frame.slot]
                                            if t1 == BRW_CL_HTTP then
                                                invoke _brw_handle_http
                                            else
                                                invoke _brw_handle_ws
                                            end
                                            if r0 == 0 then
                                                a0 = bsrv
                                                a1 = mem64[stack + frame.slot]
                                                invoke _brw_close_client
                                            end
                                        end
                                    end
                                end
                            end
                        end

                        t0 = mem64[stack + frame.ei]
                        t0 += 1
                        mem64[stack + frame.ei] = t0
                        t1 = mem64[stack + frame.nev]
                    end
                end
            until bsrv == 0

            // Graceful shutdown: release ALL client ViewerLeases before thread exits!
            i = 0
            while i <u BRW_MAX_CLIENTS do
                a0 = bsrv
                a1 = i
                invoke _brw_close_client
                i += 1
            end
        end
        ret
    end

// ---- Public Start / Stop API ----

// browser_preview_start(arg0=*BrowserPreview, arg1=*Store, arg2=*PreviewBus, arg3=port_u16, arg4=token_ptr, arg5=token_len) -> ret0=REGI_OK / error
align 4
browser_preview_start:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tok_p: u64, tok_l: u64, port_v: u64), align 16
            let bsrv @ abi.s0, st @ abi.s1, bus @ abi.s2, wbase @ abi.s3
            bsrv = a0
            st = a1
            bus = a2
            mem64[stack + frame.port_v] = a3
            mem64[stack + frame.tok_p] = a4
            mem64[stack + frame.tok_l] = a5

            a0 = bsrv
            a1 = BrowserPreview.SIZE
            invoke mem.zero
            mem64[bsrv + BrowserPreview.st] = st
            mem64[bsrv + BrowserPreview.bus] = bus
            t0 = mem64[stack + frame.port_v]
            if t0 == 0 then
                t0 = 8765
            end
            mem16[bsrv + BrowserPreview.port] = t0
            t0 = mem64[stack + frame.tok_p]
            mem64[bsrv + BrowserPreview.token_ptr] = t0
            t0 = mem64[stack + frame.tok_l]
            mem64[bsrv + BrowserPreview.token_len] = t0
            t0 = -1
            mem32[bsrv + BrowserPreview.listen_fd] = t0:32
            mem32[bsrv + BrowserPreview.epfd] = t0:32

            // 1. Enable PREVIEW_CHAN_HTTP on PreviewBus
            a0 = bus
            a1 = pev.PREVIEW_CHAN_HTTP
            invoke pev.preview_bus_enable_chan
            if r0 ~= 0 then
                r0 = abi0.REGI_ERR_IO
            else
                // 2. Init private 512x512 StudioFb for browser thread
                a0 = bsrv
                a0 += BrowserPreview.fb
                a1 = 512
                a2 = 512
                invoke studio.studio_fb_init
                if r0 ~= 0 then
                    r0 = abi0.REGI_ERR_OOM
                else
                    // 3. Allocate 1.6 MiB workspace + 64 KiB thread stack
                    movi @a0, BRW_WORK_BYTES
                    a1 = sys.PROT_READ | sys.PROT_WRITE
                    invoke linux.mmap_anon
                    if r0 <s 0 then
                        r0 = abi0.REGI_ERR_OOM
                    else
                        wbase = r0
                        mem64[bsrv + BrowserPreview.work_base] = wbase

                        // 4. Listen on 127.0.0.1:<port>
                        movi @a0, BRW_IPV4_LOOPBACK
                        a1 = mem16[bsrv + BrowserPreview.port]
                        a2 = 16
                        invoke net.net_tcp_listen
                        if r0 <s 0 then
                            r0 = abi0.REGI_ERR_IO
                        else
                            mem32[bsrv + BrowserPreview.listen_fd] = r0:32

                            // 5. Create epoll watching listen_fd + PREVIEW_CHAN_HTTP eventfd2
                            movi @a0, sys.EPOLL_CLOEXEC
                            invoke epl.epoll_create
                            if r0 <s 0 then
                                r0 = abi0.REGI_ERR_IO
                            else
                                mem32[bsrv + BrowserPreview.epfd] = r0:32

                                a0 = r0
                                a1 = sys.EPOLL_CTL_ADD
                                a2 = mem32[bsrv + BrowserPreview.listen_fd]
                                a3 = sys.EPOLLIN
                                a4 = BRW_TAG_LISTEN
                                invoke epl.epoll_ctl

                                a0 = mem32[bsrv + BrowserPreview.epfd]
                                a1 = sys.EPOLL_CTL_ADD
                                a2 = mem32[bus + pev.PreviewChan.SIZE + pev.PreviewChan.efd]
                                a3 = sys.EPOLLIN
                                a4 = BRW_TAG_EFD
                                invoke epl.epoll_ctl

                                // 6. Spawn background preview server thread!
                                addr @a0, browser_thread_main
                                a1 = bsrv
                                a2 = wbase
                                movi @t0, BRW_OFF_STACK_TOP
                                a2 += t0
                                a3 = bsrv
                                a3 += BrowserPreview.ctid
                                invoke thr.thread_spawn
                                if r0 <=s 0 then
                                    r0 = abi0.REGI_ERR_IO
                                else
                                    t0 = 1
                                    mem32[bsrv + BrowserPreview.started] = t0:32
                                    r0 = abi0.REGI_OK
                                end
                            end
                        end
                    end
                end
            end
        end
        ret
    end

// browser_preview_stop(arg0=*BrowserPreview)
align 4
browser_preview_stop:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, t0 @ abi.t0
        frame save abi.lr, abi.s0, align 16
            let bsrv @ abi.s0
            bsrv = a0

            t0 = mem32[bsrv + BrowserPreview.started]
            if t0 ~= 0 then
                a0 = mem64[bsrv + BrowserPreview.bus]
                invoke pev.preview_bus_signal_stop
                a0 = bsrv
                a0 += BrowserPreview.ctid
                invoke thr.thread_join
                t0 = 0
                mem32[bsrv + BrowserPreview.started] = t0:32
            end

            a0 = mem32[bsrv + BrowserPreview.epfd]
            if a0 >=s 0 then
                invoke linux.close
            end
            a0 = mem32[bsrv + BrowserPreview.listen_fd]
            if a0 >=s 0 then
                invoke linux.close
            end
            a0 = mem64[bsrv + BrowserPreview.work_base]
            if a0 ~= 0 then
                movi @a1, BRW_WORK_BYTES
                invoke linux.munmap
            end
            a0 = bsrv
            a0 += BrowserPreview.fb
            invoke studio.studio_fb_destroy
        end
        ret
    end

end
