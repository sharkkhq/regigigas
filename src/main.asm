// src/main.asm — Regigigas Standalone Dual-Arch 3-Segment W^X ELF64 Binary
// Targets: sysv_x64 & aapcs64 (100% pure Kyogre assembly, zero libc, strict RX + RO + RW ELF64)
// Subcommands:
//   regigigas --version
//   regigigas spec
//   regigigas eval "<script>" [--out file.png|file.obj|file.stl|file.glb]
//   regigigas mcp

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as str
import "std/algo.asm" as algo
import "std/io.asm" as io
import "std/atomic.asm" as atom
import "std/slab.asm" as slab
import "std/ds/seqlock.asm" as seqlock
import "std/ds/spsc.asm" as spsc
import "std/ds/bytebuf.asm" as bb
import "std/math_f16.asm" as f16
import "std/math_f64.asm" as math
import "std/fmt.asm" as fmt
import "std/fmt_float.asm" as ff
import "std/parse.asm" as prs
import "std/json.asm" as js
import "std/enc/codec.asm" as codec
import "std/compress/deflate.asm" as def
import "std/compress/lz4.asm" as lz4
import "std/gfx/png.asm" as png
import "std/gfx/font5x7.asm" as f57
import "std/crypto/blake3.asm" as blake3
import "std/hash/crc32c.asm" as crc32c
import "std/storage/wal.asm" as wal
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs
import "std/os/linux_proc.asm" as lproc
import "std/os/epoll_linux.asm" as epl
import "std/os/sync_linux.asm" as sync
import "std/os/thread_linux.asm" as thr
import "std/os/wayland.asm" as wayland
import "std/os/x11.asm" as x11c
import "std/os/linux_window.asm" as lwin
import "std/net/http.asm" as http
import "std/net/dns.asm" as dns
import "std/net/ws.asm" as ws
import "std/os/net_linux.asm" as net
import "std/cli_posix.asm" as cli

import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/store.asm" as store
import "src/l2_core/eval_graph.asm" as eg
import "src/l2_core/edit_mesh.asm" as em
import "src/l2_core/csg.asm" as csg
import "src/l2_core/brick_tree.asm" as bt
import "src/l3_domain/tape_verify.asm" as tv
import "src/l3_domain/sdf/field.asm" as sdf
import "src/l3_domain/sdf/mesh_sdf.asm" as msdf
import "src/l3_domain/sdf/grid_sdf.asm" as gsdf
import "src/l3_domain/sdf/to_mesh.asm" as tm
import "std/math_ops.asm" as mops
import "src/l3_domain/remesh.asm" as rm
import "src/l3_domain/sculpt/sculpt.asm" as sc
import "src/l3_domain/uv/uv.asm" as uv
import "src/l3_domain/rig/armature.asm" as rig
import "src/l3_domain/rig/constraints.asm" as con
import "src/l3_domain/anim/animation.asm" as anim
import "src/l3_domain/sdf/warp_cage.asm" as wc
import "src/l3_domain/physics/rigid_sdf.asm" as phys
import "src/l3_domain/physics/soft_cloth.asm" as cloth
import "src/l3_domain/physics/fluid_vol.asm" as fvol
import "src/l3_domain/drawing/drawing.asm" as drw
import "src/l3_domain/sequencer/sequencer.asm" as seq
import "src/l3_domain/tracking/tracking.asm" as trk
import "src/l3_domain/graph.asm" as ng
import "src/l3_domain/modifiers.asm" as mods
import "src/l4_render/studio.asm" as studio
import "src/l4_render/core/render_core.asm" as rc
import "src/l4_render/compositor/compositor.asm" as comp
import "src/l4_render/path_trace/scene_bvh.asm" as bvh
import "src/l4_render/path_trace/integrator.asm" as pt
import "src/l5_lang/eval.asm" as ev
import "src/l5_lang/topics_data.asm" as tdata
import "src/l5_lang/topics.asm" as topics
import "src/l6_io/io_util.asm" as iou
import "src/l6_io/export.asm" as exp
import "src/l6_io/codec_vox.asm" as vox
import "src/l6_io/codec_extra.asm" as extio
import "src/l6_io/codec/blend.asm" as blnd
import "src/l6_io/codec/usd_scene.asm" as usdc
import "src/l6_io/codec/image_io.asm" as imgio
import "src/l6_io/import_glb.asm" as iglb
import "src/l6_io/anim_glb.asm" as aglb
import "src/l7_runtime/wal_intent.asm" as wiw
import "src/l7_runtime/preview/events.asm" as pev
import "src/l7_runtime/preview/browser.asm" as brw
import "src/l7_runtime/preview/window.asm" as nwin
import "src/l7_runtime/mcp.asm" as mcp

// Pin ThreadCtx pointer across both architectures (reserves abi.s5)
pin rt @ sysv_x64:r15, aapcs64:x28

// ---- 3-Segment Strict W^X ELF64 Header (288 B: Ehdr + RX + RO + RW + NX-Stack) ----
ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

// ---- Contract ----
contract regi_main
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, rt, flags
    stack_max 15360
    stack_net 0
end

// ---- Entrypoint ----
align 16
_start:
if_arch aarch64
    ldr x0, [sp]
    add x1, sp, 8
    add x2, x0, 1
    add x2, x1, x2, lsl 3
    bl regi_main
    mov x8, sys.SYS_EXIT_GROUP
    svc 0
elseif_arch x86
    mov rdi, qword [rsp]
    lea rsi, [rsp + 8]
    lea rdx, [rsi + rdi*8 + 8]
    and rsp, -16
    call regi_main
    mov rdi, rax
    mov eax, sys.SYS_EXIT_GROUP
    syscall
end

// ---- Main Dispatcher ----
align 4
regi_main:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(out_p: u64, out_l: u64, http_on: u64, http_port: u64, tok_p: u64, tok_l: u64, envp_v: u64, win_on: u64, keep_open: u64), align 16
            let argc @ abi.s0, argv @ abi.s1, srcp @ abi.s2, srcl @ abi.s3
            argc = a0
            argv = a1
            mem64[stack + frame.envp_v] = a2

            // Pin ThreadCtx in rt (r15 / x28) and detect runtime page_size via AT_PAGESZ
            addr @t0, g_thread_ctx
            rt = t0
            a0 = mem64[stack + frame.envp_v]
            a1 = sys.AT_PAGESZ
            invoke linux_fs.auxv_get
            if r1 == 0 then
                r0 = 4096
            elseif r0 == 0 then
                r0 = 4096
            end
            mem64[rt + abi0.ThreadCtx.page_size] = r0

            if argc <u 2 then
                a0 = 1
                addr @a1, s_usage
                addr @a2, s_usage_end
                a2 -= a1
                invoke linux.write_all
                r0 = 0
            else
                a0 = argc
                a1 = argv
                addr @a2, s_flag_version
                invoke cli.argv_has_flag
                if r0 ~= 0 then
                    a0 = 1
                    addr @a1, s_version
                    addr @a2, s_version_end
                    a2 -= a1
                    invoke linux.write_all
                    r0 = 0
                else
                    a0 = mem64[argv + 8]
                    addr @a1, s_cmd_spec
                    invoke str.eq
                    if r0 ~= 0 then
                        a0 = 1
                        addr @a1, s_cold_spec
                        addr @a2, s_cold_spec_end
                        a2 -= a1
                        invoke linux.write_all
                        r0 = 0
                    else
                        a0 = mem64[argv + 8]
                        addr @a1, s_cmd_mcp
                        invoke str.eq
                        if r0 ~= 0 then
                            addr @a0, g_mcp
                            a1 = mem64[rt + abi0.ThreadCtx.page_size]
                            invoke mcp.mcp_init
                            if r0 ~= 0 then
                                r0 = 1
                            else
                                // Optional --preview (native Wayland/X11 window), --preview-http <port>, --preview-token <tok>, --keep-open
                                t0 = 0
                                mem64[stack + frame.http_on] = t0
                                mem64[stack + frame.win_on] = t0
                                mem64[stack + frame.http_port] = t0
                                mem64[stack + frame.tok_p] = t0
                                mem64[stack + frame.tok_l] = t0
                                mem64[stack + frame.keep_open] = t0

                                a0 = argc
                                a1 = argv
                                addr @a2, s_flag_keep_open
                                invoke cli.argv_has_flag
                                if r0 ~= 0 then
                                    t0 = 1
                                    mem64[stack + frame.keep_open] = t0
                                end

                                a0 = argc
                                a1 = argv
                                addr @a2, s_flag_preview_win
                                invoke cli.argv_has_flag
                                if r0 ~= 0 then
                                    a0 = argc
                                    a1 = argv
                                    addr @a2, s_flag_preset
                                    invoke cli.argv_find_flag
                                    if r0 ~= 0 then
                                        srcp = r0
                                        a0 = srcp
                                        invoke str.len
                                        a1 = srcp
                                        a1 += r0
                                        a0 = srcp
                                        invoke prs.scan_u32
                                        if r0 ~= 0 then
                                            addr @a0, g_nwin
                                            a1 = r1
                                            invoke nwin.native_preview_set_init_preset
                                        end
                                    end
                                    addr @a0, g_nwin
                                    addr @a1, g_mcp
                                    addr @a2, g_mcp
                                    a2 += mcp.McpServer.bus
                                    a3 = mem64[stack + frame.envp_v]
                                    invoke nwin.native_preview_start
                                    if r0 == 0 then
                                        t0 = 1
                                        mem64[stack + frame.win_on] = t0
                                    end
                                end

                                a0 = argc
                                a1 = argv
                                addr @a2, s_flag_preview_http
                                invoke cli.argv_find_flag
                                if r0 ~= 0 then
                                    srcp = r0
                                    a0 = srcp
                                    invoke str.len
                                    a1 = srcp
                                    a1 += r0
                                    a0 = srcp
                                    invoke prs.scan_u32
                                    if r0 ~= 0 then
                                        mem64[stack + frame.http_port] = r1
                                    end
                                    a0 = argc
                                    a1 = argv
                                    addr @a2, s_flag_preview_tok
                                    invoke cli.argv_find_flag
                                    if r0 ~= 0 then
                                        mem64[stack + frame.tok_p] = r0
                                        a0 = r0
                                        invoke str.len
                                        mem64[stack + frame.tok_l] = r0
                                    end
                                    addr @a0, g_browser
                                    addr @a1, g_mcp
                                    addr @a2, g_mcp
                                    a2 += mcp.McpServer.bus
                                    a3 = mem64[stack + frame.http_port]
                                    a4 = mem64[stack + frame.tok_p]
                                    a5 = mem64[stack + frame.tok_l]
                                    invoke brw.browser_preview_start
                                    if r0 == 0 then
                                        t0 = 1
                                        mem64[stack + frame.http_on] = t0
                                    end
                                end

                                addr @a0, g_mcp
                                invoke mcp.mcp_run_stdio

                                // If --keep-open was set, keep the live preview window open until the user closes it!
                                t0 = mem64[stack + frame.win_on]
                                if t0 ~= 0 then
                                    t0 = mem64[stack + frame.keep_open]
                                    if t0 ~= 0 then
                                        addr @a0, g_nwin
                                        invoke nwin.native_preview_wait_close
                                    end
                                end

                                // Strict shutdown ordering: join ALL preview threads & release ALL leases BEFORE store_destroy!
                                t0 = mem64[stack + frame.win_on]
                                if t0 ~= 0 then
                                    addr @a0, g_nwin
                                    invoke nwin.native_preview_stop
                                end
                                t0 = mem64[stack + frame.http_on]
                                if t0 ~= 0 then
                                    addr @a0, g_browser
                                    invoke brw.browser_preview_stop
                                end
                                addr @a0, g_mcp
                                invoke mcp.mcp_destroy
                                r0 = 0
                            end
                        else
                            a0 = mem64[argv + 8]
                            addr @a1, s_cmd_eval
                            invoke str.eq
                            if r0 ~= 0 then
                                if argc <u 3 then
                                    a0 = 1
                                    addr @a1, s_usage
                                    addr @a2, s_usage_end
                                    a2 -= a1
                                    invoke linux.write_all
                                    r0 = 1
                                else
                                    srcp = mem64[argv + 16]
                                    a0 = srcp
                                    invoke str.len
                                    srcl = r0

                                    // Optional --out <path>
                                    t0 = 0
                                    mem64[stack + frame.out_p] = t0
                                    mem64[stack + frame.out_l] = t0
                                    a0 = argc
                                    a1 = argv
                                    addr @a2, s_flag_out
                                    invoke cli.argv_find_flag
                                    if r0 ~= 0 then
                                        mem64[stack + frame.out_p] = r0
                                        a0 = r0
                                        invoke str.len
                                        mem64[stack + frame.out_l] = r0
                                    end

                                    addr @a0, g_mcp
                                    a1 = mem64[rt + abi0.ThreadCtx.page_size]
                                    invoke mcp.mcp_init
                                    if r0 ~= 0 then
                                        r0 = 1
                                    else
                                        // Optional --preview / --preview-http <port> / --preview-token <tok> on CLI eval!
                                        t0 = 0
                                        mem64[stack + frame.win_on] = t0
                                        mem64[stack + frame.http_on] = t0
                                        mem64[stack + frame.http_port] = t0
                                        mem64[stack + frame.tok_p] = t0
                                        mem64[stack + frame.tok_l] = t0

                                        a0 = argc
                                        a1 = argv
                                        addr @a2, s_flag_preview_win
                                        invoke cli.argv_has_flag
                                        if r0 ~= 0 then
                                            addr @a0, g_nwin
                                            addr @a1, g_mcp
                                            addr @a2, g_mcp
                                            a2 += mcp.McpServer.bus
                                            a3 = mem64[stack + frame.envp_v]
                                            invoke nwin.native_preview_start
                                            if r0 == 0 then
                                                t0 = 1
                                                mem64[stack + frame.win_on] = t0
                                            end
                                        end

                                        a0 = argc
                                        a1 = argv
                                        addr @a2, s_flag_preview_http
                                        invoke cli.argv_find_flag
                                        if r0 ~= 0 then
                                            a0 = r0
                                            mem64[stack + frame.tok_p] = r0
                                            invoke str.len
                                            a1 = mem64[stack + frame.tok_p]
                                            a1 += r0
                                            a0 = mem64[stack + frame.tok_p]
                                            invoke prs.scan_u32
                                            if r0 ~= 0 then
                                                mem64[stack + frame.http_port] = r1
                                            end
                                            t0 = 0
                                            mem64[stack + frame.tok_p] = t0
                                            a0 = argc
                                            a1 = argv
                                            addr @a2, s_flag_preview_tok
                                            invoke cli.argv_find_flag
                                            if r0 ~= 0 then
                                                mem64[stack + frame.tok_p] = r0
                                                a0 = r0
                                                invoke str.len
                                                mem64[stack + frame.tok_l] = r0
                                            end
                                            addr @a0, g_browser
                                            addr @a1, g_mcp
                                            addr @a2, g_mcp
                                            a2 += mcp.McpServer.bus
                                            a3 = mem64[stack + frame.http_port]
                                            a4 = mem64[stack + frame.tok_p]
                                            a5 = mem64[stack + frame.tok_l]
                                            invoke brw.browser_preview_start
                                            if r0 == 0 then
                                                t0 = 1
                                                mem64[stack + frame.http_on] = t0
                                            end
                                        end

                                        addr @a0, g_mcp
                                        a1 = srcp
                                        a2 = srcl
                                        a3 = mem64[stack + frame.out_p]
                                        a4 = mem64[stack + frame.out_l]
                                        invoke mcp.mcp_cli_eval
                                        srcl = r0

                                        t0 = mem64[stack + frame.win_on]
                                        if t0 ~= 0 then
                                            addr @a0, g_nwin
                                            invoke nwin.native_preview_wait_close
                                            addr @a0, g_nwin
                                            invoke nwin.native_preview_stop
                                        end
                                        t0 = mem64[stack + frame.http_on]
                                        if t0 ~= 0 then
                                            addr @a0, g_browser
                                            invoke brw.browser_preview_stop
                                        end

                                        addr @a0, g_mcp
                                        invoke mcp.mcp_destroy
                                        r0 = srcl
                                    end
                                end
                            else
                                a0 = 1
                                addr @a1, s_usage
                                addr @a2, s_usage_end
                                a2 -= a1
                                invoke linux.write_all
                                r0 = 1
                            end
                        end
                    end
                end
            end
        end
        ret
    end

// ---- Emit All RX Code Regions ----
emit mem.text
emit str.text
emit algo.text
emit io.text
emit atom.text
emit slab.text
emit slab.linux
emit seqlock.text
emit spsc.text
emit bb.text
emit f16.text
emit math.text
emit fmt.text
emit ff.text
emit prs.text
emit js.text
emit codec.text
emit def.text
emit lz4.text
emit png.text
emit f57.text
emit blake3.text
emit crc32c.text
emit wal.text
emit linux.text
emit linux.ipc
emit linux.net
emit linux_fs.text
emit lproc.text
emit epl.text
emit sync.text
emit thr.text
emit wayland.text
emit x11c.text
emit lwin.text
emit http.text
emit dns.text
emit ws.text
emit net.text
emit cli.text
emit fm.text
emit store.text
emit eg.text
emit em.text
emit csg.text
emit bt.text
emit tv.text
emit sdf.text
emit msdf.text
emit mops.text
emit gsdf.text
emit tm.text
emit rm.text
emit sc.text
emit uv.text
emit rig.text
emit con.text
emit anim.text
emit wc.text
emit phys.text
emit cloth.text
emit fvol.text
emit drw.text
emit seq.text
emit trk.text
emit ng.text
emit mods.text
emit studio.text
emit rc.text
emit comp.text
emit bvh.text
emit pt.text
emit ev.text
emit topics.text
emit iou.text
emit iou.text_f64
emit iou.text_fs
emit iou.text_glb
emit exp.text
emit vox.text
emit extio.text
emit blnd.text
emit usdc.text
emit imgio.text
emit iglb.text
emit aglb.text
emit wiw.text
emit pev.text
emit brw.text
emit nwin.text
emit mcp.text

align 0x1000
rx_end:

// ---- Strict Page-Isolated Read-Only Segment (PF_R only!) ----
ro_start:
s_flag_version:      byte "--version", 0
s_flag_out:          byte "--out", 0
s_flag_preview_win:  byte "--preview", 0
s_flag_preview_http: byte "--preview-http", 0
s_flag_preview_tok:  byte "--preview-token", 0
s_flag_keep_open:    byte "--keep-open", 0
s_flag_preset:       byte "--preset", 0
s_cmd_spec:          byte "spec", 0
s_cmd_mcp:           byte "mcp", 0
s_cmd_eval:          byte "eval", 0

s_version:
    byte "regigigas 1.0.0 (pure Kyogre assembly, 3-segment W^X ELF64)\n"
s_version_end:

s_usage:
    byte "Usage: regigigas [--version | spec | eval \"<script>\" [--out path] [--preview] [--preview-http <port>] | mcp [--preview] [--keep-open] [--preview-http <port>] [--preview-token <tok>]]\n"
s_usage_end:

s_cold_spec:
    byte "Regigigas script: units mm; let w=20mm; _tmp=box(w,10mm,5mm); Pad=_tmp|move((0mm,0mm,2mm)); ?observe(); Named args use key:value. let persists; _ names are local. Primitives: box,cyl,cone,sphere,plane; place: move,rot,scale,on,align; finish: mat,mesh_intent. Queries: ?observe(),?lint(),?clearance(a,b). Inspect topic root for syntax and capabilities.\n"
s_cold_spec_end:

emit math.rodata
emit codec.rodata
emit def.rodata
emit crc32c.rodata
emit png.rodata
emit ws.rodata
emit ev.rodata
emit con.rodata
emit fvol.rodata
emit seq.rodata
emit tdata.rodata
emit iou.rodata
emit exp.rodata
emit extio.rodata
emit blnd.rodata
emit usdc.rodata
emit imgio.rodata
emit iglb.rodata
emit aglb.rodata
emit wiw.rodata
emit brw.rodata
emit nwin.rodata
emit mcp.rodata

align 0x1000
ro_end:

// ---- Strict Page-Isolated RW BSS Segment (PF_R | PF_W, NX) ----
rw_start:
region bss, address=rw_start
    g_thread_ctx: reserve abi0.ThreadCtx, align=64
    g_mcp:        reserve mcp.McpServer, align=64
    g_browser:    reserve brw.BrowserPreview, align=64
    g_nwin:       reserve nwin.NativePreview, align=64
mem_end:
end
