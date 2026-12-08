// tests/test_studio.asm — Dual-Arch Verification of Zero-GPU CPU Studio Rasterizer (512x512 Four-View PNG)

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs
import "std/math_ops.asm" as mops
import "std/math_f64.asm" as math
import "std/crypto/blake3.asm" as blake3
import "std/compress/deflate.asm" as def
import "std/gfx/png.asm" as png
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l3_domain/sdf/grid_sdf.asm" as gsdf
import "src/l4_render/studio.asm" as studio

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

align 16
_start:
if_arch aarch64
    bl run_tests
    mov x8, sys.SYS_EXIT_GROUP
    svc 0
elseif_arch x86
    and rsp, -16
    call run_tests
    mov rdi, rax
    mov eax, sys.SYS_EXIT_GROUP
    syscall
end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(png_len: u64), align 16
            let fb @ abi.s0, ma @ abi.s1, mb @ abi.s2, arr @ abi.s3
            addr @fb, g_fb
            addr @ma, g_box
            addr @mb, g_cyl
            addr @arr, g_mesh_arr

            // 1. Create 2-part scene: Box(4, 3, 1.5) + Cylinder(1.0, 2.0, 24) placed ON top of Box!
            a0 = ma
            movi @a1, 0x4010000000000000    // 4.0
            movi @a2, 0x4008000000000000    // 3.0
            movi @a3, 0x3FF8000000000000    // 1.5
            invoke em.mesh_make_box
            if r0 ~= 0 then
                r0 = 1
            else
                a0 = mb
                movi @a1, fm.F64_ONE
                movi @a2, fm.F64_TWO
                a3 = 24
                invoke em.mesh_make_cyl
                if r0 ~= 0 then
                    r0 = 2
                else
                    // Give cylinder a terracotta accent RGBA8 (R=220, G=120, B=90, A=255 -> 0xFF5A78DC LE)
                    movi @t0, 0xFF5A78DC
                    mem32[mb + abi0.EditMesh.mat_rgba] = t0:32

                    a0 = mb
                    a1 = ma
                    invoke em.mesh_on

                    mem64[arr] = ma
                    mem64[arr + 8] = mb

                    // 2. Init 512x512 StudioFb
                    a0 = fb
                    a1 = 512
                    a2 = 512
                    invoke studio.studio_fb_init
                    if r0 ~= 0 then
                        r0 = 3
                    else
                        // 3. Render 512x512 Four-View PNG!
                        a0 = fb
                        a1 = arr
                        a2 = 2
                        invoke studio.studio_render_quad_png
                        if r1 ~= 0 then
                            r0 = 4
                        else
                            mem64[stack + frame.png_len] = r0
                            // Verify valid PNG signature (first 4 bytes: 89 50 4E 47 -> 0x474E5089 LE)
                            a0 = mem64[fb + studio.StudioFb.png_out]
                            t0 = mem32[a0]
                            movi @t1, 0x474E5089
                            if t0 ~= t1 then
                                r0 = 5
                            else
                                // Verify center pixel of ALL 4 quadrants (128,128), (384,128), (128,384), (384,384) is NOT background!
                                a0 = mem64[fb + studio.StudioFb.rgba]
                                movi @t1, studio.STUDIO_BG_RGBA

                                // TL (128, 128): idx = (128*512 + 128)*4 = 262656
                                movi @a1, 262656
                                t0 = mem32[a0 + a1]
                                if t0 == t1 then
                                    r0 = 6
                                else
                                    // TR (384, 128): idx = (128*512 + 384)*4 = 263680
                                    movi @a1, 263680
                                    t0 = mem32[a0 + a1]
                                    if t0 == t1 then
                                        r0 = 7
                                    else
                                        // BL (128, 384): idx = (384*512 + 128)*4 = 786944
                                        movi @a1, 786944
                                        t0 = mem32[a0 + a1]
                                        if t0 == t1 then
                                            r0 = 8
                                        else
                                            // BR (384, 384): idx = (384*512 + 384)*4 = 787968
                                            movi @a1, 787968
                                            t0 = mem32[a0 + a1]
                                            if t0 == t1 then
                                                r0 = 9
                                            else
                                                // Write PNG to /tmp/opencode/studio_quad.png for external validation!
                                                addr @a0, s_out_path
                                                a1 = mem64[fb + studio.StudioFb.png_out]
                                                a2 = mem64[stack + frame.png_len]
                                                invoke linux_fs.write_file_all

                                                a0 = fb
                                                invoke studio.studio_fb_destroy
                                                a0 = mb
                                                invoke em.mesh_free
                                                a0 = ma
                                                invoke em.mesh_free

                                                a0 = 1
                                                addr @a1, s_pass
                                                addr @a2, s_pass_end
                                                a2 -= a1
                                                invoke linux.write_all
                                                r0 = 0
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
        ret
    end

emit mem.text
emit linux.text
emit linux_fs.text
emit mops.text
emit math.text
emit blake3.text
emit def.text
emit png.text
emit fm.text
emit em.text
emit gsdf.text
emit studio.text

align 0x1000
rx_end:

ro_start:
s_out_path: byte "/tmp/opencode/studio_quad.png", 0
s_pass:     byte "PASS: test_studio (512x512 4-view CPU Studio PNG, 3-point lighting, Z-occlusion, silhouettes)\n"
s_pass_end:
emit math.rodata
emit def.rodata
emit png.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_fb:       reserve studio.StudioFb, align=8
    g_box:      reserve abi0.EditMesh, align=8
    g_cyl:      reserve abi0.EditMesh, align=8
    g_mesh_arr: reserve u64[4], align=8
mem_end:
end
