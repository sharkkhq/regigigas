// src/l7_runtime/preview/browser.asm — Layer 7: Hardened Non-Blocking HTTP/1.1 + RFC 6455 WebSocket Live Studio
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,store}.asm, src/l4_render/studio.asm, src/l5_lang/eval.asm,
//               src/l6_io/codec/image_io.asm, src/l7_runtime/preview/events.asm,
//               std/{mem,str,atomic,json}.asm, std/ds/bytebuf.asm, std/gfx/png.asm, std/net/{http,ws}.asm,
//               std/os/{linux,epoll_linux,net_linux,thread_linux}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Features & Hardening:
//   - Loopback default (127.0.0.1:<port>); strict Host & Origin validation (403 Forbidden);
//     optional constant-time Bearer or ?token= auth (mem.ct_eq -> 401 Unauthorized).
//   - Hard caps: <= 8 concurrent clients, <= 8 KiB HTTP headers, <= 8 KiB WS RX commands,
//     RFC 6455 client masking enforced, pipelined WS RX shifting, idle eviction (15s HTTP / 60s WS).
//   - Zero-leak bounded ViewerLease (<= 2 pins) + PreviewLayout (<= 6 pins) per client, released idempotently on close.
//   - Independent 4-quadrant multi-workspace rendering via studio_render_pane_ws + 4-entry 2 MiB encoded frame cache.
//   - Fast QOI live streaming (codec=2) + backwards-compatible PNG (codec=1 default) + 0-token MCP HUD telemetry push.

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/store.asm" as store
import "src/l4_render/studio.asm" as studio
import "src/l5_lang/eval.asm" as ev
import "src/l6_io/codec/image_io.asm" as imgio
import "src/l7_runtime/preview/events.asm" as pev
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as str
import "std/atomic.asm" as atom
import "std/ds/bytebuf.asm" as bb
import "std/gfx/png.asm" as png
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
BRW_MAX_CLIENTS      = 8
BRW_MAX_HDR          = 8192
BRW_IPV4_LOOPBACK    = 0x0100007F        // 127.0.0.1 in network byte order
BRW_WS_HDR_LEN       = 30                // Frozen 30-byte LE binary header
BRW_CODEC_PNG        = 1
BRW_CODEC_QOI        = 2

BRW_CL_FREE          = 0
BRW_CL_HTTP          = 1
BRW_CL_WS            = 2

// Idle socket eviction timeouts (nanoseconds)
BRW_IDLE_HTTP_NS     = 15000000000       // 15 s for idle HTTP keep-alive / slowloris sockets
BRW_IDLE_WS_NS       = 60000000000       // 60 s for completely idle WebSocket clients

// 4-Entry Deduplicated Encoded-Frame Cache (4 * 512 KiB = 2 MiB)
BRW_CACHE_SLOTS      = 4
BRW_CACHE_SLOT_BYTES = 524288            // 512 KiB per slot (1 << 19)
BRW_CACHE_BYTES      = 2097152           // 2 MiB total

// Epoll user_data tags
BRW_TAG_LISTEN       = 1
BRW_TAG_EFD          = 2
BRW_TAG_CLIENT_BASE  = 16                // 16 + slot_idx (0..7)

// Workspace mmap layout (1,638,400 B):
//   [0 .. 8192):          BrwClient[8] (8 * 1024 B = 8192 B)
//   [8192 .. 8448):       FrameCacheMeta[4] (4 * 64 B = 256 B)
//   [12288 .. 77824):     Per-client recv buffers (8 * 8192 = 65536 B)
//   [81920 .. 737280):    Binary packet scratch (30 B hdr + <= 655330 B payload = 655360 B)
//   [737280 .. 1458176):  WS encoded frame scratch (720896 B)
//   [1458176 .. 1523712): HTTP response scratch (65536 B)
//   [1572864 .. 1638400): Dedicated 64 KiB thread stack (top = base + 1638400)
BRW_WORK_BYTES       = 1638400
BRW_OFF_CLIENTS      = 0
BRW_OFF_CACHE_META   = 8192
BRW_OFF_RECV         = 12288
BRW_OFF_PKT          = 81920
BRW_OFF_WS_OUT       = 737280
BRW_OFF_HTTP_OUT     = 1458176
BRW_OFF_STACK_TOP    = 1638400

// FNV-1a 64-bit hash constants
BRW_FNV_OFFSET       = 0xCBF29CE484222325
BRW_FNV_PRIME        = 0x00000100000001B3

// IEEE-754 f64 constants for camera orbit/zoom
BRW_F64_001          = 0x3F847AE147AE147B // 0.01
BRW_F64_005          = 0x3FA999999999999A // 0.05
BRW_F64_NEG_155      = 0xBFF8CCCCCCCCCCCD // -1.55
BRW_F64_POS_155      = 0x3FF8CCCCCCCCCCCD // +1.55
BRW_F64_01           = 0x3FB999999999999A // 0.1
BRW_F64_20           = 0x4034000000000000 // 20.0

// ---- Encoded-Frame Cache Entry Metadata (64 bytes = 1 cache line) ----
struct FrameCacheMeta, layout=c
    rev_id:      u64                     // +0
    prev_rev_id: u64                     // +8
    layout_hash: u64                     // +16
    codec:       u32                     // +24
    valid:       u32                     // +28
    data_len:    u64                     // +32
    _pad0:       u8[24]                  // +40..63
end
assert FrameCacheMeta.SIZE == 64

// ---- Per-Client Connection Slot (1024 bytes = 1 << 10) ----
struct BrwClient, layout=c
    lease:          u8[64]               // +0   pev.ViewerLease (<= 2 pinned Revisions!)
    layout:         u8[576]              // +64  pev.PreviewLayout (<= 6 pinned Revisions!)
    fd:             i32                  // +640 socket fd (-1 if free)
    state:          u32                  // +644 BRW_CL_*
    recv_len:       u32                  // +648
    frame_id:       u32                  // +652 monotonic binary frame counter
    dirty:          u32                  // +656 1 = needs render & push
    codec:          u32                  // +660 BRW_CODEC_PNG (1) or BRW_CODEC_QOI (2)
    last_active_ns: u64                  // +664 monotonic ns timestamp
    _pad1:          u8[352]              // +672..1023
end
assert BrwClient.SIZE == 1024
assert BrwClient.layout == 64

// ---- Browser Preview Server State (256 bytes, caller-owned) ----
struct BrowserPreview, layout=c
    st:            u64                   // +0   *store.Store
    bus:           u64                   // +8   *pev.PreviewBus
    work_base:     u64                   // +16  1.56 MiB mmap workspace
    token_ptr:     u64                   // +24  optional bearer token ptr (0 = none)
    token_len:     u64                   // +32
    listen_fd:     i32                   // +40
    epfd:          i32                   // +44
    ctid:          u32                   // +48  4-byte aligned thread tid/futex word
    started:       u32                   // +52  1 = background thread running
    port:          u16                   // +56
    _pad0:         u16                   // +58
    active_cnt:    u32                   // +60  connected client count
    fb:            u8[96]                // +64  studio.StudioFb (private to browser thread!)
    cache_base:    u64                   // +160 2 MiB encoded-frame cache mmap (4 * 512 KiB)
    cache_next:    u32                   // +168 round-robin eviction cursor (0..3)
    hud_in_flight: u32                   // +172 live MCP op_in_flight (0|1)
    hud_lint:      u32                   // +176 live MCP lint warning count
    _pad1:         u32                   // +180
    hud_rev:       u64                   // +184 latest committed revision_id
    hud_op:        u8[24]                // +192..215 latest MCP op label (NUL-padded)
    _reserved:     u8[40]                // +216..255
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
    stack_max 8192
    stack_net 0
end

// Internal helpers
contract _brw_close_client
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 1024
    stack_net 0
end

contract _brw_layout_hash
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract _brw_render_single
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 2560
    stack_net 0
end

contract _brw_render_quad_layout
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

contract _brw_send_hud
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 1024
    stack_net 0
end

contract _brw_send_frame
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 5120
    stack_net 0
end

contract _brw_check_host
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract _brw_check_origin
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract _brw_check_query_token
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

contract _brw_handle_http
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 5632
    stack_net 0
end

contract _brw_handle_ws
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 6656
    stack_net 0
end

region rodata
s_ct_html:      byte "text/html; charset=utf-8", 0
s_ct_json:      byte "application/json", 0
s_ct_text:      byte "text/plain", 0
s_path_health:  byte "/health"
s_path_ws:      byte "/ws"
s_hdr_ws_key:   byte "Sec-WebSocket-Key"
s_hdr_auth:     byte "Authorization"
s_hdr_host:     byte "Host"
s_hdr_origin:   byte "Origin"
s_bearer_pre:   byte "Bearer "
s_token_pre:    byte "token="
s_host_127:     byte "127.0.0.1"
s_host_local:   byte "localhost"
s_orig_h_loc:   byte "http://localhost"
s_orig_h_127:   byte "http://127.0.0.1"
s_orig_hs_loc:  byte "https://localhost"
s_orig_hs_127:  byte "https://127.0.0.1"

s_body_health:  byte "{\"ok\":true,\"service\":\"regigigas-preview\"}"
s_body_health_end:
s_body_404:     byte "not found"
s_body_401:     byte "unauthorized"
s_body_403:     byte "forbidden"

// JSON command keys & names
s_k_cmd:        byte "cmd", 0
s_k_mode:       byte "mode", 0
s_k_rev:        byte "rev", 0
s_k_q:          byte "q", 0
s_k_ws:         byte "ws", 0
s_k_src:        byte "src", 0
s_k_id:         byte "id", 0
s_k_solo:       byte "solo", 0
s_k_sync:       byte "sync", 0
s_k_dyaw:       byte "dyaw", 0
s_k_dpitch:     byte "dpitch", 0
s_k_dzoom:      byte "dzoom", 0
s_k_codec:      byte "codec", 0

s_c_view:       byte "view", 0
s_c_scrub:      byte "scrub", 0
s_c_live:       byte "live", 0
s_c_quad:       byte "quad", 0
s_c_preset:     byte "preset", 0
s_c_layout:     byte "layout", 0
s_c_cam:        byte "cam", 0
s_c_codec:      byte "codec", 0

// HUD telemetry JSON fragments
s_hud_p1:       byte "{\"type\":\"hud\",\"rev\":"
s_hud_p2:       byte ",\"op\":"
s_hud_p3:       byte ",\"in_flight\":"
s_hud_p4:       byte ",\"lint\":"
s_hud_p5:       byte "}"

// Upgraded compact (~2.8 KiB) Interactive Studio HTML5 Canvas Viewer (QOI + PNG + Presets + Q0..Q3 + Orbit/Zoom + HUD)
s_html_index:
    byte "<!doctype html><html><head><meta charset=utf-8><title>Regigigas Live Studio</title><style>body{margin:0;background:#16191e;color:#d8dee9;font:12px monospace;display:flex;flex-direction:column;align-items:center;padding:8px;user-select:none}.bar{display:flex;gap:5px;align-items:center;margin-bottom:6px;flex-wrap:wrap}button,select{background:#262c36;color:#e5e9f0;border:1px solid #434c5e;padding:3px 7px;cursor:pointer;font:11px monospace}button:hover,select:hover{background:#3b4252}#hud{padding:2px 6px;border-radius:3px;background:#2e3440;color:#88c0d0}canvas{border:1px solid #3b4252;background:#22262c;cursor:grab}</style></head><body><div class=bar><span id=st>connecting...</span><span id=hud>idle</span><button onclick=pr(0)>Classic</button><button onclick=pr(1)>Modeling</button><button onclick=pr(2)>Diff</button><button onclick=pr(3)>Lookdev</button><button onclick=pr(4)>Multi</button><button onclick=sc(-1)>&lt;&lt;</button><button onclick=sc(1)>&gt;&gt;</button><button onclick=sl()>LIVE</button></div><div class=bar id=qs></div><canvas id=c width=512 height=512></canvas><script>const cv=document.getElementById('c'),c=cv.getContext('2d'),st=document.getElementById('st'),hd=document.getElementById('hud'),W=['Clay','Wire','Normals','SDF','Slice','PathTrace','UV','Graph','Timeline','Comp','Diag'],qs=document.getElementById('qs');for(let i=0;i<4;i++){const s=document.createElement('select');s.onchange=()=>sq(i,+s.value);W.forEach((n,j)=>{const o=document.createElement('option');o.value=j;o.textContent='Q'+i+':'+n;s.appendChild(o)});qs.appendChild(s)}let rev=0,ws,dr=0,aq=0,lx=0,ly=0;function dqoi(u){let w=(u[4]<<24)|(u[5]<<16)|(u[6]<<8)|u[7],h=(u[8]<<24)|(u[9]<<16)|(u[10]<<8)|u[11],im=c.createImageData(w,h),d=im.data,ix=new Uint8Array(256),r=0,g=0,b=0,a=255,run=0,p=14,e=u.length-8;for(let o=0;o<w*h*4;o+=4){if(run>0)run--;else if(p<e){let v=u[p++];if(v==254){r=u[p++];g=u[p++];b=u[p++]}else if(v==255){r=u[p++];g=u[p++];b=u[p++];a=u[p++]}else if((v&192)==0){let k=v<<2;r=ix[k];g=ix[k+1];b=ix[k+2];a=ix[k+3]}else if((v&192)==64){r=(r+((v>>4)&3)-2)&255;g=(g+((v>>2)&3)-2)&255;b=(b+(v&3)-2)&255}else if((v&192)==128){let dg=(v&63)-32,v2=u[p++];r=(r+dg-8+((v2>>4)&15))&255;g=(g+dg)&255;b=(b+dg-8+(v2&15))&255}else run=v&63;let k=((r*3+g*5+b*7+a*11)&63)<<2;ix[k]=r;ix[k+1]=g;ix[k+2]=b;ix[k+3]=a}d[o]=r;d[o+1]=g;d[o+2]=b;d[o+3]=a}return im}function conn(){ws=new WebSocket((location.protocol=='https:'?'wss://':'ws://')+location.host+'/ws'+location.search);ws.binaryType='arraybuffer';ws.onopen=()=>{st.textContent='live';tx({cmd:'codec',codec:2})};ws.onclose=()=>{st.textContent='reconnecting...';setTimeout(conn,1000)};ws.onmessage=async e=>{if(typeof e.data=='string'){try{const m=JSON.parse(e.data);if(m.type=='hud')hd.textContent=(m.in_flight?'RUN ':'OK ')+(m.op||'idle')+' r'+m.rev+(m.lint?' lint:'+m.lint:'')}catch(_){}}else if(e.data instanceof ArrayBuffer&&e.data.byteLength>30){const dv=new DataView(e.data);rev=Number(dv.getBigUint64(0,true));const cd=dv.getUint8(28),fl=dv.getUint8(29),sc=(fl&1)!=0,md=(fl>>1)&7;st.textContent=(sc?'SCRUB ':'LIVE ')+'r'+rev+' m='+md+(cd==2?' QOI':' PNG');if(cd==2)c.putImageData(dqoi(new Uint8Array(e.data,30)),0,0);else{const bm=await createImageBitmap(new Blob([e.data.slice(30)],{type:'image/png'}));c.drawImage(bm,0,0)}}}}function tx(o){ws&&ws.readyState==1&&ws.send(JSON.stringify(o))}function pr(i){tx({cmd:'preset',id:i})}function sq(q,w){tx({cmd:'quad',q:q,ws:w,src:0,rev:0})}function sc(d){tx({cmd:'scrub',rev:Math.max(0,rev+d)})}function sl(){tx({cmd:'live'})}function qAt(e){const r=cv.getBoundingClientRect();return((e.clientX-r.left)>r.width/2?1:0)+((e.clientY-r.top)>r.height/2?2:0)}cv.onmousedown=e=>{dr=1;aq=qAt(e);lx=e.clientX;ly=e.clientY};window.onmouseup=()=>{dr=0};window.onmousemove=e=>{if(!dr)return;const dx=e.clientX-lx,dy=e.clientY-ly;lx=e.clientX;ly=e.clientY;if(dx||dy)tx({cmd:'cam',q:aq,dyaw:dx,dpitch:dy,dzoom:0})};cv.onwheel=e=>{e.preventDefault();tx({cmd:'cam',q:qAt(e),dyaw:0,dpitch:0,dzoom:e.deltaY<0?2:-2})};conn();</script></body></html>"
s_html_index_end:
end

region text

// ---- Helper: Close Client & Release Bounded ViewerLease + PreviewLayout (Zero Leaks!) ----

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
            bcl <<= 10                   // * 1024 (BrwClient.SIZE)
            t0 = mem64[bsrv + BrowserPreview.work_base]
            bcl += t0

            // Release bounded ViewerLease (<= 2 pins) & PreviewLayout (<= 6 pins) idempotently!
            a0 = bcl
            a1 = mem64[bsrv + BrowserPreview.st]
            invoke pev.viewer_lease_release_all

            a0 = bcl
            a0 += BrwClient.layout
            a1 = mem64[bsrv + BrowserPreview.st]
            invoke pev.preview_layout_release_all

            t0 = mem32[bcl + BrwClient.state]
            if t0 ~= BRW_CL_FREE then
                a2 = mem32[bcl + BrwClient.fd]
                if a2 >=s 0 then
                    a0 = mem32[bsrv + BrowserPreview.epfd]
                    a1 = sys.EPOLL_CTL_DEL
                    a3 = 0
                    a4 = 0
                    invoke epl.ctl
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

// ---- Helper: Compute 64-bit FNV-1a Layout Signature Hash for Encoded-Frame Cache ----

// _brw_layout_hash(arg0=*BrwClient, arg1=*Revision active_rev) -> ret0=u64 hash
align 4
_brw_layout_hash:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
            let bcl @ abi.s0, arev @ abi.s1, h @ abi.s2, prime @ abi.s3, q @ abi.s4
            bcl = a0
            arev = a1
            movi @h, BRW_FNV_OFFSET
            movi @prime, BRW_FNV_PRIME

            // Mix view_mode, scrub_active, focused_quad, solo_quad, cam_sync_mask, split_x/y, lint_warnings
            t0 = mem32[bcl + pev.ViewerLease.view_mode]
            h ^= t0
            h *= prime

            t0 = mem32[bcl + pev.ViewerLease.scrub_active]
            h ^= t0
            h *= prime

            t0 = mem8[bcl + BrwClient.layout + pev.PreviewLayout.focused_quad]
            h ^= t0
            h *= prime

            t0 = mem8[bcl + BrwClient.layout + pev.PreviewLayout.solo_quad]
            h ^= t0
            h *= prime

            t0 = mem8[bcl + BrwClient.layout + pev.PreviewLayout.cam_sync_mask]
            h ^= t0
            h *= prime

            t0 = mem32[bcl + BrwClient.layout + pev.PreviewLayout.split_x_q16]
            h ^= t0
            h *= prime

            t0 = mem32[bcl + BrwClient.layout + pev.PreviewLayout.split_y_q16]
            h ^= t0
            h *= prime

            t0 = mem32[bcl + BrwClient.layout + pev.PreviewLayout.lint_warnings]
            h ^= t0
            h *= prime

            // Mix per-quadrant workspace, source, params, camera state, and resolved revision_id
            q = 0
            while q <u 4 do
                a0 = q
                a0 <<= 7
                a0 += bcl
                a0 += BrwClient.layout

                // ws_kind, src_kind, flags, param0 (64 bits at offset +88)
                t0 = mem64[a0 + pev.QuadSlot.ws_kind]
                h ^= t0
                h *= prime

                t0 = mem64[a0 + pev.QuadSlot.param1]
                h ^= t0
                h *= prime

                // QuadCam (yaw, pitch, pan_x/y/z, zoom = 6 * u64 at +0..+47)
                t0 = mem64[a0 + studio.QuadCam.yaw]
                h ^= t0
                h *= prime
                t0 = mem64[a0 + studio.QuadCam.pitch]
                h ^= t0
                h *= prime
                t0 = mem64[a0 + studio.QuadCam.pan_x]
                h ^= t0
                h *= prime
                t0 = mem64[a0 + studio.QuadCam.pan_y]
                h ^= t0
                h *= prime
                t0 = mem64[a0 + studio.QuadCam.pan_z]
                h ^= t0
                h *= prime
                t0 = mem64[a0 + studio.QuadCam.zoom]
                h ^= t0
                h *= prime

                // Resolved revision_id for quadrant q
                t1 = mem32[bcl + pev.ViewerLease.scrub_active]
                t0 = mem8[a0 + pev.QuadSlot.src_kind]
                if t1 ~= 0 then
                    if t0 == pev.QSRC_LIVE_HEAD then
                        r0 = arev
                    else
                        a0 = bcl
                        a0 += BrwClient.layout
                        a1 = q
                        invoke pev.preview_layout_resolve_rev
                    end
                else
                    a0 = bcl
                    a0 += BrwClient.layout
                    a1 = q
                    invoke pev.preview_layout_resolve_rev
                end
                if r0 == 0 then
                    r0 = arev
                end
                if r0 ~= 0 then
                    t0 = mem64[r0 + abi0.Revision.revision_id]
                else
                    t0 = 0
                end
                h ^= t0
                h *= prime

                q += 1
            end

            r0 = h
        end
        ret
    end

// ---- Helper: Render Single Orthographic/Isometric View into bsrv.fb (No Encode) ----

// _brw_render_single(arg0=*BrowserPreview, arg1=*Revision active_rev, arg2=view_mode)
align 4
_brw_render_single:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(meshes: u64[64], scene_inv: u8[96], cam: u8[112], vp: u8[16], vmode: u64), align 16
            let fb @ abi.s0, rev @ abi.s1, mcnt @ abi.s2, i @ abi.s3
            fb = a0
            fb += BrowserPreview.fb
            rev = a1
            mem64[stack + frame.vmode] = a2

            a0 = rev
            addr_stack @a1, frame.meshes
            a2 = 64
            invoke ev.eval_collect_meshes
            mcnt = r0

            a0 = fb
            invoke studio.studio_clear

            addr_stack @a0, frame.meshes
            a1 = mcnt
            addr_stack @a2, frame.scene_inv
            invoke studio._studio_compute_scene_aabb

            addr_stack @a0, frame.cam
            addr_stack @a1, frame.scene_inv
            a2 = mem32[fb + studio.StudioFb.width]
            t0 = mem32[fb + studio.StudioFb.height]
            if t0 <u a2 then
                a2 = t0
            end
            a3 = mem64[stack + frame.vmode]
            invoke studio.studio_cam_setup

            addr_stack @t0, frame.vp
            t1 = 0
            mem32[t0 + studio.StudioVp.x] = t1:32
            mem32[t0 + studio.StudioVp.y] = t1:32
            t1 = mem32[fb + studio.StudioFb.width]
            mem32[t0 + studio.StudioVp.w] = t1:32
            t1 = mem32[fb + studio.StudioFb.height]
            mem32[t0 + studio.StudioVp.h] = t1:32

            i = 0
            while i <u mcnt do
                t0 = i
                t0 <<= 3
                addr_stack @a1, frame.meshes
                a1 = mem64[a1 + t0]
                a0 = fb
                addr_stack @a2, frame.cam
                addr_stack @a3, frame.vp
                invoke studio.studio_draw_mesh_vp
                i += 1
            end

            a0 = fb
            invoke studio.studio_edge_pass
        end
        ret
    end

// ---- Helper: Render Independent 4-Quadrant Multi-Workspace Layout into bsrv.fb ----

// _brw_render_quad_layout(arg0=*BrowserPreview, arg1=*BrwClient, arg2=*Revision active_rev)
align 4
_brw_render_quad_layout:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(meshes: u64[64], prev_meshes: u64[64], scene_inv: u8[96], cam: u8[112], vp: u8[16], desc: u8[80], hw: u64, hh: u64, solo: u64, qrev: u64, mcnt: u64), align 16
            let fb @ abi.s0, bcl @ abi.s1, arev @ abi.s2, q @ abi.s3, slot @ abi.s4
            fb = a0
            fb += BrowserPreview.fb
            bcl = a1
            arev = a2

            // Compute split pixel coords hw, hh from split_x_q16 / split_y_q16
            t0 = mem32[bcl + BrwClient.layout + pev.PreviewLayout.split_x_q16]
            if t0 == 0 then
                movi @t0, 0x8000
            end
            t1 = mem32[fb + studio.StudioFb.width]
            t0 *= t1
            t0 >>= 16
            if t0 <u 64 then
                t0 = 64
            elseif t0 >u 448 then
                t0 = 448
            end
            mem64[stack + frame.hw] = t0

            t0 = mem32[bcl + BrwClient.layout + pev.PreviewLayout.split_y_q16]
            if t0 == 0 then
                movi @t0, 0x8000
            end
            t1 = mem32[fb + studio.StudioFb.height]
            t0 *= t1
            t0 >>= 16
            if t0 <u 64 then
                t0 = 64
            elseif t0 >u 448 then
                t0 = 448
            end
            mem64[stack + frame.hh] = t0

            t0 = mem8[bcl + BrwClient.layout + pev.PreviewLayout.solo_quad]
            mem64[stack + frame.solo] = t0

            // Iterate quadrants q = 0..3 (or only solo_quad if solo < 4)
            q = 0
            while q <u 4 do
                t0 = mem64[stack + frame.solo]
                t1 = 1
                if t0 <u 4 then
                    if q ~= t0 then
                        t1 = 0
                    end
                end

                if t1 ~= 0 then
                    // Compute viewport rect for quadrant q
                    addr_stack @a0, frame.vp
                    if t0 <u 4 then
                        t1 = 0
                        mem32[a0 + studio.StudioVp.x] = t1:32
                        mem32[a0 + studio.StudioVp.y] = t1:32
                        t1 = mem32[fb + studio.StudioFb.width]
                        mem32[a0 + studio.StudioVp.w] = t1:32
                        t1 = mem32[fb + studio.StudioFb.height]
                        mem32[a0 + studio.StudioVp.h] = t1:32
                    else
                        t1 = q
                        t1 &= 1
                        if t1 == 0 then
                            t1 = 0
                            mem32[a0 + studio.StudioVp.x] = t1:32
                            t1 = mem64[stack + frame.hw]
                            mem32[a0 + studio.StudioVp.w] = t1:32
                        else
                            t1 = mem64[stack + frame.hw]
                            mem32[a0 + studio.StudioVp.x] = t1:32
                            a1 = mem32[fb + studio.StudioFb.width]
                            a1 -= t1
                            mem32[a0 + studio.StudioVp.w] = a1:32
                        end
                        t1 = q
                        t1 &= 2
                        if t1 == 0 then
                            t1 = 0
                            mem32[a0 + studio.StudioVp.y] = t1:32
                            t1 = mem64[stack + frame.hh]
                            mem32[a0 + studio.StudioVp.h] = t1:32
                        else
                            t1 = mem64[stack + frame.hh]
                            mem32[a0 + studio.StudioVp.y] = t1:32
                            a1 = mem32[fb + studio.StudioFb.height]
                            a1 -= t1
                            mem32[a0 + studio.StudioVp.h] = a1:32
                        end
                    end

                    slot = q
                    slot <<= 7
                    slot += bcl
                    slot += BrwClient.layout

                    // Resolve effective *Revision for quadrant q (respecting scrub_active for QSRC_LIVE_HEAD)
                    t0 = mem32[bcl + pev.ViewerLease.scrub_active]
                    t1 = mem8[slot + pev.QuadSlot.src_kind]
                    if t0 ~= 0 then
                        if t1 == pev.QSRC_LIVE_HEAD then
                            r0 = arev
                        else
                            a0 = bcl
                            a0 += BrwClient.layout
                            a1 = q
                            invoke pev.preview_layout_resolve_rev
                        end
                    else
                        a0 = bcl
                        a0 += BrwClient.layout
                        a1 = q
                        invoke pev.preview_layout_resolve_rev
                    end
                    if r0 == 0 then
                        r0 = arev
                    end
                    mem64[stack + frame.qrev] = r0

                    // Collect meshes for qrev
                    if r0 ~= 0 then
                        a0 = r0
                        addr_stack @a1, frame.meshes
                        a2 = 64
                        invoke ev.eval_collect_meshes
                        mem64[stack + frame.mcnt] = r0
                    else
                        t0 = 0
                        mem64[stack + frame.mcnt] = t0
                    end

                    // Compute scene AABB & camera from per-quadrant QuadCam
                    addr_stack @a0, frame.meshes
                    a1 = mem64[stack + frame.mcnt]
                    addr_stack @a2, frame.scene_inv
                    invoke studio._studio_compute_scene_aabb

                    addr_stack @a0, frame.vp
                    a2 = mem32[a0 + studio.StudioVp.w]
                    t0 = mem32[a0 + studio.StudioVp.h]
                    if t0 <u a2 then
                        a2 = t0
                    end
                    addr_stack @a0, frame.cam
                    addr_stack @a1, frame.scene_inv
                    a3 = slot                        // QuadSlot.cam is at +0
                    invoke studio.studio_cam_from_quad

                    // Clear quadrant viewport
                    a0 = fb
                    addr_stack @a1, frame.vp
                    a2 = 0
                    invoke studio.studio_clear_vp

                    // Build StudioPaneDesc for studio_render_pane_ws
                    addr_stack @a0, frame.desc
                    a1 = studio.StudioPaneDesc.SIZE
                    invoke mem.zero

                    addr_stack @a0, frame.desc
                    mem64[a0 + studio.StudioPaneDesc.fb] = fb
                    addr_stack @t0, frame.vp
                    mem64[a0 + studio.StudioPaneDesc.vp] = t0
                    addr_stack @t0, frame.cam
                    mem64[a0 + studio.StudioPaneDesc.cam] = t0
                    addr_stack @t0, frame.meshes
                    mem64[a0 + studio.StudioPaneDesc.arr] = t0
                    t0 = mem64[stack + frame.mcnt]
                    mem64[a0 + studio.StudioPaneDesc.cnt] = t0
                    t0 = mem8[slot + pev.QuadSlot.ws_kind]
                    mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32

                    // Domain params: Diagnostics/Timeline use rev_id & lint_warnings; others use slot.param0/1
                    if t0 == pev.WS_DIAGNOSTICS then
                        t1 = mem64[stack + frame.qrev]
                        if t1 ~= 0 then
                            t1 = mem64[t1 + abi0.Revision.revision_id]
                        end
                        mem64[a0 + studio.StudioPaneDesc.param0] = t1
                        t1 = mem32[bcl + BrwClient.layout + pev.PreviewLayout.lint_warnings]
                        mem64[a0 + studio.StudioPaneDesc.param1] = t1
                    elseif t0 == pev.WS_TIMELINE then
                        t1 = mem64[stack + frame.qrev]
                        if t1 ~= 0 then
                            t1 = mem64[t1 + abi0.Revision.revision_id]
                        end
                        mem64[a0 + studio.StudioPaneDesc.param0] = t1
                        t1 = mem64[slot + pev.QuadSlot.param1]
                        mem64[a0 + studio.StudioPaneDesc.param1] = t1
                    else
                        t1 = mem32[slot + pev.QuadSlot.param0]
                        mem64[a0 + studio.StudioPaneDesc.param0] = t1
                        t1 = mem64[slot + pev.QuadSlot.param1]
                        mem64[a0 + studio.StudioPaneDesc.param1] = t1
                    end

                    // If QSRC_DIFF_VIEW, highlight newly added/changed meshes vs prev_rev
                    t0 = mem8[slot + pev.QuadSlot.src_kind]
                    if t0 == pev.QSRC_DIFF_VIEW then
                        a1 = mem64[bcl + BrwClient.layout + pev.PreviewLayout.prev_rev]
                        if a1 ~= 0 then
                            a0 = a1
                            addr_stack @a1, frame.prev_meshes
                            a2 = 64
                            invoke ev.eval_collect_meshes
                            // Highlight meshes at indices >= prev_cnt (or all if counts match)
                            t0 = mem64[stack + frame.mcnt]
                            if t0 >u r0 then
                                t1 = 0
                                a2 = r0
                                while a2 <u t0 do
                                    if a2 <u 32 then
                                        a3 = 1
                                        a1 = a2
                                        while a1 >u 0 do
                                            a3 <<= 1
                                            a1 -= 1
                                        end
                                        t1 |= a3
                                    end
                                    a2 += 1
                                end
                            else
                                movi @t1, 0xFFFFFFFF
                            end
                        else
                            movi @t1, 0xFFFFFFFF
                        end
                        addr_stack @a0, frame.desc
                        mem32[a0 + studio.StudioPaneDesc.diff_mask] = t1:32
                    end

                    // Render quadrant workspace & run viewport-scoped edge pass
                    addr_stack @a0, frame.desc
                    invoke studio.studio_render_pane_ws

                    a0 = fb
                    addr_stack @a1, frame.vp
                    invoke studio.studio_edge_pass_vp
                end

                q += 1
            end

            // Draw crisp 1px quadrant dividers + focused_quad accent highlight in 2x2 mode
            t0 = mem64[stack + frame.solo]
            if t0 >=u 4 then
                let rgba @ abi.s3, fb_w @ abi.s4
                rgba = mem64[fb + studio.StudioFb.rgba]
                fb_w = mem32[fb + studio.StudioFb.width]

                // Horizontal 1px divider at y = hh
                a0 = 0
                movi @a2, studio.STUDIO_DIV_RGBA
                t1 = mem64[stack + frame.hh]
                t1 *= fb_w
                while a0 <u fb_w do
                    t0 = t1
                    t0 += a0
                    t0 <<= 2
                    mem32[rgba + t0] = a2:32
                    a0 += 1
                end

                // Vertical 1px divider at x = hw
                a0 = 0
                a1 = mem32[fb + studio.StudioFb.height]
                a3 = mem64[stack + frame.hw]
                while a0 <u a1 do
                    t0 = a0
                    t0 *= fb_w
                    t0 += a3
                    t0 <<= 2
                    mem32[rgba + t0] = a2:32
                    a0 += 1
                end

                // Focused quadrant 1px accent highlight border (STUDIO_FOCUS_RGBA)
                a1 = mem8[bcl + BrwClient.layout + pev.PreviewLayout.focused_quad]
                if a1 <u 4 then
                    // Compute [fx0, fx1) x [fy0, fy1)
                    t0 = a1
                    t0 &= 1
                    if t0 == 0 then
                        a0 = 0
                        a2 = mem64[stack + frame.hw]
                    else
                        a0 = mem64[stack + frame.hw]
                        a2 = fb_w
                    end
                    t0 = a1
                    t0 &= 2
                    if t0 == 0 then
                        a1 = 0
                        a3 = mem64[stack + frame.hh]
                    else
                        a1 = mem64[stack + frame.hh]
                        a3 = mem32[fb + studio.StudioFb.height]
                    end

                    if a2 >u a0 then
                        if a3 >u a1 then
                            movi @t1, studio.STUDIO_FOCUS_RGBA
                            // Top & bottom border rows: fy0 and fy1-1
                            let bpx @ abi.arg4, bpy1 @ abi.arg5
                            bpy1 = a3
                            bpy1 -= 1
                            bpx = a0
                            while bpx <u a2 do
                                t0 = a1
                                t0 *= fb_w
                                t0 += bpx
                                t0 <<= 2
                                mem32[rgba + t0] = t1:32
                                t0 = bpy1
                                t0 *= fb_w
                                t0 += bpx
                                t0 <<= 2
                                mem32[rgba + t0] = t1:32
                                bpx += 1
                            end
                            // Left & right border columns: fx0 and fx1-1
                            bpy1 = a2
                            bpy1 -= 1
                            bpx = a1
                            while bpx <u a3 do
                                t0 = bpx
                                t0 *= fb_w
                                t0 += a0
                                t0 <<= 2
                                mem32[rgba + t0] = t1:32
                                t0 = bpx
                                t0 *= fb_w
                                t0 += bpy1
                                t0 <<= 2
                                mem32[rgba + t0] = t1:32
                                bpx += 1
                            end
                        end
                    end
                end
            end
        end
        ret
    end

// ---- Helper: Push Compact Live MCP Telemetry HUD JSON Frame (0 MCP Tokens) ----

// _brw_send_hud(arg0=*BrowserPreview, arg1=slot_idx) -> ret0=REGI_OK / REGI_ERR_IO
align 4
_brw_send_hud:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(jw: u8[32], jbuf: u8[256], wsbuf: u8[320]), align 16
            let bsrv @ abi.s0, bcl @ abi.s1, jwp @ abi.s2
            bsrv = a0
            bcl = a1
            bcl <<= 10
            t0 = mem64[bsrv + BrowserPreview.work_base]
            bcl += t0

            addr_stack @jwp, frame.jw
            a0 = jwp
            addr_stack @a1, frame.jbuf
            a2 = 256
            invoke js.writer_init

            // {"type":"hud","rev":
            a0 = jwp
            addr @a1, s_hud_p1
            a2 = 20
            invoke js.writer_raw

            a0 = jwp
            a1 = mem64[bsrv + BrowserPreview.hud_rev]
            invoke js.writer_u64

            // ,"op":
            a0 = jwp
            addr @a1, s_hud_p2
            a2 = 6
            invoke js.writer_raw

            // Measure NUL-terminated op_label length (<= 23)
            a1 = bsrv
            a1 += BrowserPreview.hud_op
            a2 = 0
            while a2 <u 23 do
                t0 = mem8[a1 + a2]
                if t0 == 0 then
                    break
                end
                a2 += 1
            end
            a0 = jwp
            invoke js.writer_string

            // ,"in_flight":
            a0 = jwp
            addr @a1, s_hud_p3
            a2 = 13
            invoke js.writer_raw

            a0 = jwp
            a1 = mem32[bsrv + BrowserPreview.hud_in_flight]
            invoke js.writer_u64

            // ,"lint":
            a0 = jwp
            addr @a1, s_hud_p4
            a2 = 8
            invoke js.writer_raw

            a0 = jwp
            a1 = mem32[bsrv + BrowserPreview.hud_lint]
            invoke js.writer_u64

            // }
            a0 = jwp
            addr @a1, s_hud_p5
            a2 = 1
            invoke js.writer_raw

            t0 = mem32[jwp + js.JsonWriter.err]
            if t0 ~= 0 then
                r0 = abi0.REGI_ERR_CAP
            else
                a0 = ws.WS_FIN | ws.WS_OP_TEXT
                a1 = 0
                addr_stack @a2, frame.jbuf
                a3 = mem64[jwp + js.JsonWriter.len]
                addr_stack @a4, frame.wsbuf
                a5 = 320
                invoke ws.encode_frame
                if r1 == 0 then
                    r0 = abi0.REGI_ERR_CAP
                else
                    a2 = r0
                    a0 = mem32[bcl + BrwClient.fd]
                    addr_stack @a1, frame.wsbuf
                    invoke net.send_all
                    if r0 <s 0 then
                        r0 = abi0.REGI_ERR_IO
                    else
                        invoke epl.clock_monotonic_ns
                        mem64[bcl + BrwClient.last_active_ns] = r0
                        r0 = abi0.REGI_OK
                    end
                end
            end
        end
        ret
    end

// ---- Helper: Deduplicated 4-Entry Cached Render & Encode (PNG or QOI) + 30-Byte Header Binary WS Frame ----

// _brw_send_frame(arg0=*BrowserPreview, arg1=slot_idx) -> ret0=REGI_OK / REGI_ERR_IO / REGI_ERR_CAP
align 4
_brw_send_frame:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(qoi_bb: u8[32], rev_id: u64, prev_id: u64, lhash: u64, codec: u64, enc_ptr: u64, enc_len: u64, pkt_p: u64, ws_p: u64), align 16
            let bsrv @ abi.s0, bcl @ abi.s1, rev @ abi.s2, cmeta @ abi.s3, hit @ abi.s4
            bsrv = a0
            bcl = a1
            bcl <<= 10
            t0 = mem64[bsrv + BrowserPreview.work_base]
            bcl += t0

            a0 = bcl
            invoke pev.viewer_lease_active_rev
            if r0 == 0 then
                r0 = abi0.REGI_OK
            else
                rev = r0
                t0 = mem64[rev + abi0.Revision.revision_id]
                mem64[stack + frame.rev_id] = t0

                // Compute prev_rev_id (0 if scrubbing or no prev_rev)
                t0 = 0
                t1 = mem32[bcl + pev.ViewerLease.scrub_active]
                if t1 == 0 then
                    t1 = mem64[bcl + BrwClient.layout + pev.PreviewLayout.prev_rev]
                    if t1 ~= 0 then
                        t0 = mem64[t1 + abi0.Revision.revision_id]
                    end
                end
                mem64[stack + frame.prev_id] = t0

                t0 = mem32[bcl + BrwClient.codec]
                if t0 ~= BRW_CODEC_QOI then
                    t0 = BRW_CODEC_PNG
                end
                mem64[stack + frame.codec] = t0

                // Compute layout signature hash
                a0 = bcl
                a1 = rev
                invoke _brw_layout_hash
                mem64[stack + frame.lhash] = r0

                // Probe 4-entry deduplicated encoded-frame cache!
                cmeta = mem64[bsrv + BrowserPreview.work_base]
                movi @t0, BRW_OFF_CACHE_META
                cmeta += t0
                hit = 0
                t0 = 0
                mem64[stack + frame.enc_ptr] = t0
                mem64[stack + frame.enc_len] = t0

                a0 = 0
                while a0 <u BRW_CACHE_SLOTS do
                    a1 = a0
                    a1 <<= 6                         // * 64 (FrameCacheMeta.SIZE)
                    a1 += cmeta
                    t0 = mem32[a1 + FrameCacheMeta.valid]
                    if t0 ~= 0 then
                        t0 = mem64[a1 + FrameCacheMeta.rev_id]
                        t1 = mem64[stack + frame.rev_id]
                        if t0 == t1 then
                            t0 = mem64[a1 + FrameCacheMeta.prev_rev_id]
                            t1 = mem64[stack + frame.prev_id]
                            if t0 == t1 then
                                t0 = mem64[a1 + FrameCacheMeta.layout_hash]
                                t1 = mem64[stack + frame.lhash]
                                if t0 == t1 then
                                    t0 = mem32[a1 + FrameCacheMeta.codec]
                                    t1 = mem64[stack + frame.codec]
                                    if t0 == t1 then
                                        t0 = mem64[bsrv + BrowserPreview.cache_base]
                                        if t0 ~= 0 then
                                            t1 = a0
                                            t1 <<= 19 // * 524288 (512 KiB)
                                            t0 += t1
                                            mem64[stack + frame.enc_ptr] = t0
                                            t1 = mem64[a1 + FrameCacheMeta.data_len]
                                            mem64[stack + frame.enc_len] = t1
                                            hit = 1
                                            break
                                        end
                                    end
                                end
                            end
                        end
                    end
                    a0 += 1
                end

                // Cache MISS -> render framebuffer & encode in requested codec (PNG or QOI)
                if hit == 0 then
                    t0 = mem32[bcl + pev.ViewerLease.view_mode]
                    if t0 == 4 then
                        a0 = bsrv
                        a1 = bcl
                        a2 = rev
                        invoke _brw_render_quad_layout
                    else
                        a0 = bsrv
                        a1 = rev
                        a2 = t0
                        invoke _brw_render_single
                    end

                    t0 = mem64[stack + frame.codec]
                    if t0 == BRW_CODEC_QOI then
                        addr_stack @a0, frame.qoi_bb
                        a1 = mem64[bsrv + BrowserPreview.fb + studio.StudioFb.png_out]
                        a2 = mem64[bsrv + BrowserPreview.fb + studio.StudioFb.png_cap]
                        invoke bb.init

                        a0 = mem64[bsrv + BrowserPreview.fb + studio.StudioFb.rgba]
                        a1 = mem32[bsrv + BrowserPreview.fb + studio.StudioFb.width]
                        a2 = mem32[bsrv + BrowserPreview.fb + studio.StudioFb.height]
                        addr_stack @a3, frame.qoi_bb
                        invoke imgio.qoi_encode_rgba8
                        if r0 == abi0.REGI_OK then
                            addr_stack @a0, frame.qoi_bb
                            invoke bb.len
                            mem64[stack + frame.enc_len] = r0
                            t0 = mem64[bsrv + BrowserPreview.fb + studio.StudioFb.png_out]
                            mem64[stack + frame.enc_ptr] = t0
                        end
                    else
                        a0 = mem64[bsrv + BrowserPreview.fb + studio.StudioFb.rgba]
                        a1 = mem32[bsrv + BrowserPreview.fb + studio.StudioFb.width]
                        a2 = mem32[bsrv + BrowserPreview.fb + studio.StudioFb.height]
                        a3 = mem64[bsrv + BrowserPreview.fb + studio.StudioFb.png_out]
                        a4 = mem64[bsrv + BrowserPreview.fb + studio.StudioFb.png_cap]
                        a5 = bsrv
                        a5 += BrowserPreview.fb + studio.StudioFb.png_scratch
                        invoke png.encode
                        if r1 ~= 0 then
                            mem64[stack + frame.enc_len] = r0
                            t0 = mem64[bsrv + BrowserPreview.fb + studio.StudioFb.png_out]
                            mem64[stack + frame.enc_ptr] = t0
                        end
                    end

                    // Populate cache slot on successful encode if size <= 512 KiB
                    t0 = mem64[stack + frame.enc_ptr]
                    if t0 ~= 0 then
                        t1 = mem64[stack + frame.enc_len]
                        movi @a2, BRW_CACHE_SLOT_BYTES
                        if t1 <=u a2 then
                            a0 = mem64[bsrv + BrowserPreview.cache_base]
                            if a0 ~= 0 then
                                a1 = mem32[bsrv + BrowserPreview.cache_next]
                                a1 &= 3
                                t0 = a1
                                t0 += 1
                                t0 &= 3
                                mem32[bsrv + BrowserPreview.cache_next] = t0:32

                                // Copy encoded bytes into cache slot
                                t0 = a1
                                t0 <<= 19
                                a0 += t0
                                a2 = t1
                                a1 = mem64[stack + frame.enc_ptr]
                                invoke mem.copy

                                // Update FrameCacheMeta for evicted slot (cache_next - 1) & 3
                                a1 = mem32[bsrv + BrowserPreview.cache_next]
                                a1 -= 1
                                a1 &= 3
                                a1 <<= 6
                                a1 += cmeta
                                t0 = mem64[stack + frame.rev_id]
                                mem64[a1 + FrameCacheMeta.rev_id] = t0
                                t0 = mem64[stack + frame.prev_id]
                                mem64[a1 + FrameCacheMeta.prev_rev_id] = t0
                                t0 = mem64[stack + frame.lhash]
                                mem64[a1 + FrameCacheMeta.layout_hash] = t0
                                t0 = mem64[stack + frame.codec]
                                mem32[a1 + FrameCacheMeta.codec] = t0:32
                                t0 = 1
                                mem32[a1 + FrameCacheMeta.valid] = t0:32
                                t0 = mem64[stack + frame.enc_len]
                                mem64[a1 + FrameCacheMeta.data_len] = t0
                            end
                        end
                    end
                end

                // Verify we have encoded bytes and they fit in packet scratch (<= 655330 B)
                t0 = mem64[stack + frame.enc_ptr]
                t1 = mem64[stack + frame.enc_len]
                movi @a2, 655330
                if t0 == 0 then
                    r0 = abi0.REGI_ERR_IO
                elseif t1 == 0 then
                    r0 = abi0.REGI_ERR_IO
                elseif t1 >u a2 then
                    r0 = abi0.REGI_ERR_CAP
                else
                    // Assemble frozen 30-byte LE binary header + encoded payload in work_base + BRW_OFF_PKT
                    t0 = mem64[bsrv + BrowserPreview.work_base]
                    movi @t1, BRW_OFF_PKT
                    t0 += t1
                    mem64[stack + frame.pkt_p] = t0

                    t1 = mem64[stack + frame.rev_id]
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
                    t1 = mem64[stack + frame.codec]
                    mem8[t0 + 28] = t1                  // [28] codec = 1 (PNG) or 2 (QOI)
                    t1 = mem32[bcl + pev.ViewerLease.view_mode]
                    t1 <<= 1
                    a0 = mem32[bcl + pev.ViewerLease.scrub_active]
                    a0 &= 1
                    t1 |= a0
                    mem8[t0 + 29] = t1                  // [29] flags = (view_mode<<1)|scrub_active

                    // Copy encoded payload right after 30-byte header
                    a0 = t0
                    a0 += BRW_WS_HDR_LEN
                    a1 = mem64[stack + frame.enc_ptr]
                    a2 = mem64[stack + frame.enc_len]
                    invoke mem.copy

                    // Wrap in unmasked server->client RFC 6455 binary WebSocket frame!
                    t0 = mem64[bsrv + BrowserPreview.work_base]
                    movi @t1, BRW_OFF_WS_OUT
                    t0 += t1
                    mem64[stack + frame.ws_p] = t0

                    a0 = ws.WS_FIN | ws.WS_OP_BIN
                    a1 = 0
                    a2 = mem64[stack + frame.pkt_p]
                    a3 = mem64[stack + frame.enc_len]
                    a3 += BRW_WS_HDR_LEN
                    a4 = t0
                    movi @a5, 720896
                    invoke ws.encode_frame
                    if r1 == 0 then
                        r0 = abi0.REGI_ERR_CAP
                    else
                        a2 = r0
                        a0 = mem32[bcl + BrwClient.fd]
                        a1 = mem64[stack + frame.ws_p]
                        invoke net.send_all
                        if r0 <s 0 then
                            r0 = abi0.REGI_ERR_IO
                        else
                            t0 = 0
                            mem32[bcl + BrwClient.dirty] = t0:32
                            invoke epl.clock_monotonic_ns
                            mem64[bcl + BrwClient.last_active_ns] = r0
                            r0 = abi0.REGI_OK
                        end
                    end
                end
            end
        end
        ret
    end

// ---- Security Validation Helpers (Strict Host, Origin, and ?token= Constant-Time Auth) ----

// _brw_check_host(arg0=val_ptr, arg1=val_len) -> ret0=1 valid / 0 invalid
// Accepts ONLY "localhost" or "127.0.0.1" followed by end-of-value, ':', space, '\r', or '\n'.
align 4
_brw_check_host:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, align 16
            let ptr @ abi.s0, vlen @ abi.s1
            ptr = a0
            vlen = a1
            r0 = 0
            if ptr ~= 0 then
                if vlen >=u 9 then
                    a0 = ptr
                    addr @a1, s_host_127
                    a2 = 9
                    invoke mem.eq
                    if r0 == 0 then
                        a0 = ptr
                        addr @a1, s_host_local
                        a2 = 9
                        invoke mem.eq
                    end
                    if r0 ~= 0 then
                        if vlen == 9 then
                            r0 = 1
                        else
                            t0 = mem8[ptr + 9]
                            if t0 == ':' then
                                r0 = 1
                            elseif t0 == ' ' then
                                r0 = 1
                            elseif t0 == 13 then
                                r0 = 1
                            elseif t0 == 10 then
                                r0 = 1
                            else
                                r0 = 0
                            end
                        end
                    end
                end
            end
        end
        ret
    end

// _brw_check_origin(arg0=val_ptr, arg1=val_len) -> ret0=1 valid / 0 invalid
// Accepts ONLY http(s)://localhost or http(s)://127.0.0.1 followed by end, ':', '/', space, '\r', or '\n'.
align 4
_brw_check_origin:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let ptr @ abi.s0, vlen @ abi.s1, plen @ abi.s2
            ptr = a0
            vlen = a1
            plen = 0

            if ptr ~= 0 then
                if vlen >=u 16 then
                    a0 = ptr
                    addr @a1, s_orig_h_loc
                    a2 = 16
                    invoke mem.eq
                    if r0 ~= 0 then
                        plen = 16
                    else
                        a0 = ptr
                        addr @a1, s_orig_h_127
                        a2 = 16
                        invoke mem.eq
                        if r0 ~= 0 then
                            plen = 16
                        end
                    end
                end

                if plen == 0 then
                    if vlen >=u 17 then
                        a0 = ptr
                        addr @a1, s_orig_hs_loc
                        a2 = 17
                        invoke mem.eq
                        if r0 ~= 0 then
                            plen = 17
                        else
                            a0 = ptr
                            addr @a1, s_orig_hs_127
                            a2 = 17
                            invoke mem.eq
                            if r0 ~= 0 then
                                plen = 17
                            end
                        end
                    end
                end
            end

            r0 = 0
            if plen ~= 0 then
                if vlen == plen then
                    r0 = 1
                else
                    t0 = mem8[ptr + plen]
                    if t0 == ':' then
                        r0 = 1
                    elseif t0 == '/' then
                        r0 = 1
                    elseif t0 == ' ' then
                        r0 = 1
                    elseif t0 == 13 then
                        r0 = 1
                    elseif t0 == 10 then
                        r0 = 1
                    end
                end
            end
        end
        ret
    end

// _brw_check_query_token(arg0=q_ptr, arg1=q_len, arg2=tok_ptr, arg3=tok_len) -> ret0=1 match / 0 no
// Scans query string for parameter "token=<tok>" and compares value via constant-time mem.ct_eq.
align 4
_brw_check_query_token:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(seg_end: u64), align 16
            let qp @ abi.s0, qlen @ abi.s1, tptr @ abi.s2, tlen @ abi.s3, pos @ abi.s4
            qp = a0
            qlen = a1
            tptr = a2
            tlen = a3
            pos = 0
            r0 = 0

            if qp ~= 0 then
                if tlen >u 0 then
                    while pos <u qlen do
                        // Find next '&' or end of query string
                        t0 = pos
                        while t0 <u qlen do
                            t1 = mem8[qp + t0]
                            if t1 == '&' then
                                break
                            end
                            t0 += 1
                        end
                        mem64[stack + frame.seg_end] = t0

                        // Check if segment has length == 6 + tlen and starts with "token="
                        t0 -= pos
                        t1 = tlen
                        t1 += 6
                        if t0 == t1 then
                            a0 = qp
                            a0 += pos
                            addr @a1, s_token_pre
                            a2 = 6
                            invoke mem.eq
                            if r0 ~= 0 then
                                a0 = qp
                                a0 += pos
                                a0 += 6
                                a1 = tptr
                                a2 = tlen
                                invoke mem.ct_eq
                                if r0 ~= 0 then
                                    r0 = 1
                                    break
                                end
                            end
                        end

                        pos = mem64[stack + frame.seg_end]
                        pos += 1
                        r0 = 0
                    end
                end
            end
        end
        ret
    end

// ---- HTTP/1.1 Request Handler (GET /, GET /health, GET /ws Upgrade + Strict Security Hardening) ----

// _brw_handle_http(arg0=*BrowserPreview, arg1=slot_idx) -> ret0=1 keep / 0 close
align 4
_brw_handle_http:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(req: u8[72], accept28: u8[32], slot_i: u64, host_ok: u64, auth_ok: u64, is_ws: u64, key_p: u64, key_l: u64), align 16
            let bsrv @ abi.s0, bcl @ abi.s1, rbuf @ abi.s2, hbuf @ abi.s3
            bsrv = a0
            mem64[stack + frame.slot_i] = a1

            bcl = a1
            bcl <<= 10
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
            invoke http.parse_request
            if r0 == http.HTTP_INCOMPLETE then
                r0 = 1
            elseif r0 ~= http.HTTP_OK then
                r0 = 0
            else
                // Pre-check whether request path is "/ws"
                t0 = 0
                mem64[stack + frame.is_ws] = t0
                addr_stack @t0, frame.req
                a0 = mem32[t0 + http.HttpRequest.path_off]
                a0 += rbuf
                a1 = mem32[t0 + http.HttpRequest.path_len]
                mem64[stack + frame.key_p] = a0
                mem64[stack + frame.key_l] = a1
                if a1 == 3 then
                    addr @a1, s_path_ws
                    a2 = 3
                    invoke mem.eq
                    if r0 ~= 0 then
                        t0 = 1
                        mem64[stack + frame.is_ws] = t0
                    end
                end

                // 1. Strict Host header validation (missing or invalid Host -> 403 Forbidden!)
                t0 = 0
                mem64[stack + frame.host_ok] = t0
                addr_stack @a0, frame.req
                a1 = mem32[a0 + http.HttpRequest.hdr_end]
                a0 = rbuf
                addr @a2, s_hdr_host
                a3 = 4
                invoke http.find_header
                if r0 ~= 0 then
                    a0 = r0
                    a1 = r1
                    invoke _brw_check_host
                    mem64[stack + frame.host_ok] = r0
                end

                // 2. Strict Origin header validation on /ws (if Origin present -> must be http(s)://localhost or 127.0.0.1!)
                t0 = mem64[stack + frame.host_ok]
                if t0 ~= 0 then
                    t1 = mem64[stack + frame.is_ws]
                    if t1 ~= 0 then
                        addr_stack @a0, frame.req
                        a1 = mem32[a0 + http.HttpRequest.hdr_end]
                        a0 = rbuf
                        addr @a2, s_hdr_origin
                        a3 = 6
                        invoke http.find_header
                        if r0 ~= 0 then
                            a0 = r0
                            a1 = r1
                            invoke _brw_check_origin
                            mem64[stack + frame.host_ok] = r0
                        end
                    end
                end

                t0 = mem64[stack + frame.host_ok]
                if t0 == 0 then
                    a0 = hbuf
                    movi @a1, 65536
                    a2 = 403
                    addr @a3, s_ct_text
                    addr @a4, s_body_403
                    a5 = 9
                    invoke http.build_response
                    if r0 >s 0 then
                        a2 = r0
                        a0 = mem32[bcl + BrwClient.fd]
                        a1 = hbuf
                        invoke net.send_all
                    end
                    r0 = 0
                else
                    // 3. Optional --preview-token auth: Bearer header OR /ws?token=<tok> (constant-time mem.ct_eq!)
                    t0 = 1
                    mem64[stack + frame.auth_ok] = t0
                    t1 = mem64[bsrv + BrowserPreview.token_len]
                    if t1 >u 0 then
                        t0 = 0
                        mem64[stack + frame.auth_ok] = t0

                        // Check Authorization: Bearer <tok>
                        addr_stack @a0, frame.req
                        a1 = mem32[a0 + http.HttpRequest.hdr_end]
                        a0 = rbuf
                        addr @a2, s_hdr_auth
                        a3 = 13
                        invoke http.find_header
                        t0 = mem64[bsrv + BrowserPreview.token_len]
                        t0 += 7
                        if r0 ~= 0 then
                            if r1 == t0 then
                                mem64[stack + frame.accept28] = r0
                                a0 = r0
                                addr @a1, s_bearer_pre
                                a2 = 7
                                invoke mem.eq
                                if r0 ~= 0 then
                                    a0 = mem64[stack + frame.accept28]
                                    a0 += 7
                                    a1 = mem64[bsrv + BrowserPreview.token_ptr]
                                    a2 = mem64[bsrv + BrowserPreview.token_len]
                                    invoke mem.ct_eq
                                    if r0 ~= 0 then
                                        t0 = 1
                                        mem64[stack + frame.auth_ok] = t0
                                    end
                                end
                            end
                        end

                        // If still unauthorized and path is /ws, check ?token=<tok>
                        t0 = mem64[stack + frame.auth_ok]
                        if t0 == 0 then
                            t1 = mem64[stack + frame.is_ws]
                            if t1 ~= 0 then
                                addr_stack @t0, frame.req
                                a1 = mem32[t0 + http.HttpRequest.query_len]
                                if a1 >u 0 then
                                    a0 = mem32[t0 + http.HttpRequest.query_off]
                                    a0 += rbuf
                                    a2 = mem64[bsrv + BrowserPreview.token_ptr]
                                    a3 = mem64[bsrv + BrowserPreview.token_len]
                                    invoke _brw_check_query_token
                                    if r0 ~= 0 then
                                        t0 = 1
                                        mem64[stack + frame.auth_ok] = t0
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
                        invoke http.build_response
                        if r0 >s 0 then
                            a2 = r0
                            a0 = mem32[bcl + BrwClient.fd]
                            a1 = hbuf
                            invoke net.send_all
                        end
                        r0 = 0
                    else
                        // Route GET /, GET /health, GET /ws
                        a0 = mem64[stack + frame.key_p]
                        a1 = mem64[stack + frame.key_l]
                        t0 = mem64[stack + frame.is_ws]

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
                                invoke http.build_response
                                if r0 >s 0 then
                                    a2 = r0
                                    a0 = mem32[bcl + BrwClient.fd]
                                    a1 = hbuf
                                    invoke net.send_all
                                end
                            end
                            r0 = 0
                        elseif t0 ~= 0 then
                            // RFC 6455 Upgrade: find Sec-WebSocket-Key -> ws.accept_key -> 101 Switching Protocols!
                            addr_stack @a0, frame.req
                            a1 = mem32[a0 + http.HttpRequest.hdr_end]
                            a0 = rbuf
                            addr @a2, s_hdr_ws_key
                            a3 = 17
                            invoke http.find_header
                            if r0 == 0 then
                                r0 = 0
                            else
                                a1 = r1
                                a0 = r0
                                addr_stack @a2, frame.accept28
                                a3 = 32
                                invoke ws.accept_key
                                if r1 == 0 then
                                    r0 = 0
                                else
                                    addr_stack @a0, frame.accept28
                                    a1 = hbuf
                                    movi @a2, 65536
                                    invoke http.build_ws_upgrade
                                    if r0 <s 0 then
                                        r0 = 0
                                    else
                                        a2 = r0
                                        a0 = mem32[bcl + BrwClient.fd]
                                        a1 = hbuf
                                        invoke net.send_all
                                        if r0 <s 0 then
                                            r0 = 0
                                        else
                                            // Promote client to BRW_CL_WS, sync ViewerLease + PreviewLayout & push initial PNG frame!
                                            t0 = BRW_CL_WS
                                            mem32[bcl + BrwClient.state] = t0:32
                                            t0 = 0
                                            mem32[bcl + BrwClient.recv_len] = t0:32
                                            t0 = 4                  // default Quad 4-view
                                            mem32[bcl + pev.ViewerLease.view_mode] = t0:32
                                            t0 = BRW_CODEC_PNG      // default PNG for backwards compatibility
                                            mem32[bcl + BrwClient.codec] = t0:32

                                            a0 = bcl
                                            a1 = mem64[bsrv + BrowserPreview.st]
                                            invoke pev.viewer_lease_sync_live

                                            a0 = bcl
                                            a0 += BrwClient.layout
                                            a1 = mem64[bsrv + BrowserPreview.st]
                                            invoke pev.preview_layout_sync_live

                                            // Copy current server HUD state into client layout
                                            t0 = mem32[bsrv + BrowserPreview.hud_in_flight]
                                            mem32[bcl + BrwClient.layout + pev.PreviewLayout.op_in_flight] = t0:32
                                            t0 = mem32[bsrv + BrowserPreview.hud_lint]
                                            mem32[bcl + BrwClient.layout + pev.PreviewLayout.lint_warnings] = t0:32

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
                                invoke http.build_response
                                if r0 >s 0 then
                                    a2 = r0
                                    a0 = mem32[bcl + BrwClient.fd]
                                    a1 = hbuf
                                    invoke net.send_all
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
                            invoke http.build_response
                            if r0 >s 0 then
                                a2 = r0
                                a0 = mem32[bcl + BrwClient.fd]
                                a1 = hbuf
                                invoke net.send_all
                            end
                            r0 = 0
                        end
                    end
                end
            end
        end
        ret
    end

// ---- RFC 6455 Pipelined WebSocket Frame Handler (View/Scrub/Live/Quad/Preset/Layout/Cam/Codec/Ping/Close) ----

// _brw_handle_ws(arg0=*BrowserPreview, arg1=slot_idx) -> ret0=1 keep / 0 close
align 4
_brw_handle_ws:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(wf: u8[24], doc: u8[32], toks: u8[768], pong_buf: u8[160], slot_i: u64, total_f: u64, pay_p: u64, pay_l: u64, cmd_tok: u64, p_q: u64, p_ws: u64, p_src: u64, p_rev: u64, dyaw_f: u64, dpitch_f: u64, dzoom_f: u64, mask_q: u64, keep: u64), align 16
            let bsrv @ abi.s0, bcl @ abi.s1, rbuf @ abi.s2, docp @ abi.s3, k @ abi.s4
            bsrv = a0
            mem64[stack + frame.slot_i] = a1

            bcl = a1
            bcl <<= 10
            t0 = mem64[bsrv + BrowserPreview.work_base]
            bcl += t0

            rbuf = a1
            rbuf <<= 13
            rbuf += t0
            movi @t1, BRW_OFF_RECV
            rbuf += t1
            addr_stack @docp, frame.doc

            t0 = 1
            mem64[stack + frame.keep] = t0

            // Loop over all complete pipelined WebSocket frames in rbuf
            repeat
                t0 = mem32[bcl + BrwClient.recv_len]
                if t0 == 0 then
                    break
                end

                a0 = rbuf
                a1 = t0
                addr_stack @a2, frame.wf
                invoke ws.decode_header
                if r0 == ws.WS_INCOMPLETE then
                    break
                elseif r0 ~= ws.WS_OK then
                    t0 = 0
                    mem64[stack + frame.keep] = t0
                    break
                end

                // Enforce RFC 6455 client masking & <= 8192 B frame cap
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
                    t0 = 0
                    mem64[stack + frame.keep] = t0
                    break
                end

                movi @t1, 8192
                if a2 >u t1 then
                    t0 = 0
                    mem64[stack + frame.keep] = t0
                    break
                end

                t1 = mem32[bcl + BrwClient.recv_len]
                if t1 <u a2 then
                    break
                end

                // Unmask payload in-place
                a0 = mem64[stack + frame.pay_p]
                a1 = mem64[stack + frame.pay_l]
                addr_stack @t0, frame.wf
                a2 = mem32[t0 + ws.WsFrame.mask_key]
                invoke ws.unmask

                addr_stack @t0, frame.wf
                t1 = mem8[t0 + ws.WsFrame.opcode]
                if t1 == ws.WS_OP_CLOSE then
                    t0 = 0
                    mem64[stack + frame.keep] = t0
                    break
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
                    invoke ws.encode_frame
                    if r1 ~= 0 then
                        a2 = r0
                        a0 = mem32[bcl + BrwClient.fd]
                        addr_stack @a1, frame.pong_buf
                        invoke net.send_all
                    end
                elseif t1 == ws.WS_OP_TEXT then
                    // Parse JSON command
                    a0 = mem64[stack + frame.pay_p]
                    a1 = mem64[stack + frame.pay_l]
                    addr_stack @a2, frame.toks
                    a3 = 32
                    a4 = docp
                    invoke js.parse
                    if r0 ~= 0 then
                        a0 = docp
                        a1 = 0
                        addr @a2, s_k_cmd
                        invoke js.object_get
                        if r0 >=s 0 then
                            mem64[stack + frame.cmd_tok] = r0

                            // 1. "view": {"cmd":"view","mode":0..4}
                            a1 = r0
                            a0 = docp
                            addr @a2, s_c_view
                            invoke js.token_equals
                            if r0 ~= 0 then
                                a0 = docp
                                a1 = 0
                                addr @a2, s_k_mode
                                invoke js.object_get
                                if r0 >=s 0 then
                                    a1 = r0
                                    a0 = docp
                                    invoke js.as_u32
                                    if r0 ~= 0 then
                                        if r1 <=u 4 then
                                            mem32[bcl + pev.ViewerLease.view_mode] = r1:32
                                            t0 = 1
                                            mem32[bcl + BrwClient.dirty] = t0:32
                                        end
                                    end
                                end
                            else
                                // 2. "scrub": {"cmd":"scrub","rev":R}
                                a0 = docp
                                a1 = mem64[stack + frame.cmd_tok]
                                addr @a2, s_c_scrub
                                invoke js.token_equals
                                if r0 ~= 0 then
                                    a0 = docp
                                    a1 = 0
                                    addr @a2, s_k_rev
                                    invoke js.object_get
                                    if r0 >=s 0 then
                                        a1 = r0
                                        a0 = docp
                                        invoke js.as_u32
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
                                    // 3. "live": {"cmd":"live"}
                                    a0 = docp
                                    a1 = mem64[stack + frame.cmd_tok]
                                    addr @a2, s_c_live
                                    invoke js.token_equals
                                    if r0 ~= 0 then
                                        a0 = bcl
                                        a1 = mem64[bsrv + BrowserPreview.st]
                                        invoke pev.viewer_lease_set_live
                                        a0 = bcl
                                        a0 += BrwClient.layout
                                        a1 = mem64[bsrv + BrowserPreview.st]
                                        invoke pev.preview_layout_sync_live
                                        t0 = 1
                                        mem32[bcl + BrwClient.dirty] = t0:32
                                    else
                                        // 4. "quad": {"cmd":"quad","q":0..3,"ws":0..10,"src":0..5,"rev":0}
                                        a0 = docp
                                        a1 = mem64[stack + frame.cmd_tok]
                                        addr @a2, s_c_quad
                                        invoke js.token_equals
                                        if r0 ~= 0 then
                                            t0 = 0
                                            mem64[stack + frame.p_q] = t0
                                            mem64[stack + frame.p_ws] = t0
                                            mem64[stack + frame.p_src] = t0
                                            mem64[stack + frame.p_rev] = t0

                                            a0 = docp
                                            a1 = 0
                                            addr @a2, s_k_q
                                            invoke js.object_get
                                            if r0 >=s 0 then
                                                a1 = r0
                                                a0 = docp
                                                invoke js.as_u32
                                                if r0 ~= 0 then
                                                    if r1 >=u 4 then
                                                        r1 = 3
                                                    end
                                                    mem64[stack + frame.p_q] = r1
                                                end
                                            end

                                            a0 = docp
                                            a1 = 0
                                            addr @a2, s_k_ws
                                            invoke js.object_get
                                            if r0 >=s 0 then
                                                a1 = r0
                                                a0 = docp
                                                invoke js.as_u32
                                                if r0 ~= 0 then
                                                    if r1 >=u pev.WS_KIND_COUNT then
                                                        r1 = pev.WS_KIND_COUNT - 1
                                                    end
                                                    mem64[stack + frame.p_ws] = r1
                                                end
                                            end

                                            a0 = docp
                                            a1 = 0
                                            addr @a2, s_k_src
                                            invoke js.object_get
                                            if r0 >=s 0 then
                                                a1 = r0
                                                a0 = docp
                                                invoke js.as_u32
                                                if r0 ~= 0 then
                                                    if r1 >=u pev.QSRC_KIND_COUNT then
                                                        r1 = pev.QSRC_KIND_COUNT - 1
                                                    end
                                                    mem64[stack + frame.p_src] = r1
                                                end
                                            end

                                            a0 = docp
                                            a1 = 0
                                            addr @a2, s_k_rev
                                            invoke js.object_get
                                            if r0 >=s 0 then
                                                a1 = r0
                                                a0 = docp
                                                invoke js.as_u32
                                                if r0 ~= 0 then
                                                    mem64[stack + frame.p_rev] = r1
                                                end
                                            end

                                            a0 = bcl
                                            a0 += BrwClient.layout
                                            a1 = mem64[bsrv + BrowserPreview.st]
                                            a2 = mem64[stack + frame.p_q]
                                            a3 = mem64[stack + frame.p_ws]
                                            a4 = mem64[stack + frame.p_src]
                                            a5 = mem64[stack + frame.p_rev]
                                            invoke pev.preview_layout_set_quad

                                            t0 = mem64[stack + frame.p_q]
                                            mem8[bcl + BrwClient.layout + pev.PreviewLayout.focused_quad] = t0
                                            t0 = 4
                                            mem32[bcl + pev.ViewerLease.view_mode] = t0:32
                                            t0 = 1
                                            mem32[bcl + BrwClient.dirty] = t0:32
                                        else
                                            // 5. "preset": {"cmd":"preset","id":0..3}
                                            a0 = docp
                                            a1 = mem64[stack + frame.cmd_tok]
                                            addr @a2, s_c_preset
                                            invoke js.token_equals
                                            if r0 ~= 0 then
                                                a0 = docp
                                                a1 = 0
                                                addr @a2, s_k_id
                                                invoke js.object_get
                                                t0 = 0
                                                if r0 >=s 0 then
                                                    a1 = r0
                                                    a0 = docp
                                                    invoke js.as_u32
                                                    if r0 ~= 0 then
                                                        t0 = r1
                                                    end
                                                end
                                                a0 = bcl
                                                a0 += BrwClient.layout
                                                a1 = t0
                                                invoke pev.preview_layout_apply_preset
                                                a0 = bcl
                                                a0 += BrwClient.layout
                                                a1 = mem64[bsrv + BrowserPreview.st]
                                                invoke pev.preview_layout_sync_live
                                                t0 = 4
                                                mem32[bcl + pev.ViewerLease.view_mode] = t0:32
                                                t0 = 1
                                                mem32[bcl + BrwClient.dirty] = t0:32
                                            else
                                                // 6. "layout": {"cmd":"layout","solo":-1..3,"sync":0..15}
                                                a0 = docp
                                                a1 = mem64[stack + frame.cmd_tok]
                                                addr @a2, s_c_layout
                                                invoke js.token_equals
                                                if r0 ~= 0 then
                                                    a0 = docp
                                                    a1 = 0
                                                    addr @a2, s_k_solo
                                                    invoke js.object_get
                                                    if r0 >=s 0 then
                                                        a1 = r0
                                                        a0 = docp
                                                        invoke js.as_i64
                                                        if r0 ~= 0 then
                                                            if r1 <s 0 then
                                                                t0 = 0xFF
                                                            elseif r1 >=s 4 then
                                                                t0 = 0xFF
                                                            else
                                                                t0 = r1
                                                            end
                                                            mem8[bcl + BrwClient.layout + pev.PreviewLayout.solo_quad] = t0
                                                        end
                                                    end
                                                    a0 = docp
                                                    a1 = 0
                                                    addr @a2, s_k_sync
                                                    invoke js.object_get
                                                    if r0 >=s 0 then
                                                        a1 = r0
                                                        a0 = docp
                                                        invoke js.as_u32
                                                        if r0 ~= 0 then
                                                            r1 &= 0x0F
                                                            mem8[bcl + BrwClient.layout + pev.PreviewLayout.cam_sync_mask] = r1
                                                        end
                                                    end
                                                    t0 = 1
                                                    mem32[bcl + BrwClient.dirty] = t0:32
                                                else
                                                    // 7. "cam": {"cmd":"cam","q":0..3,"dyaw":i,"dpitch":i,"dzoom":i}
                                                    a0 = docp
                                                    a1 = mem64[stack + frame.cmd_tok]
                                                    addr @a2, s_c_cam
                                                    invoke js.token_equals
                                                    if r0 ~= 0 then
                                                        t0 = 0
                                                        mem64[stack + frame.p_q] = t0
                                                        mem64[stack + frame.dyaw_f] = t0
                                                        mem64[stack + frame.dpitch_f] = t0
                                                        mem64[stack + frame.dzoom_f] = t0

                                                        a0 = docp
                                                        a1 = 0
                                                        addr @a2, s_k_q
                                                        invoke js.object_get
                                                        if r0 >=s 0 then
                                                            a1 = r0
                                                            a0 = docp
                                                            invoke js.as_u32
                                                            if r0 ~= 0 then
                                                                if r1 >=u 4 then
                                                                    r1 = 3
                                                                end
                                                                mem64[stack + frame.p_q] = r1
                                                            end
                                                        end

                                                        a0 = docp
                                                        a1 = 0
                                                        addr @a2, s_k_dyaw
                                                        invoke js.object_get
                                                        if r0 >=s 0 then
                                                            a1 = r0
                                                            a0 = docp
                                                            invoke js.as_i64
                                                            if r0 ~= 0 then
                                                                a0 = r1
                                                                invoke fm.i64_to_f64
                                                                a0 = r0
                                                                movi @a1, BRW_F64_001
                                                                invoke fm.f64_mul
                                                                mem64[stack + frame.dyaw_f] = r0
                                                            end
                                                        end

                                                        a0 = docp
                                                        a1 = 0
                                                        addr @a2, s_k_dpitch
                                                        invoke js.object_get
                                                        if r0 >=s 0 then
                                                            a1 = r0
                                                            a0 = docp
                                                            invoke js.as_i64
                                                            if r0 ~= 0 then
                                                                a0 = r1
                                                                invoke fm.i64_to_f64
                                                                a0 = r0
                                                                movi @a1, BRW_F64_001
                                                                invoke fm.f64_mul
                                                                mem64[stack + frame.dpitch_f] = r0
                                                            end
                                                        end

                                                        a0 = docp
                                                        a1 = 0
                                                        addr @a2, s_k_dzoom
                                                        invoke js.object_get
                                                        if r0 >=s 0 then
                                                            a1 = r0
                                                            a0 = docp
                                                            invoke js.as_i64
                                                            if r0 ~= 0 then
                                                                a0 = r1
                                                                invoke fm.i64_to_f64
                                                                a0 = r0
                                                                movi @a1, BRW_F64_005
                                                                invoke fm.f64_mul
                                                                mem64[stack + frame.dzoom_f] = r0
                                                            end
                                                        end

                                                        // Target mask = (1 << q) | (if q in cam_sync_mask then cam_sync_mask else 0)
                                                        t0 = mem64[stack + frame.p_q]
                                                        mem8[bcl + BrwClient.layout + pev.PreviewLayout.focused_quad] = t0
                                                        t1 = 1
                                                        if t0 == 1 then
                                                            t1 = 2
                                                        elseif t0 == 2 then
                                                            t1 = 4
                                                        elseif t0 == 3 then
                                                            t1 = 8
                                                        end
                                                        a0 = mem8[bcl + BrwClient.layout + pev.PreviewLayout.cam_sync_mask]
                                                        a1 = a0
                                                        a1 &= t1
                                                        if a1 ~= 0 then
                                                            t1 |= a0
                                                        end
                                                        mem64[stack + frame.mask_q] = t1

                                                        // Apply orbit/zoom deltas to all selected quadrants
                                                        k = 0
                                                        while k <u 4 do
                                                            t0 = 1
                                                            if k == 1 then
                                                                t0 = 2
                                                            elseif k == 2 then
                                                                t0 = 4
                                                            elseif k == 3 then
                                                                t0 = 8
                                                            end
                                                            t1 = mem64[stack + frame.mask_q]
                                                            t0 &= t1
                                                            if t0 ~= 0 then
                                                                a2 = k
                                                                a2 <<= 7
                                                                a2 += bcl
                                                                a2 += BrwClient.layout
                                                                mem64[stack + frame.p_rev] = a2

                                                                // yaw += dyaw_f
                                                                a0 = mem64[a2 + studio.QuadCam.yaw]
                                                                a1 = mem64[stack + frame.dyaw_f]
                                                                invoke fm.f64_add
                                                                a2 = mem64[stack + frame.p_rev]
                                                                mem64[a2 + studio.QuadCam.yaw] = r0

                                                                // pitch = clamp(pitch + dpitch_f, -1.55, +1.55)
                                                                a0 = mem64[a2 + studio.QuadCam.pitch]
                                                                a1 = mem64[stack + frame.dpitch_f]
                                                                invoke fm.f64_add
                                                                a0 = r0
                                                                movi @a1, BRW_F64_NEG_155
                                                                invoke fm.f64_max
                                                                a0 = r0
                                                                movi @a1, BRW_F64_POS_155
                                                                invoke fm.f64_min
                                                                a2 = mem64[stack + frame.p_rev]
                                                                mem64[a2 + studio.QuadCam.pitch] = r0

                                                                // zoom = clamp(zoom + dzoom_f, 0.1, 20.0)
                                                                a0 = mem64[a2 + studio.QuadCam.zoom]
                                                                a1 = mem64[stack + frame.dzoom_f]
                                                                invoke fm.f64_add
                                                                a0 = r0
                                                                movi @a1, BRW_F64_01
                                                                invoke fm.f64_max
                                                                a0 = r0
                                                                movi @a1, BRW_F64_20
                                                                invoke fm.f64_min
                                                                a2 = mem64[stack + frame.p_rev]
                                                                mem64[a2 + studio.QuadCam.zoom] = r0
                                                            end
                                                            k += 1
                                                        end

                                                        t0 = 1
                                                        mem32[bcl + BrwClient.dirty] = t0:32
                                                    else
                                                        // 8. "codec": {"cmd":"codec","codec":1|2}
                                                        a0 = docp
                                                        a1 = mem64[stack + frame.cmd_tok]
                                                        addr @a2, s_c_codec
                                                        invoke js.token_equals
                                                        if r0 ~= 0 then
                                                            a0 = docp
                                                            a1 = 0
                                                            addr @a2, s_k_codec
                                                            invoke js.object_get
                                                            if r0 >=s 0 then
                                                                a1 = r0
                                                                a0 = docp
                                                                invoke js.as_u32
                                                                if r0 ~= 0 then
                                                                    if r1 == BRW_CODEC_PNG then
                                                                        mem32[bcl + BrwClient.codec] = r1:32
                                                                        t0 = 1
                                                                        mem32[bcl + BrwClient.dirty] = t0:32
                                                                    elseif r1 == BRW_CODEC_QOI then
                                                                        mem32[bcl + BrwClient.codec] = r1:32
                                                                        t0 = 1
                                                                        mem32[bcl + BrwClient.dirty] = t0:32
                                                                    end
                                                                end
                                                            end
                                                        end
                                                    end
                                                end
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end

                // Safe non-overlapping forward byte-by-byte shift of remaining pipelined RX bytes (ALL opcodes!)
                t0 = mem32[bcl + BrwClient.recv_len]
                t1 = mem64[stack + frame.total_f]
                t0 -= t1
                mem32[bcl + BrwClient.recv_len] = t0:32
                if t0 >u 0 then
                    a0 = 0
                    while a0 <u t0 do
                        a1 = t1
                        a1 += a0
                        a2 = mem8[rbuf + a1]
                        mem8[rbuf + a0] = a2
                        a0 += 1
                    end
                end
            until bsrv == 0

            // If client is still alive and marked dirty, push updated frame now!
            r0 = mem64[stack + frame.keep]
            if r0 ~= 0 then
                t0 = mem32[bcl + BrwClient.dirty]
                if t0 ~= 0 then
                    a0 = bsrv
                    a1 = mem64[stack + frame.slot_i]
                    invoke _brw_send_frame
                    if r0 ~= 0 then
                        r0 = 0
                    else
                        r0 = 1
                    end
                else
                    r0 = 1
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

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(evs: u8[256], qcams_tmp: u8[256], ev_tmp: u8[64], nev: i64, ei: u64, slot: u64, cfd: i64, hud_chg: u64, rev_chg: u64, now_ns: u64), align 16
            let bsrv @ abi.s0, chn @ abi.s1, bcl @ abi.s2, i @ abi.s3
            bsrv = a0
            chn = mem64[bsrv + BrowserPreview.bus]
            chn += pev.PreviewChan.SIZE         // channel 1 = PREVIEW_CHAN_HTTP

            repeat
                // Check atomic shutdown flag
                a0 = mem64[bsrv + BrowserPreview.bus]
                a0 += pev.PreviewBus.stop_flag
                invoke atom.load_acquire_u32
                if r0 ~= 0 then
                    break
                end

                // epoll_wait up to 16 events with 100ms timeout
                a0 = mem32[bsrv + BrowserPreview.epfd]
                addr_stack @a1, frame.evs
                a2 = 16
                a3 = 100
                invoke epl.wait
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
                            invoke net.tcp_accept
                            if r0 >=s 0 then
                                mem64[stack + frame.cfd] = r0
                                // Find free BrwClient slot (0..7)
                                i = 0
                                while i <u BRW_MAX_CLIENTS do
                                    bcl = i
                                    bcl <<= 10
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
                                    a0 = bcl
                                    a0 += BrwClient.layout
                                    invoke pev.preview_layout_init

                                    // Initialize default per-quadrant QuadCams into layout.slots[0..3].cam
                                    addr_stack @a0, frame.qcams_tmp
                                    invoke studio.studio_quad_cams_init
                                    a0 = bcl
                                    a0 += BrwClient.layout
                                    addr_stack @a1, frame.qcams_tmp
                                    a2 = 64
                                    invoke mem.copy
                                    a0 = bcl
                                    a0 += BrwClient.layout + 128
                                    addr_stack @a1, frame.qcams_tmp
                                    a1 += 64
                                    a2 = 64
                                    invoke mem.copy
                                    a0 = bcl
                                    a0 += BrwClient.layout + 256
                                    addr_stack @a1, frame.qcams_tmp
                                    a1 += 128
                                    a2 = 64
                                    invoke mem.copy
                                    a0 = bcl
                                    a0 += BrwClient.layout + 384
                                    addr_stack @a1, frame.qcams_tmp
                                    a1 += 192
                                    a2 = 64
                                    invoke mem.copy

                                    a0 = mem64[stack + frame.cfd]
                                    mem32[bcl + BrwClient.fd] = a0:32
                                    t0 = BRW_CL_HTTP
                                    mem32[bcl + BrwClient.state] = t0:32
                                    t0 = 0
                                    mem32[bcl + BrwClient.recv_len] = t0:32
                                    mem32[bcl + BrwClient.frame_id] = t0:32
                                    mem32[bcl + BrwClient.dirty] = t0:32
                                    t0 = BRW_CODEC_PNG
                                    mem32[bcl + BrwClient.codec] = t0:32
                                    invoke epl.clock_monotonic_ns
                                    mem64[bcl + BrwClient.last_active_ns] = r0

                                    t0 = mem32[bsrv + BrowserPreview.active_cnt]
                                    t0 += 1
                                    mem32[bsrv + BrowserPreview.active_cnt] = t0:32

                                    a0 = mem32[bsrv + BrowserPreview.epfd]
                                    a1 = sys.EPOLL_CTL_ADD
                                    a2 = mem64[stack + frame.cfd]
                                    a3 = sys.EPOLLIN | sys.EPOLLHUP
                                    a4 = i
                                    a4 += BRW_TAG_CLIENT_BASE
                                    invoke epl.ctl
                                end
                            end
                        elseif a1 == BRW_TAG_EFD then
                            // PreviewBus woke us! Drain PREVIEW_CHAN_HTTP & track op/lint/rev state!
                            a0 = chn
                            invoke pev.preview_chan_drain_efd

                            t0 = 0
                            mem64[stack + frame.hud_chg] = t0
                            mem64[stack + frame.rev_chg] = t0

                            repeat
                                a0 = chn
                                addr_stack @a1, frame.ev_tmp
                                invoke pev.preview_chan_pop
                                if r0 == 0 then
                                    break
                                end

                                addr_stack @a0, frame.ev_tmp
                                t1 = mem16[a0 + abi0.PreviewEvent.kind]
                                if t1 == abi0.EV_AGENT_OP_BEGIN then
                                    t0 = 1
                                    mem32[bsrv + BrowserPreview.hud_in_flight] = t0:32
                                    a0 = bsrv
                                    a0 += BrowserPreview.hud_op
                                    addr_stack @a1, frame.ev_tmp
                                    a1 += abi0.PreviewEvent.label
                                    a2 = 24
                                    invoke mem.copy
                                    t0 = 1
                                    mem64[stack + frame.hud_chg] = t0
                                elseif t1 == abi0.EV_AGENT_OP_END then
                                    t0 = 0
                                    mem32[bsrv + BrowserPreview.hud_in_flight] = t0:32
                                    t0 = 1
                                    mem64[stack + frame.hud_chg] = t0
                                elseif t1 == abi0.EV_REVISION_COMMITTED then
                                    t0 = mem64[a0 + abi0.PreviewEvent.revision_id]
                                    mem64[bsrv + BrowserPreview.hud_rev] = t0
                                    t0 = 0
                                    mem32[bsrv + BrowserPreview.hud_lint] = t0:32
                                    t0 = 1
                                    mem64[stack + frame.rev_chg] = t0
                                    mem64[stack + frame.hud_chg] = t0
                                elseif t1 == abi0.EV_LINT_WARNING then
                                    t0 = mem32[bsrv + BrowserPreview.hud_lint]
                                    t0 += 1
                                    mem32[bsrv + BrowserPreview.hud_lint] = t0:32
                                    t0 = 1
                                    mem64[stack + frame.hud_chg] = t0
                                end
                            until bsrv == 0

                            // Sync all connected WS clients' ViewerLease + PreviewLayout & push HUD/frame!
                            i = 0
                            while i <u BRW_MAX_CLIENTS do
                                bcl = i
                                bcl <<= 10
                                t0 = mem64[bsrv + BrowserPreview.work_base]
                                bcl += t0
                                t1 = mem32[bcl + BrwClient.state]
                                if t1 == BRW_CL_WS then
                                    t0 = mem64[bcl + pev.ViewerLease.live_rev]
                                    mem64[stack + frame.cfd] = t0

                                    a0 = bcl
                                    a1 = mem64[bsrv + BrowserPreview.st]
                                    invoke pev.viewer_lease_sync_live
                                    // Track if live_rev changed in slot local (reuse slot temporarily)
                                    t1 = mem64[stack + frame.cfd]
                                    if r0 ~= t1 then
                                        t0 = 1
                                        if r0 ~= 0 then
                                            t1 = mem64[r0 + abi0.Revision.revision_id]
                                            mem64[bsrv + BrowserPreview.hud_rev] = t1
                                        end
                                    else
                                        t0 = 0
                                    end
                                    mem64[stack + frame.slot] = t0

                                    a0 = bcl
                                    a0 += BrwClient.layout
                                    a1 = mem64[bsrv + BrowserPreview.st]
                                    invoke pev.preview_layout_sync_live

                                    // Update client layout HUD fields
                                    t0 = mem32[bsrv + BrowserPreview.hud_in_flight]
                                    mem32[bcl + BrwClient.layout + pev.PreviewLayout.op_in_flight] = t0:32
                                    t0 = mem32[bsrv + BrowserPreview.hud_lint]
                                    mem32[bcl + BrwClient.layout + pev.PreviewLayout.lint_warnings] = t0:32
                                    a0 = bcl
                                    a0 += BrwClient.layout + pev.PreviewLayout.op_label
                                    a1 = bsrv
                                    a1 += BrowserPreview.hud_op
                                    a2 = 24
                                    invoke mem.copy

                                    // Only push to live (non-scrubbed) WS clients!
                                    t0 = mem32[bcl + pev.ViewerLease.scrub_active]
                                    if t0 == 0 then
                                        t1 = mem64[stack + frame.hud_chg]
                                        a2 = mem64[stack + frame.slot]
                                        t1 |= a2
                                        if t1 ~= 0 then
                                            a0 = bsrv
                                            a1 = i
                                            invoke _brw_send_hud
                                            if r0 ~= 0 then
                                                a0 = bsrv
                                                a1 = i
                                                invoke _brw_close_client
                                            end
                                        end

                                        t1 = mem32[bcl + BrwClient.state]
                                        if t1 == BRW_CL_WS then
                                            t0 = mem64[stack + frame.slot]
                                            if t0 ~= 0 then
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
                                end
                                i += 1
                            end
                        elseif a1 >=u BRW_TAG_CLIENT_BASE then
                            a1 -= BRW_TAG_CLIENT_BASE
                            mem64[stack + frame.slot] = a1
                            if a1 <u BRW_MAX_CLIENTS then
                                bcl = a1
                                bcl <<= 10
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
                                        invoke net.recv_some
                                        if r0 <=s 0 then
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
                                            invoke epl.clock_monotonic_ns
                                            mem64[bcl + BrwClient.last_active_ns] = r0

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

                // Idle socket eviction (15s for idle HTTP sockets, 60s for completely idle WS sockets)
                t0 = mem32[bsrv + BrowserPreview.active_cnt]
                if t0 >u 0 then
                    invoke epl.clock_monotonic_ns
                    mem64[stack + frame.now_ns] = r0
                    i = 0
                    while i <u BRW_MAX_CLIENTS do
                        bcl = i
                        bcl <<= 10
                        t0 = mem64[bsrv + BrowserPreview.work_base]
                        bcl += t0
                        t1 = mem32[bcl + BrwClient.state]
                        if t1 ~= BRW_CL_FREE then
                            a0 = mem64[stack + frame.now_ns]
                            a1 = mem64[bcl + BrwClient.last_active_ns]
                            if a0 >u a1 then
                                a0 -= a1
                                if t1 == BRW_CL_HTTP then
                                    movi @a2, BRW_IDLE_HTTP_NS
                                else
                                    movi @a2, BRW_IDLE_WS_NS
                                end
                                if a0 >u a2 then
                                    a0 = bsrv
                                    a1 = i
                                    invoke _brw_close_client
                                end
                            end
                        end
                        i += 1
                    end
                end
            until bsrv == 0

            // Graceful shutdown: release ALL client ViewerLeases & PreviewLayouts before thread exits!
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
                    // 3. Allocate 1.56 MiB workspace + 64 KiB thread stack
                    movi @a0, BRW_WORK_BYTES
                    a1 = sys.PROT_READ | sys.PROT_WRITE
                    invoke linux.mmap_anon
                    if r0 <s 0 then
                        r0 = abi0.REGI_ERR_OOM
                    else
                        wbase = r0
                        mem64[bsrv + BrowserPreview.work_base] = wbase

                        // 4. Allocate 2 MiB 4-entry deduplicated encoded-frame cache (4 * 512 KiB)
                        movi @a0, BRW_CACHE_BYTES
                        a1 = sys.PROT_READ | sys.PROT_WRITE
                        invoke linux.mmap_anon
                        if r0 <s 0 then
                            r0 = abi0.REGI_ERR_OOM
                        else
                            mem64[bsrv + BrowserPreview.cache_base] = r0

                            // 5. Listen on 127.0.0.1:<port>
                            movi @a0, BRW_IPV4_LOOPBACK
                            a1 = mem16[bsrv + BrowserPreview.port]
                            a2 = 16
                            invoke net.tcp_listen
                            if r0 <s 0 then
                                r0 = abi0.REGI_ERR_IO
                            else
                                mem32[bsrv + BrowserPreview.listen_fd] = r0:32

                                // 6. Create epoll watching listen_fd + PREVIEW_CHAN_HTTP eventfd2
                                movi @a0, sys.EPOLL_CLOEXEC
                                invoke epl.create
                                if r0 <s 0 then
                                    r0 = abi0.REGI_ERR_IO
                                else
                                    mem32[bsrv + BrowserPreview.epfd] = r0:32

                                    a0 = r0
                                    a1 = sys.EPOLL_CTL_ADD
                                    a2 = mem32[bsrv + BrowserPreview.listen_fd]
                                    a3 = sys.EPOLLIN
                                    a4 = BRW_TAG_LISTEN
                                    invoke epl.ctl

                                    a0 = mem32[bsrv + BrowserPreview.epfd]
                                    a1 = sys.EPOLL_CTL_ADD
                                    a2 = mem32[bus + pev.PreviewChan.SIZE + pev.PreviewChan.efd]
                                    a3 = sys.EPOLLIN
                                    a4 = BRW_TAG_EFD
                                    invoke epl.ctl

                                    // 7. Spawn background preview server thread!
                                    addr @a0, browser_thread_main
                                    a1 = bsrv
                                    a2 = wbase
                                    movi @t0, BRW_OFF_STACK_TOP
                                    a2 += t0
                                    a3 = bsrv
                                    a3 += BrowserPreview.ctid
                                    invoke thr.spawn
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
                invoke thr.join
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
            a0 = mem64[bsrv + BrowserPreview.cache_base]
            if a0 ~= 0 then
                movi @a1, BRW_CACHE_BYTES
                invoke linux.munmap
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
