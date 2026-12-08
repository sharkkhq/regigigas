// tests/test_export.asm — Dual-Arch Verification of Native OBJ, Binary STL & glTF 2.0 GLB Exporters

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
import "std/math_f64.asm" as math
import "std/fmt.asm" as fmt
import "std/fmt_float.asm" as ff
import "std/ds/bytebuf.asm" as bb
import "std/crypto/blake3.asm" as blake3
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l6_io/io_util.asm" as iou
import "src/l6_io/export.asm" as exp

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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
            let ma @ abi.s0, mb @ abi.s1, arr @ abi.s2, bbp @ abi.s3
            addr @ma, g_box
            addr @mb, g_cyl
            addr @arr, g_mesh_arr
            addr @bbp, g_out_bb

            // 1. Build 2-part scene: Box (8v, 12t) + Cylinder(24 segs: 50v, 96t) = 58v, 108t
            a0 = ma
            movi @a1, 0x4010000000000000    // 4.0
            movi @a2, 0x4008000000000000    // 3.0
            movi @a3, 0x3FF8000000000000    // 1.5
            invoke em.mesh_make_box

            a0 = mb
            movi @a1, fm.F64_ONE
            movi @a2, fm.F64_TWO
            a3 = 24
            invoke em.mesh_make_cyl
            movi @t0, 0xFF5A78DC
            mem32[mb + abi0.EditMesh.mat_rgba] = t0:32
            a0 = mb
            a1 = ma
            invoke em.mesh_on

            mem64[arr] = ma
            mem64[arr + 8] = mb

            // 2. Export OBJ
            a0 = bbp
            addr @a1, g_out_buf
            movi @a2, 131072
            invoke bb.init
            a0 = arr
            a1 = 2
            a2 = bbp
            invoke exp.export_obj
            if r0 ~= 0 then
                r0 = 1
            else
                a0 = bbp
                invoke bb.len
                a2 = r0
                addr @a0, s_obj_path
                addr @a1, g_out_buf
                invoke linux_fs.write_file_all

                // 3. Export Binary STL -> exact 84 + 108 * 50 == 5484 bytes!
                a0 = bbp
                invoke bb.reset
                a0 = arr
                a1 = 2
                a2 = bbp
                invoke exp.export_stl
                if r0 ~= 0 then
                    r0 = 2
                else
                    a0 = bbp
                    invoke bb.len
                    movi @t0, 5484
                    if r0 ~= t0 then
                        r0 = 3
                    else
                        a2 = r0
                        addr @a0, s_stl_path
                        addr @a1, g_out_buf
                        invoke linux_fs.write_file_all

                        // 4. Export Native glTF 2.0 GLB (Y-up PBR)
                        a0 = bbp
                        invoke bb.reset
                        a0 = arr
                        a1 = 2
                        a2 = bbp
                        invoke exp.export_glb
                        if r0 ~= 0 then
                            r0 = 4
                        else
                            // Check GLB magic ("glTF") and version (2)
                            addr @t0, g_out_buf
                            a0 = mem32[t0]
                            movi @t1, exp.GLB_MAGIC
                            if a0 ~= t1 then
                                r0 = 5
                            else
                                a0 = mem32[t0 + 4]
                                if a0 ~= 2 then
                                    r0 = 6
                                else
                                    a0 = bbp
                                    invoke bb.len
                                    a2 = r0
                                    addr @a0, s_glb_path
                                    addr @a1, g_out_buf
                                    invoke linux_fs.write_file_all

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
        ret
    end

emit mem.text
emit linux.text
emit linux_fs.text
emit math.text
emit fmt.text
emit ff.text
emit bb.text
emit blake3.text
emit fm.text
emit em.text
emit iou.text
emit iou.text_f64
emit exp.text

align 0x1000
rx_end:

ro_start:
s_obj_path: byte "/tmp/opencode/scene.obj", 0
s_stl_path: byte "/tmp/opencode/scene.stl", 0
s_glb_path: byte "/tmp/opencode/scene.glb", 0
s_pass:     byte "PASS: test_export (Wavefront OBJ, exact 5484-byte binary STL, glTF 2.0 Y-up PBR GLB)\n"
s_pass_end:
emit math.rodata
emit exp.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_box:      reserve abi0.EditMesh, align=8
    g_cyl:      reserve abi0.EditMesh, align=8
    g_mesh_arr: reserve u64[4], align=8
    g_out_bb:   reserve bb.ByteBuf, align=8
    g_out_buf:  reserve u8[131072], align=16
mem_end:
end
