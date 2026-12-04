// src/main.asm — Regigigas Standalone Dual-Arch W^X ELF64 Binary Spine (Phase 0 Scaffold)
// Targets: sysv_x64 & aapcs64 (100% pure Kyogre assembly, zero libc, strict W^X ELF64)
// Subcommands:
//   regigigas --version     Print version & ABI identity
//   regigigas spec          Print cold Regi-Pipe specification
//   regigigas mcp           Minimal stdio JSON-RPC 2.0 MCP handshake + tools/list scaffold

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as str
import "std/io.asm" as io
import "std/os/linux.asm" as linux
import "std/cli_posix.asm" as cli

// Pin runtime context pointer across both architectures (reserves abi.s5)
pin rt @ sysv_x64:r15, aapcs64:x28

// ---- Strict W^X ELF64 Header (232 bytes: Ehdr + RX + RW + NX-Stack) ----
ehdr:
    emit elf.elf64_wx_header(entry=_start, base=ehdr, rx_size=text_end - ehdr, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

// ---- Contracts ----
contract regi_main
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, rt, flags
    stack_max 256
    stack_net 0
end

contract _bytes_contains
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5, abi.t0, abi.t1, flags
    stack_max 0
    stack_net 0
end

contract _mcp_loop
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

// ---- Entrypoint ----
align 16
_start:
if_arch aarch64
    ldr x0, [sp]
    add x1, sp, 8
    bl regi_main
    mov x8, sys.SYS_EXIT_GROUP
    svc 0
elseif_arch x86
    mov rdi, qword [rsp]
    lea rsi, [rsp + 8]
    and rsp, -16
    call regi_main
    mov rdi, rax
    mov eax, sys.SYS_EXIT_GROUP
    syscall
end

// ---- Helper: _bytes_contains(hay, hay_len, needle, needle_len) -> 1/0 ----
align 4
_bytes_contains:
    do
        let hay @ abi.arg0, hlen @ abi.arg1, ndl @ abi.arg2, nlen @ abi.arg3
        let i @ abi.arg4, j @ abi.arg5
        let t0 @ abi.t0, t1 @ abi.t1
        let res @ abi.ret0

        if nlen == 0 then
            res = 1
            ret
        end
        if hlen <u nlen then
            res = 0
            ret
        end

        hlen -= nlen
        i = 0
        while i <=u hlen do
            j = 0
            while j <u nlen do
                t0 = i
                t0 += j
                t0 = mem8[hay + t0]
                t1 = mem8[ndl + j]
                if t0:32 ~= t1:32 then
                    break
                end
                j += 1
            end
            if j == nlen then
                res = 1
                ret
            end
            i += 1
        end
        res = 0
        ret
    end

// ---- Minimal Stdio JSON-RPC 2.0 MCP Scaffold Loop ----
// Serves `initialize`, `notifications/initialized`, `ping`, and exact cold `tools/list`.
align 4
_mcp_loop:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0, r1 @ abi.ret1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let brp @ abi.s0, lbuf @ abi.s1, llen @ abi.s2
            addr.near @brp, g_br
            addr.near @lbuf, g_line_buf

            // br_init(br, fd=0, buf=g_read_buf, cap=4096)
            a0 = brp
            a1 = 0
            addr.near @a2, g_read_buf
            a3 = 4096
            invoke io.br_init

            repeat
                // br_read_line(br, dst=lbuf, cap=4096) -> r0 = bytes (>0), 0 on EOF, <0 err
                a0 = brp
                a1 = lbuf
                a2 = 4096
                invoke io.br_read_line
                if r0 <=s 0 then
                    break
                end
                llen = r0

                // Check "tools/list"
                a0 = lbuf
                a1 = llen
                addr.near @a2, s_m_tools_list
                addr.near @a3, s_m_tools_list_end
                a3 -= a2
                invoke _bytes_contains
                if r0 ~= 0 then
                    a0 = 1
                    addr.near @a1, s_resp_tools_list
                    addr.near @a2, s_resp_tools_list_end
                    a2 -= a1
                    invoke linux.write_all
                else
                    // Check "initialize"
                    a0 = lbuf
                    a1 = llen
                    addr.near @a2, s_m_init
                    addr.near @a3, s_m_init_end
                    a3 -= a2
                    invoke _bytes_contains
                    if r0 ~= 0 then
                        a0 = 1
                        addr.near @a1, s_resp_init
                        addr.near @a2, s_resp_init_end
                        a2 -= a1
                        invoke linux.write_all
                    else
                        a0 = lbuf
                        a1 = llen
                        addr.near @a2, s_m_ping
                        addr.near @a3, s_m_ping_end
                        a3 -= a2
                        invoke _bytes_contains
                        if r0 ~= 0 then
                            a0 = 1
                            addr.near @a1, s_resp_ping
                            addr.near @a2, s_resp_ping_end
                            a2 -= a1
                            invoke linux.write_all
                        end
                    end
                end
            until brp == 0
            r0 = 0
        end
        ret
    end

// ---- Main Entrypoint ----
align 4
regi_main:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, align 16
            let argc @ abi.s0, argv @ abi.s1
            argc = a0
            argv = a1

            // Initialize RuntimeCtx global pin
            addr.near @t0, g_rt_ctx
            rt = t0

            if argc <u 2 then
                a0 = 1
                addr.near @a1, s_usage
                addr.near @a2, s_usage_end
                a2 -= a1
                invoke linux.write_all
                r0 = 0
            else
                // Check --version
                a0 = argc
                a1 = argv
                addr.near @a2, s_flag_version
                invoke cli.argv_has_flag
                if r0 ~= 0 then
                    a0 = 1
                    addr.near @a1, s_version
                    addr.near @a2, s_version_end
                    a2 -= a1
                    invoke linux.write_all
                    r0 = 0
                else
                    // Inspect argv[1]
                    a0 = mem64[argv + 8]
                    addr.near @a1, s_cmd_spec
                    invoke str.eq
                    if r0 ~= 0 then
                        a0 = 1
                        addr.near @a1, s_cold_spec
                        addr.near @a2, s_cold_spec_end
                        a2 -= a1
                        invoke linux.write_all
                        r0 = 0
                    else
                        a0 = mem64[argv + 8]
                        addr.near @a1, s_cmd_mcp
                        invoke str.eq
                        if r0 ~= 0 then
                            invoke _mcp_loop
                        else
                            a0 = 1
                            addr.near @a1, s_usage
                            addr.near @a2, s_usage_end
                            a2 -= a1
                            invoke linux.write_all
                            r0 = 1
                        end
                    end
                end
            end
        end
        ret
    end

// ---- Read-Only Data ----
s_flag_version: byte "--version", 0
s_cmd_spec:     byte "spec", 0
s_cmd_mcp:      byte "mcp", 0

s_version:
    byte "regigigas 0.0.1-scaffold (pure Kyogre assembly, W^X ELF64, Blender 5.4.0 spec baseline)\n"
s_version_end:

s_usage:
    byte "Usage: regigigas [--version | spec | mcp]\n"
s_usage_end:

s_cold_spec:
    byte "Regi-Pipe Core Spec: units mm; let r=4mm; def peg(r)=cyl(r:r,h:8mm); _tmp=peg(r); pin=box(20mm,10mm,5mm)|cut(_tmp,at:[(x,0,0) for x in [4mm,8mm]]); graph geo|shader|comp|tex name(in)->(out){...out ...;}; ?expr; inspect(topic:\"root\") for all 62 Blender 5.4 domains.\n"
s_cold_spec_end:

s_m_tools_list: byte "\"tools/list\""
s_m_tools_list_end:
s_m_init:       byte "\"initialize\""
s_m_init_end:
s_m_ping:       byte "\"ping\""
s_m_ping_end:

s_resp_init:
    byte "{\"jsonrpc\":\"2.0\",\"id\":0,\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"regigigas\",\"version\":\"0.0.1-scaffold\"}}}\n"
s_resp_init_end:

s_resp_ping:
    byte "{\"jsonrpc\":\"2.0\",\"id\":0,\"result\":{}}\n"
s_resp_ping_end:

// Normative CI-gated cold tools/list discovery line (<= 950 o200k_base tokens)
s_resp_tools_list:
    byte "{\"jsonrpc\":\"2.0\",\"id\":0,\"result\":{\"tools\":[{\"name\":\"eval\",\"description\":\"Regi-Pipe: units mm; let r=4mm; def peg(r)=cyl(r:r,h:8mm); _tmp=peg(r); pin=box(20mm,10mm,5mm)|cut(_tmp,at:[(x,0,0) for x in [4mm,8mm]]); let persists; _ names are local. Suffixes mm/cm/m/in, deg/rad, s/fr. Calls use key:value. Mesh: box,cyl,sphere,cone,plane,torus,loft,revolve,sweep; cut,union,intersect; bevel,shell,subsurf,extrude,inset,mirror,array,decimate; mat,profile,del. Select edges/faces: vertical,top_rim,sharp,\\\"tag:top\\\",by_attr(\\\"name\\\",v). Place: on,align; query: ?section,?clearance,?raycast,?lint. Graphs: graph geo|shader|comp|tex N(in)->(out){...out ...;}; modifiers: |mod.*; preview(camera:C,highlight:[P]) queues zero-token live preview cue. Inspect topic root for all 62 Blender 5.4 domains. out[] runs save()/run() recipes; preview PNGs return inline unless inline:false.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"src\":{\"type\":\"string\"},\"tx\":{\"type\":\"string\"},\"base\":{\"type\":\"string\"},\"out\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"inline\":{\"type\":\"boolean\"}},\"required\":[\"src\"],\"additionalProperties\":false}},{\"name\":\"inspect\",\"description\":\"Read a topic, ID, job, delta since rev, or pure query. Use topic root for index.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"topic\":{\"type\":\"string\"},\"id\":{\"type\":\"string\"},\"job\":{\"type\":\"string\"},\"since\":{\"type\":\"string\"},\"query\":{\"type\":\"string\"},\"page\":{\"type\":\"string\"},\"rev\":{\"type\":\"string\"},\"tx\":{\"type\":\"string\"}},\"oneOf\":[{\"required\":[\"topic\"]},{\"required\":[\"id\"]},{\"required\":[\"job\"]},{\"required\":[\"since\"]},{\"required\":[\"query\"]}],\"additionalProperties\":false}},{\"name\":\"tx\",\"description\":\"Begin, commit, abort, restore revision, or cancel job.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"begin\",\"commit\",\"abort\",\"restore\",\"cancel\"]},\"tx\":{\"type\":\"string\"},\"rev\":{\"type\":\"string\"},\"job\":{\"type\":\"string\"},\"out\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"inline\":{\"type\":\"boolean\"}},\"required\":[\"action\"],\"additionalProperties\":false}},{\"name\":\"export\",\"description\":\"Run one save()/run() recipe; heavy jobs return a durable job handle.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"spec\":{\"type\":\"string\"},\"rev\":{\"type\":\"string\"},\"inline\":{\"type\":\"boolean\"}},\"required\":[\"spec\"],\"additionalProperties\":false}}]}}\n"
s_resp_tools_list_end:

// ---- Emit Library Regions (RX) ----
emit mem.text
emit str.text
emit io.text
emit linux.text
emit cli.text

align 0x1000
text_end:

// ---- Strict Page-Isolated RW BSS Segment ----
rw_start:
region bss, address=rw_start
    g_rt_ctx:   reserve abi0.RuntimeCtx, align=64
    g_br:       reserve io.BufReader, align=8
    g_read_buf: reserve u8[4096], align=16
    g_line_buf: reserve u8[4096], align=16
mem_end:
end
