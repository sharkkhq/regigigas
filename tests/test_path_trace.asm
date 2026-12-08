// tests/test_path_trace.asm — Dual-Arch Mixed-Scene Path Tracer Verification
//                             (Tri-Mesh Floor + Gold Cube + Analytic SDF Torus-Sphere Blend +
//                              Exit-Bounded Woodcock Scattering SDF + Sparse Voxel BrickTree ->
//                              5-Pass A-Trous Denoiser -> OCIO AgX PNG)

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/atomic.asm" as atom
import "std/slab.asm" as slab
import "std/math_f16.asm" as f16
import "std/math_f64.asm" as math
import "std/fmt.asm" as fmt
import "std/ds/bytebuf.asm" as bb
import "std/compress/deflate.asm" as def
import "std/gfx/png.asm" as png
import "std/crypto/blake3.asm" as blake3
import "std/os/linux.asm" as linux
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l2_core/brick_tree.asm" as bt
import "src/l3_domain/tape_verify.asm" as tv
import "src/l3_domain/sdf/field.asm" as sdf
import "src/l4_render/core/render_core.asm" as rc
import "src/l4_render/path_trace/scene_bvh.asm" as bvh
import "src/l4_render/compositor/compositor.asm" as comp
import "src/l6_io/io_util.asm" as iou
import "src/l3_domain/sequencer/sequencer.asm" as seq
import "src/l4_render/path_trace/integrator.asm" as pt

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 10240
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
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(cfg: u8[160], df1: u8[96], ops1: u8[192], df2: u8[96], ops2: u8[64], off: u8[24], png_len: u64, fd: i64), align 16
            let sc @ abi.s0, mats @ abi.s1, msh @ abi.s2, tree @ abi.s3
            addr @sc, g_scene
            addr @mats, g_mats
            addr @msh, g_floor
            addr @tree, g_tree

            a0 = sc
            invoke bvh.pt_scene_init

            // ---- Setup 5 PBR Materials ----
            // Mat 0: Matte warm studio floor (0.65, 0.63, 0.60, met=0, rough=0.8)
            a0 = mats
            a1 = 320
            invoke mem.zero
            movi @t0, 0x3FE4CCCCCCCCCCCD            // 0.65
            mem64[mats + rc.RcMat.albedo_r] = t0
            movi @t0, 0x3FE428F5C28F5C29            // 0.63
            mem64[mats + rc.RcMat.albedo_g] = t0
            movi @t0, 0x3FE3333333333333            // 0.60
            mem64[mats + rc.RcMat.albedo_b] = t0
            movi @t0, 0x3FE999999999999A            // 0.8
            mem64[mats + rc.RcMat.roughness] = t0

            // Mat 1: Metallic Gold (0.95, 0.76, 0.35, met=0.85, rough=0.2)
            a0 = mats
            a0 += 64
            movi @t0, 0x3FEE666666666666            // 0.95
            mem64[a0 + rc.RcMat.albedo_r] = t0
            movi @t0, 0x3FE851EB851EB852            // 0.76
            mem64[a0 + rc.RcMat.albedo_g] = t0
            movi @t0, 0x3FD6666666666666            // 0.35
            mem64[a0 + rc.RcMat.albedo_b] = t0
            movi @t0, 0x3FEB333333333333            // 0.85
            mem64[a0 + rc.RcMat.metallic] = t0
            movi @t0, 0x3FC999999999999A            // 0.2
            mem64[a0 + rc.RcMat.roughness] = t0

            // Mat 2: Glossy Copper SDF (0.88, 0.45, 0.28, met=0.2, rough=0.25)
            a0 = mats
            a0 += 128
            movi @t0, 0x3FEC28F5C28F5C29            // 0.88
            mem64[a0 + rc.RcMat.albedo_r] = t0
            movi @t0, 0x3FDCCCCCCCCCCCCD            // 0.45
            mem64[a0 + rc.RcMat.albedo_g] = t0
            movi @t0, 0x3FD1EB851EB851EC            // 0.28
            mem64[a0 + rc.RcMat.albedo_b] = t0
            movi @t0, 0x3FC999999999999A            // 0.2
            mem64[a0 + rc.RcMat.metallic] = t0
            movi @t0, 0x3FD0000000000000            // 0.25
            mem64[a0 + rc.RcMat.roughness] = t0

            // Mat 3: Translucent Teal Scattering Resin (0.28, 0.78, 0.88)
            a0 = mats
            a0 += 192
            movi @t0, 0x3FD1EB851EB851EC            // 0.28
            mem64[a0 + rc.RcMat.albedo_r] = t0
            movi @t0, 0x3FE8F5C28F5C28F6            // 0.78
            mem64[a0 + rc.RcMat.albedo_g] = t0
            movi @t0, 0x3FEC28F5C28F5C29            // 0.88
            mem64[a0 + rc.RcMat.albedo_b] = t0
            movi @t0, 0x3FD999999999999A            // 0.4
            mem64[a0 + rc.RcMat.roughness] = t0

            // Mat 4: Cobalt Blue Voxels (0.22, 0.48, 0.90)
            a0 = mats
            a0 += 256
            movi @t0, 0x3FCC28F5C28F5C29            // 0.22
            mem64[a0 + rc.RcMat.albedo_r] = t0
            movi @t0, 0x3FDEB851EB851EB8            // 0.48
            mem64[a0 + rc.RcMat.albedo_g] = t0
            movi @t0, 0x3FECCCCCCCCCCCCD            // 0.90
            mem64[a0 + rc.RcMat.albedo_b] = t0
            movi @t0, 0x3FE0000000000000            // 0.5
            mem64[a0 + rc.RcMat.roughness] = t0

            // ---- Instance 0: Tri-Mesh Floor (16 x 16 x 0.4 at z = -1.2) ----
            a0 = msh
            movi @a1, 0x4030000000000000            // 16.0
            movi @a2, 0x4030000000000000
            movi @a3, 0x3FD999999999999A            // 0.4
            invoke em.mesh_make_box
            a0 = msh
            a1 = 0
            a2 = 0
            movi @a3, 0xBFF3333333333333            // -1.2
            invoke em.mesh_move
            a0 = sc
            a1 = msh
            a2 = 0
            invoke bvh.pt_scene_add_mesh

            // ---- Instance 1: Tri-Mesh Gold Cube (1.4^3 at (-2.1, 0.2, -0.3)) ----
            addr @msh, g_cube
            a0 = msh
            movi @a1, 0x3FF6666666666666            // 1.4
            movi @a2, 0x3FF6666666666666
            movi @a3, 0x3FF6666666666666
            invoke em.mesh_make_box
            a0 = msh
            movi @a1, 0xC000CCCCCCCCCCCD            // -2.1
            movi @a2, 0x3FC999999999999A            // +0.2
            movi @a3, 0xBFD3333333333333            // -0.3
            invoke em.mesh_move
            a0 = sc
            a1 = msh
            a2 = 1
            invoke bvh.pt_scene_add_mesh

            // ---- Instance 2: Analytic SDF Smooth-Blended Copper Torus + Sphere at (0, 0, 0) ----
            addr_stack @a0, frame.df1
            a1 = 96
            invoke mem.zero
            addr_stack @a0, frame.ops1
            a1 = 192
            invoke mem.zero
            addr_stack @a0, frame.ops1
            t0 = tv.FOP_PRIM_TORUS
            mem16[a0 + 0 + tv.FieldOp.opcode] = t0
            movi @t0, 0x3F800000                    // R=1.0f
            mem32[a0 + 0 + tv.FieldOp.p + 0] = t0:32
            movi @t0, 0x3EB33333                    // r=0.35f
            mem32[a0 + 0 + tv.FieldOp.p + 4] = t0:32
            t0 = tv.FOP_PRIM_SPHERE
            mem16[a0 + 64 + tv.FieldOp.opcode] = t0
            movi @t0, 0x3F4CCCCD                    // r=0.8f
            mem32[a0 + 64 + tv.FieldOp.p + 0] = t0:32
            t0 = tv.FOP_BOOL_UNION
            mem16[a0 + 128 + tv.FieldOp.opcode] = t0
            t0 = tv.FBLEND_SMOOTH << 4
            mem16[a0 + 128 + tv.FieldOp.flags] = t0
            movi @t0, 0x3E99999A                    // k=0.3f
            mem32[a0 + 128 + tv.FieldOp.geo_blend_k] = t0:32

            addr_stack @a1, frame.df1
            mem64[a1 + tv.DistanceField.op_tape_ptr] = a0
            t0 = 3
            mem32[a1 + tv.DistanceField.op_count] = t0:32
            movi @t0, 0xBFC00000                    // -1.5f
            mem32[a1 + tv.DistanceField.bbox_min + 0] = t0:32
            mem32[a1 + tv.DistanceField.bbox_min + 4] = t0:32
            mem32[a1 + tv.DistanceField.bbox_min + 8] = t0:32
            movi @t0, 0x3FC00000                    // +1.5f
            mem32[a1 + tv.DistanceField.bbox_max + 0] = t0:32
            mem32[a1 + tv.DistanceField.bbox_max + 4] = t0:32
            mem32[a1 + tv.DistanceField.bbox_max + 8] = t0:32
            movi @t0, 0x3F800000
            mem32[a1 + tv.DistanceField.lipschitz_global] = t0:32

            a0 = sc
            addr_stack @a1, frame.df1
            a2 = 2
            a3 = 0
            a4 = 0
            invoke bvh.pt_scene_add_sdf

            // ---- Instance 3: Translucent Teal Scattering SDF Sphere (r=0.85, sigma_t=1.2) at (+2.1, -0.2, -0.15) ----
            addr_stack @a0, frame.df2
            a1 = 96
            invoke mem.zero
            addr_stack @a0, frame.ops2
            a1 = 64
            invoke mem.zero
            addr_stack @a0, frame.ops2
            t0 = tv.FOP_PRIM_SPHERE
            mem16[a0 + tv.FieldOp.opcode] = t0
            movi @t0, 0x3F59999A                    // r=0.85f
            mem32[a0 + tv.FieldOp.p + 0] = t0:32
            addr_stack @a1, frame.df2
            mem64[a1 + tv.DistanceField.op_tape_ptr] = a0
            t0 = 1
            mem32[a1 + tv.DistanceField.op_count] = t0:32
            movi @t0, 0xBF666666                    // -0.9f
            mem32[a1 + tv.DistanceField.bbox_min + 0] = t0:32
            mem32[a1 + tv.DistanceField.bbox_min + 4] = t0:32
            mem32[a1 + tv.DistanceField.bbox_min + 8] = t0:32
            movi @t0, 0x3F666666                    // +0.9f
            mem32[a1 + tv.DistanceField.bbox_max + 0] = t0:32
            mem32[a1 + tv.DistanceField.bbox_max + 4] = t0:32
            mem32[a1 + tv.DistanceField.bbox_max + 8] = t0:32
            movi @t0, 0x3F800000
            mem32[a1 + tv.DistanceField.lipschitz_global] = t0:32

            addr_stack @a0, frame.off
            movi @t0, 0x4000CCCCCCCCCCCD            // +2.1
            mem64[a0 + 0] = t0
            movi @t0, 0xBFC999999999999A            // -0.2
            mem64[a0 + 8] = t0
            movi @t0, 0xBFC3333333333333            // -0.15
            mem64[a0 + 16] = t0
            a0 = sc
            addr_stack @a1, frame.df2
            a2 = 3
            addr_stack @a3, frame.off
            movi @a4, 0x3F99999A                    // sigma_t = 1.2f (Exit-Bounded Woodcock!)
            invoke bvh.pt_scene_add_sdf

            // ---- Instance 4: Sparse Voxel BrickTree 3-step stair block at (-0.6, -2.0, -1.0) ----
            a0 = tree
            movi @a1, 0x3FD999999999999A            // pitch = 0.4
            movi @a2, 4096
            invoke bt.brick_tree_init
            a0 = tree
            a1 = 0
            a2 = 0
            a3 = 0
            a4 = 1
            invoke bt.brick_set_voxel
            a0 = tree
            a1 = 1
            a2 = 0
            a3 = 0
            a4 = 1
            invoke bt.brick_set_voxel
            a0 = tree
            a1 = 2
            a2 = 0
            a3 = 0
            a4 = 1
            invoke bt.brick_set_voxel
            a0 = tree
            a1 = 1
            a2 = 0
            a3 = 1
            a4 = 1
            invoke bt.brick_set_voxel
            a0 = tree
            a1 = 2
            a2 = 0
            a3 = 1
            a4 = 1
            invoke bt.brick_set_voxel
            a0 = tree
            a1 = 2
            a2 = 0
            a3 = 2
            a4 = 1
            invoke bt.brick_set_voxel

            addr_stack @a0, frame.off
            movi @t0, 0xBFE3333333333333            // -0.6
            mem64[a0 + 0] = t0
            movi @t0, 0xC000000000000000            // -2.0
            mem64[a0 + 8] = t0
            movi @t0, 0xBFF0000000000000            // -1.0
            mem64[a0 + 16] = t0
            a0 = sc
            a1 = tree
            a2 = 4
            addr_stack @a3, frame.off
            a4 = 4
            invoke bvh.pt_scene_add_voxel

            // ---- Configure 256x256 @ 8 spp, 3 bounces, 5-pass A-Trous Denoiser, AgX PNG ----
            addr_stack @a0, frame.cfg
            a1 = pt.PtConfig.SIZE
            invoke mem.zero
            addr_stack @a0, frame.cfg
            t0 = 256
            mem32[a0 + pt.PtConfig.width] = t0:32
            mem32[a0 + pt.PtConfig.height] = t0:32
            t0 = 8
            mem32[a0 + pt.PtConfig.spp] = t0:32
            t0 = 3
            mem32[a0 + pt.PtConfig.max_bounces] = t0:32
            t0 = 5
            mem32[a0 + pt.PtConfig.denoise_passes] = t0:32
            t0 = 5
            mem32[a0 + pt.PtConfig.mat_count] = t0:32
            mem64[a0 + pt.PtConfig.mats_ptr] = mats
            t0 = 2026
            mem64[a0 + pt.PtConfig.seed] = t0
            // Camera at (0.0, -6.5, 2.8) looking at (0.0, 0.0, -0.3)
            t0 = 0
            mem64[a0 + pt.PtConfig.cam_pos + 0] = t0
            movi @t0, 0xC01A000000000000            // -6.5
            mem64[a0 + pt.PtConfig.cam_pos + 8] = t0
            movi @t0, 0x4006666666666666            // +2.8
            mem64[a0 + pt.PtConfig.cam_pos + 16] = t0
            t0 = 0
            mem64[a0 + pt.PtConfig.cam_target + 0] = t0
            mem64[a0 + pt.PtConfig.cam_target + 8] = t0
            movi @t0, 0xBFD3333333333333            // -0.3
            mem64[a0 + pt.PtConfig.cam_target + 16] = t0
            movi @t0, 0x3FDC000000000000            // tan_half = 0.4375
            mem64[a0 + pt.PtConfig.cam_tan_half] = t0
            // Soft area key light at (3.5, -4.0, 6.0), radius=1.5, warm white (8.0, 7.5, 6.8)
            movi @t0, 0x400C000000000000            // 3.5
            mem64[a0 + pt.PtConfig.light_pos + 0] = t0
            movi @t0, 0xC010000000000000            // -4.0
            mem64[a0 + pt.PtConfig.light_pos + 8] = t0
            movi @t0, 0x4018000000000000            // 6.0
            mem64[a0 + pt.PtConfig.light_pos + 16] = t0
            movi @t0, 0x4020000000000000            // 8.0
            mem64[a0 + pt.PtConfig.light_rgb + 0] = t0
            movi @t0, 0x401E000000000000            // 7.5
            mem64[a0 + pt.PtConfig.light_rgb + 8] = t0
            movi @t0, 0x401B333333333333            // 6.8
            mem64[a0 + pt.PtConfig.light_rgb + 16] = t0
            movi @t0, 0x3FF8000000000000            // 1.5
            mem64[a0 + pt.PtConfig.light_radius] = t0

            a0 = sc
            invoke bvh.pt_scene_build_bvh

            a0 = sc
            addr_stack @a1, frame.cfg
            addr @a2, g_png_out
            movi @a3, 524288
            invoke pt.pt_render_png
            if r1 ~= abi0.REGI_OK then
                r0 = 1
            else
                movi @t0, 5000
                if r0 <u t0 then
                    r0 = 2
                else
                mem64[stack + frame.png_len] = r0
                // Save rendered PNG to /tmp/opencode/m4c_pathtrace.png for local Molmo3-8B visual verification!
                movi @a0, sys.AT_FDCWD
                addr @a1, s_out_path
                movi @a2, sys.O_WRONLY | sys.O_CREAT | sys.O_TRUNC
                movi @a3, 0x1A4                     // 0644
                invoke linux.openat
                if r0 >=s 0 then
                    mem64[stack + frame.fd] = r0
                    a0 = r0
                    addr @a1, g_png_out
                    a2 = mem64[stack + frame.png_len]
                    invoke linux.write_all
                    a0 = mem64[stack + frame.fd]
                    invoke linux.close
                end

                a0 = sc
                invoke bvh.pt_scene_destroy
                addr @a0, g_floor
                invoke em.mesh_free
                addr @a0, g_cube
                invoke em.mesh_free
                a0 = tree
                invoke bt.brick_tree_destroy

                a0 = 1
                addr @a1, s_pass
                addr @a2, s_pass_end
                a2 -= a1
                invoke linux.write_all
                r0 = 0
            end
            end
        end
        ret
    end

emit mem.text
emit atom.text
emit slab.text
emit slab.linux
emit f16.text
emit math.text
emit fmt.text
emit bb.text
emit def.text
emit png.text
emit blake3.text
emit linux.text
emit fm.text
emit em.text
emit bt.text
emit tv.text
emit sdf.text
emit rc.text
emit bvh.text
emit comp.text
emit iou.text
emit seq.text
emit pt.text

align 0x1000
rx_end:

ro_start:
s_out_path: byte "/tmp/opencode/m4c_pathtrace.png", 0
s_pass:     byte "PASS: test_path_trace (256x256 8spp mixed Tri-Mesh + Analytic SDF + Exit-Bounded Woodcock Scattering + Sparse Voxel DDA -> 5-pass A-Trous -> OCIO AgX PNG)\n"
s_pass_end:

emit math.rodata
emit def.rodata
emit png.rodata
emit seq.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_scene:   reserve bvh.PtScene, align=64
    g_mats:    reserve u8[320], align=64
    g_floor:   reserve abi0.EditMesh, align=64
    g_cube:    reserve abi0.EditMesh, align=64
    g_tree:    reserve bt.BrickTree, align=64
    g_png_out: reserve u8[524288], align=16
mem_end:
end
