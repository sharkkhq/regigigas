// tests/bench_tri_to_sdf.asm — Head-to-Head Scientific Benchmark:
//   Ground-Truth Triangles vs 256^3 Unsigned-Shell vs 256^3 / 512^3 / 1024^3 True-Signed + SurfaceRef SDF
//   Measures: 8-core build time (ms), 8-core 512x512 1x1 render time (ms), active bricks & RAM,
//             exact 3D geometric surface error (mean/max micrometers, <=0.1mm/<=0.5mm/<=2.0mm),
//             and writes apples-to-apples 512x512 full-body + 3.2x face-closeup PNGs!

import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as str
import "std/fmt.asm" as fmt
import "std/parse.asm" as prs
import "std/math_ops.asm" as mops
import "std/math_f64.asm" as math
import "std/os/linux.asm" as linux
import "std/os/linux_fs.asm" as linux_fs
import "std/os/epoll_linux.asm" as epl
import "std/os/sync_linux.asm" as sync
import "std/os/thread_linux.asm" as thr
import "std/atomic.asm" as atom
import "std/json.asm" as js
import "std/compress/deflate.asm" as def
import "std/gfx/png.asm" as png
import "std/crypto/blake3.asm" as blake3
import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l3_domain/sdf/grid_sdf.asm" as gsdf
import "src/l3_domain/sdf/exact_sdf.asm" as esdf
import "src/l4_render/studio.asm" as studio
import "src/l6_io/io_util.asm" as iou
import "src/l6_io/import_glb.asm" as iglb
import "src/l6_io/anim_glb.asm" as aglb

if_arch x86
    bits 64
end
org 0x400000

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

BENCH_W = 512
BENCH_H = 512

// Shared 8-thread benchmark job (128 bytes)
struct BenchJob, layout=c
    kind:     u32       // +0  0=stop, 1=gsdf_build, 2=gsdf_render, 3=esdf_build, 4=esdf_render
    measure:  u32       // +4
    grid_p:   u64       // +8
    arr_p:    u64       // +16
    mcnt:     u64       // +24
    fb_p:     u64       // +32
    cam_p:    u64       // +40
    _pad:     u64[10]   // +48..127
end
assert BenchJob.SIZE == 128

contract bench_main
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 8192
    stack_net 0
end

contract _worker_fn
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

contract _write_png_file
    inputs    abi.arg0, abi.arg1
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 1024
    stack_net 0
end

contract _print_z
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract _print_u64
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 128
    stack_net 0
end

contract _run_exact_cfg
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
    outputs   none
    clobbers  abi.volatile, flags
    stack_max 4096
    stack_net 0
end

region ro_local

s_human_glb:   byte "humanfemale.glb", 0
s_human_tex0:  byte "humanfemale_lod0_se_c2.png", 0
s_human_tex1:  byte "eyemouth_se_c.png", 0
s_hair_glb:    byte "princesshair2.glb", 0
s_hair_tex:    byte "simple_wave_color.png", 0
s_axe_glb:     byte "exp07_1h_axe_inflamed.glb", 0
s_axe_tex:     byte "axe_inflamed_colors.png", 0
s_clip_glb:    byte "2hs_idle-humanfemale_l0.glb", 0
s_bone_r:      byte "weaponrootright", 0

s_gt_body:     byte "bench_gt_body.png", 0
s_gt_face:     byte "bench_gt_face.png", 0
s_u256_body:   byte "bench_u256_body.png", 0
s_u256_face:   byte "bench_u256_face.png", 0

s_s256_rgb_b:  byte "bench_s256_rgb_body.png", 0
s_s256_rgb_f:  byte "bench_s256_rgb_face.png", 0
s_s256_srf_b:  byte "bench_s256_sref_body.png", 0
s_s256_srf_f:  byte "bench_s256_sref_face.png", 0
s_s256_ao_b:   byte "bench_s256_ao_body.png", 0
s_s256_ao_f:   byte "bench_s256_ao_face.png", 0

s_s512_srf_b:  byte "bench_s512_sref_body.png", 0
s_s512_srf_f:  byte "bench_s512_sref_face.png", 0
s_s512_ao_b:   byte "bench_s512_ao_body.png", 0
s_s512_ao_f:   byte "bench_s512_ao_face.png", 0

s_s1024_srf_b: byte "bench_s1024_sref_body.png", 0
s_s1024_srf_f: byte "bench_s1024_sref_face.png", 0
s_s1024_ao_b:  byte "bench_s1024_ao_body.png", 0
s_s1024_ao_f:  byte "bench_s1024_ao_face.png", 0

s_hdr:         byte "=== Regigigas Triangle-to-SDF Fidelity & Performance Benchmark (8-Core) ===\n", 0
s_gt_lbl:      byte "GT_TRIS  render_body_us=", 0
s_face_us:     byte " render_face_us=", 0
s_u256_lbl:    byte "U256_SHL build8_us=", 0
s_cfg_res:     byte "ESDF_N=", 0
s_cfg_mode:    byte " mode=", 0
s_cfg_bld1:    byte " build1_us=", 0
s_cfg_bld8:    byte " build8_us=", 0
s_cfg_ren1:    byte " ren1_body_us=", 0
s_cfg_ren8b:   byte " ren8_body_us=", 0
s_cfg_ren8f:   byte " ren8_face_us=", 0
s_cfg_brk:     byte " bricks=", 0
s_cfg_hits:    byte " err_hits=", 0
s_cfg_mean:    byte " mean_um=", 0
s_cfg_max:     byte " max_um=", 0
s_cfg_le100:   byte " le0.1mm=", 0
s_cfg_le500:   byte " le0.5mm=", 0
s_cfg_le2000:  byte " le2.0mm=", 0
s_nl:          byte "\n", 0

end

align 16
_start:
if_arch aarch64
    bl bench_main
    mov x8, sys.SYS_EXIT_GROUP
    svc 0
elseif_arch x86
    and rsp, -16
    call bench_main
    mov rdi, rax
    mov eax, sys.SYS_EXIT_GROUP
    syscall
end

align 4
_print_z:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        frame save abi.lr, abi.s0, align 16
            let p @ abi.s0
            p = a0
            invoke str.len
            a2 = r0
            a1 = p
            a0 = 1
            invoke linux.write
        end
        ret
    end

align 4
_print_u64:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        frame save abi.lr, locals(buf: u8[32]), align 16
            a2 = a0
            addr_stack @a0, frame.buf
            a1 = 30
            invoke fmt.u64_dec
            a2 = r0
            addr_stack @a1, frame.buf
            a0 = 1
            invoke linux.write
        end
        ret
    end

// _write_png_file(arg0=*StudioFb, arg1=path_z)
align 4
_write_png_file:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0
        frame save abi.lr, abi.s0, abi.s1, locals(fd: i64, plen: u64), align 16
            let fb @ abi.s0, pz @ abi.s1
            fb = a0
            pz = a1
            a0 = mem64[fb + studio.StudioFb.rgba]
            a1 = mem32[fb + studio.StudioFb.width]
            a2 = mem32[fb + studio.StudioFb.height]
            a3 = mem64[fb + studio.StudioFb.png_out]
            a4 = mem64[fb + studio.StudioFb.png_cap]
            a5 = fb
            a5 += studio.StudioFb.png_scratch
            invoke png.encode
            if r1 ~= 0 then
                mem64[stack + frame.plen] = r0
                movi @a0, sys.AT_FDCWD
                a1 = pz
                movi @a2, sys.O_WRONLY | sys.O_CREAT | sys.O_TRUNC
                movi @a3, 420
                invoke linux.openat
                if r0 >=s 0 then
                    mem64[stack + frame.fd] = r0
                    a0 = r0
                    a1 = mem64[fb + studio.StudioFb.png_out]
                    a2 = mem64[stack + frame.plen]
                    invoke linux.write
                    a0 = mem64[stack + frame.fd]
                    invoke linux.close
                end
            end
        end
        ret
    end

// Worker thread for 8-core parallel build & render!
align 4
_worker_fn:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1
        frame save abi.lr, abi.s0, locals(rt: u8[64]), align 16
            let wid @ abi.s0
            wid = a0
            repeat
                addr @a0, g_bar_start
                invoke thr.barrier_wait

                addr @a0, g_job
                t0 = mem32[a0 + BenchJob.kind]
                if t0 == 0 then
                    break
                elseif t0 == 1 then
                    a1 = mem64[a0 + BenchJob.arr_p]
                    a2 = mem64[a0 + BenchJob.mcnt]
                    a0 = mem64[a0 + BenchJob.grid_p]
                    a3 = wid
                    invoke gsdf.sdf_grid_build_zslab
                elseif t0 == 2 then
                    addr_stack @a1, frame.rt
                    a2 = mem64[a0 + BenchJob.fb_p]
                    t0 = mem64[a2 + studio.StudioFb.rgba]
                    mem64[a1 + gsdf.SdfRenderTarget.rgba] = t0
                    t0 = mem64[a2 + studio.StudioFb.zbuf]
                    mem64[a1 + gsdf.SdfRenderTarget.zbuf] = t0
                    t0 = BENCH_W
                    mem32[a1 + gsdf.SdfRenderTarget.fb_w] = t0:32
                    mem32[a1 + gsdf.SdfRenderTarget.vp_w] = t0:32
                    t0 = BENCH_H
                    mem32[a1 + gsdf.SdfRenderTarget.fb_h] = t0:32
                    mem32[a1 + gsdf.SdfRenderTarget.vp_h] = t0:32
                    t0 = 0
                    mem32[a1 + gsdf.SdfRenderTarget.vp_x] = t0:32
                    mem32[a1 + gsdf.SdfRenderTarget.vp_y] = t0:32
                    t0 = 1
                    mem32[a1 + gsdf.SdfRenderTarget.step] = t0:32
                    t0 = wid
                    t0 <<= 6
                    mem32[a1 + gsdf.SdfRenderTarget.y_start] = t0:32
                    t0 += 64
                    mem32[a1 + gsdf.SdfRenderTarget.y_end] = t0:32
                    t0 = mem64[a0 + BenchJob.cam_p]
                    mem64[a1 + gsdf.SdfRenderTarget.cam_p] = t0
                    a0 = mem64[a0 + BenchJob.grid_p]
                    invoke gsdf.sdf_grid_render_vp
                elseif t0 == 3 then
                    a1 = mem64[a0 + BenchJob.arr_p]
                    a2 = mem64[a0 + BenchJob.mcnt]
                    a0 = mem64[a0 + BenchJob.grid_p]
                    a3 = wid
                    invoke esdf.exact_sdf_build_zslab
                elseif t0 == 4 then
                    addr_stack @a1, frame.rt
                    a2 = mem64[a0 + BenchJob.fb_p]
                    t0 = mem64[a2 + studio.StudioFb.rgba]
                    mem64[a1 + esdf.ExactRenderTarget.rgba] = t0
                    t0 = mem64[a2 + studio.StudioFb.zbuf]
                    mem64[a1 + esdf.ExactRenderTarget.zbuf] = t0
                    t0 = BENCH_W
                    mem32[a1 + esdf.ExactRenderTarget.fb_w] = t0:32
                    mem32[a1 + esdf.ExactRenderTarget.vp_w] = t0:32
                    t0 = BENCH_H
                    mem32[a1 + esdf.ExactRenderTarget.fb_h] = t0:32
                    mem32[a1 + esdf.ExactRenderTarget.vp_h] = t0:32
                    t0 = 0
                    mem32[a1 + esdf.ExactRenderTarget.vp_x] = t0:32
                    mem32[a1 + esdf.ExactRenderTarget.vp_y] = t0:32
                    t0 = 1
                    mem32[a1 + esdf.ExactRenderTarget.step] = t0:32
                    t0 = wid
                    t0 <<= 6
                    mem32[a1 + esdf.ExactRenderTarget.y_start] = t0:32
                    t0 += 64
                    mem32[a1 + esdf.ExactRenderTarget.y_end] = t0:32
                    t0 = mem64[a0 + BenchJob.cam_p]
                    mem64[a1 + esdf.ExactRenderTarget.cam_p] = t0
                    t0 = mem32[a0 + BenchJob.measure]
                    mem32[a1 + esdf.ExactRenderTarget.measure] = t0:32
                    a0 = mem64[a0 + BenchJob.grid_p]
                    invoke esdf.exact_sdf_render_vp
                end

                addr @a0, g_bar_done
                invoke thr.barrier_wait
            until wid == 999
        end
        ret
    end

// _run_exact_cfg(arg0=dim_n, arg1=shade_mode, arg2=body_png_z, arg3=face_png_z, arg4=do_1core_bench, arg5=do_measure)
align 4
_run_exact_cfg:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(rt: u8[64], dn: u64, sm: u64, pb: u64, pf: u64, d1: u64, dm: u64, t0_ns: u64, b1_us: u64, b8_us: u64, r1_us: u64, r8b_us: u64, r8f_us: u64, wi: u64), align 16
            let eg @ abi.s0, job @ abi.s1, fb @ abi.s2
            mem64[stack + frame.dn] = a0
            mem64[stack + frame.sm] = a1
            mem64[stack + frame.pb] = a2
            mem64[stack + frame.pf] = a3
            mem64[stack + frame.d1] = a4
            mem64[stack + frame.dm] = a5

            addr @eg, g_esdf
            addr @job, g_job
            addr @fb, g_fb

            a0 = eg
            a1 = mem64[stack + frame.dn]
            invoke esdf.exact_sdf_set_res
            t0 = mem64[stack + frame.sm]
            mem32[eg + esdf.ExactSdf.shade_mode] = t0:32

            t0 = 0
            mem64[stack + frame.b1_us] = t0
            mem64[stack + frame.r1_us] = t0

            // Optional 1-core build timing
            t0 = mem64[stack + frame.d1]
            if t0 ~= 0 then
                invoke epl.clock_monotonic_ns
                mem64[stack + frame.t0_ns] = r0
                a0 = eg
                addr @a1, g_marr
                a2 = 3
                addr @a3, g_sinv
                invoke esdf.exact_sdf_begin_build
                t0 = 0
                mem64[stack + frame.wi] = t0
                while t0 <u 8 do
                    a0 = eg
                    addr @a1, g_marr
                    a2 = 3
                    a3 = t0
                    invoke esdf.exact_sdf_build_zslab
                    t0 = mem64[stack + frame.wi]
                    t0 += 1
                    mem64[stack + frame.wi] = t0
                end
                a0 = eg
                invoke esdf.exact_sdf_finish_build
                invoke epl.clock_monotonic_ns
                a0 = r0
                a1 = mem64[stack + frame.t0_ns]
                a0 -= a1
                movi @a1, 1000
                invoke mops.div_u64_checked
                mem64[stack + frame.b1_us] = r0
            end

            // 8-Core Parallel Build!
            invoke epl.clock_monotonic_ns
            mem64[stack + frame.t0_ns] = r0
            a0 = eg
            addr @a1, g_marr
            a2 = 3
            addr @a3, g_sinv
            invoke esdf.exact_sdf_begin_build
            t0 = 3
            mem32[job + BenchJob.kind] = t0:32
            mem64[job + BenchJob.grid_p] = eg
            addr @t0, g_marr
            mem64[job + BenchJob.arr_p] = t0
            t0 = 3
            mem64[job + BenchJob.mcnt] = t0
            addr @a0, g_bar_start
            invoke thr.barrier_wait
            a0 = eg
            addr @a1, g_marr
            a2 = 3
            a3 = 0
            invoke esdf.exact_sdf_build_zslab
            addr @a0, g_bar_done
            invoke thr.barrier_wait
            a0 = eg
            invoke esdf.exact_sdf_finish_build
            invoke epl.clock_monotonic_ns
            a0 = r0
            a1 = mem64[stack + frame.t0_ns]
            a0 -= a1
            movi @a1, 1000
            invoke mops.div_u64_checked
            mem64[stack + frame.b8_us] = r0

            // Optional 1-core render timing (+ exact single-thread geometric error measurement so zero race on counters!)
            t0 = mem64[stack + frame.dm]
            if t0 ~= 0 then
                invoke epl.clock_monotonic_ns
                mem64[stack + frame.t0_ns] = r0
                addr_stack @a1, frame.rt
                t0 = mem64[fb + studio.StudioFb.rgba]
                mem64[a1 + esdf.ExactRenderTarget.rgba] = t0
                t0 = mem64[fb + studio.StudioFb.zbuf]
                mem64[a1 + esdf.ExactRenderTarget.zbuf] = t0
                t0 = BENCH_W
                mem32[a1 + esdf.ExactRenderTarget.fb_w] = t0:32
                mem32[a1 + esdf.ExactRenderTarget.vp_w] = t0:32
                t0 = BENCH_H
                mem32[a1 + esdf.ExactRenderTarget.fb_h] = t0:32
                mem32[a1 + esdf.ExactRenderTarget.vp_h] = t0:32
                t0 = 0
                mem32[a1 + esdf.ExactRenderTarget.vp_x] = t0:32
                mem32[a1 + esdf.ExactRenderTarget.vp_y] = t0:32
                t0 = 1
                mem32[a1 + esdf.ExactRenderTarget.step] = t0:32
                t0 = 0
                mem32[a1 + esdf.ExactRenderTarget.y_start] = t0:32
                mem32[a1 + esdf.ExactRenderTarget.y_end] = t0:32
                addr @t0, g_cam_body
                mem64[a1 + esdf.ExactRenderTarget.cam_p] = t0
                t0 = 1
                mem32[a1 + esdf.ExactRenderTarget.measure] = t0:32
                a0 = eg
                invoke esdf.exact_sdf_render_vp
                invoke epl.clock_monotonic_ns
                a0 = r0
                a1 = mem64[stack + frame.t0_ns]
                a0 -= a1
                movi @a1, 1000
                invoke mops.div_u64_checked
                mem64[stack + frame.r1_us] = r0
            end

            // 8-Core Parallel Full-Body Render -> PNG
            invoke epl.clock_monotonic_ns
            mem64[stack + frame.t0_ns] = r0
            t0 = 4
            mem32[job + BenchJob.kind] = t0:32
            t0 = 0
            mem32[job + BenchJob.measure] = t0:32
            mem64[job + BenchJob.grid_p] = eg
            mem64[job + BenchJob.fb_p] = fb
            addr @t0, g_cam_body
            mem64[job + BenchJob.cam_p] = t0
            addr @a0, g_bar_start
            invoke thr.barrier_wait
            addr_stack @a1, frame.rt
            t0 = mem64[fb + studio.StudioFb.rgba]
            mem64[a1 + esdf.ExactRenderTarget.rgba] = t0
            t0 = mem64[fb + studio.StudioFb.zbuf]
            mem64[a1 + esdf.ExactRenderTarget.zbuf] = t0
            t0 = BENCH_W
            mem32[a1 + esdf.ExactRenderTarget.fb_w] = t0:32
            mem32[a1 + esdf.ExactRenderTarget.vp_w] = t0:32
            t0 = BENCH_H
            mem32[a1 + esdf.ExactRenderTarget.fb_h] = t0:32
            mem32[a1 + esdf.ExactRenderTarget.vp_h] = t0:32
            t0 = 0
            mem32[a1 + esdf.ExactRenderTarget.vp_x] = t0:32
            mem32[a1 + esdf.ExactRenderTarget.vp_y] = t0:32
            t0 = 1
            mem32[a1 + esdf.ExactRenderTarget.step] = t0:32
            t0 = 0
            mem32[a1 + esdf.ExactRenderTarget.y_start] = t0:32
            t0 = 64
            mem32[a1 + esdf.ExactRenderTarget.y_end] = t0:32
            addr @t0, g_cam_body
            mem64[a1 + esdf.ExactRenderTarget.cam_p] = t0
            t0 = 0
            mem32[a1 + esdf.ExactRenderTarget.measure] = t0:32
            a0 = eg
            invoke esdf.exact_sdf_render_vp
            addr @a0, g_bar_done
            invoke thr.barrier_wait
            invoke epl.clock_monotonic_ns
            a0 = r0
            a1 = mem64[stack + frame.t0_ns]
            a0 -= a1
            movi @a1, 1000
            invoke mops.div_u64_checked
            mem64[stack + frame.r8b_us] = r0
            a0 = fb
            a1 = mem64[stack + frame.pb]
            invoke _write_png_file

            // 8-Core Parallel 3.2x Face Close-Up Render -> PNG
            invoke epl.clock_monotonic_ns
            mem64[stack + frame.t0_ns] = r0
            addr @t0, g_cam_face
            mem64[job + BenchJob.cam_p] = t0
            addr @a0, g_bar_start
            invoke thr.barrier_wait
            addr_stack @a1, frame.rt
            addr @t0, g_cam_face
            mem64[a1 + esdf.ExactRenderTarget.cam_p] = t0
            a0 = eg
            invoke esdf.exact_sdf_render_vp
            addr @a0, g_bar_done
            invoke thr.barrier_wait
            invoke epl.clock_monotonic_ns
            a0 = r0
            a1 = mem64[stack + frame.t0_ns]
            a0 -= a1
            movi @a1, 1000
            invoke mops.div_u64_checked
            mem64[stack + frame.r8f_us] = r0
            a0 = fb
            a1 = mem64[stack + frame.pf]
            invoke _write_png_file

            // Print exact CSV-friendly benchmark line!
            addr @a0, s_cfg_res
            invoke _print_z
            a0 = mem64[stack + frame.dn]
            invoke _print_u64
            addr @a0, s_cfg_mode
            invoke _print_z
            a0 = mem64[stack + frame.sm]
            invoke _print_u64
            addr @a0, s_cfg_bld1
            invoke _print_z
            a0 = mem64[stack + frame.b1_us]
            invoke _print_u64
            addr @a0, s_cfg_bld8
            invoke _print_z
            a0 = mem64[stack + frame.b8_us]
            invoke _print_u64
            addr @a0, s_cfg_ren1
            invoke _print_z
            a0 = mem64[stack + frame.r1_us]
            invoke _print_u64
            addr @a0, s_cfg_ren8b
            invoke _print_z
            a0 = mem64[stack + frame.r8b_us]
            invoke _print_u64
            addr @a0, s_cfg_ren8f
            invoke _print_z
            a0 = mem64[stack + frame.r8f_us]
            invoke _print_u64
            addr @a0, s_cfg_brk
            invoke _print_z
            a0 = mem32[eg + esdf.ExactSdf.brick_cnt]
            invoke _print_u64
            t0 = mem64[eg + esdf.ExactSdf.err_hits]
            if t0 >u 0 then
                addr @a0, s_cfg_hits
                invoke _print_z
                a0 = mem64[eg + esdf.ExactSdf.err_hits]
                invoke _print_u64
                addr @a0, s_cfg_mean
                invoke _print_z
                a0 = mem64[eg + esdf.ExactSdf.err_sum_um]
                a1 = mem64[eg + esdf.ExactSdf.err_hits]
                invoke mops.div_u64_checked
                a0 = r0
                invoke _print_u64
                addr @a0, s_cfg_max
                invoke _print_z
                a0 = mem64[eg + esdf.ExactSdf.err_max_um]
                invoke _print_u64
                addr @a0, s_cfg_le100
                invoke _print_z
                a0 = mem64[eg + esdf.ExactSdf.err_le100]
                invoke _print_u64
                addr @a0, s_cfg_le500
                invoke _print_z
                a0 = mem64[eg + esdf.ExactSdf.err_le500]
                invoke _print_u64
                addr @a0, s_cfg_le2000
                invoke _print_z
                a0 = mem64[eg + esdf.ExactSdf.err_le2000]
                invoke _print_u64
            end
            addr @a0, s_nl
            invoke _print_z
        end
        ret
    end

align 4
bench_main:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(qc: u8[64], vp: u8[16], rt: u8[64], tmp_inv: u8[96], t0_ns: u64, tb_us: u64, tf_us: u64, stacks_p: u64, wi: u64), align 16
            let fb @ abi.s0, job @ abi.s1
            addr @fb, g_fb
            addr @job, g_job

            addr @a0, s_hdr
            invoke _print_z

            // 1. Load Human (body + eye slot 1) + PrincessHair2 + Inflamed Axe & pose at 2hs_idle t=0 + rot 180deg!
            movi @a0, sys.AT_FDCWD
            addr @a1, s_human_glb
            a2 = 15
            addr @a3, g_m0
            invoke iglb.glb_load_file_jailed
            movi @a0, sys.AT_FDCWD
            addr @a1, s_human_tex0
            a2 = 26
            addr @a3, g_m0
            a4 = 0
            invoke iglb.glb_load_png_tex_slot_jailed
            movi @a0, sys.AT_FDCWD
            addr @a1, s_human_tex1
            a2 = 17
            addr @a3, g_m0
            a4 = 1
            invoke iglb.glb_load_png_tex_slot_jailed
            movi @a0, sys.AT_FDCWD
            addr @a1, s_clip_glb
            a2 = 27
            addr @a3, g_m0
            invoke aglb.glb_bind_anim_jailed
            addr @a0, g_m0
            a1 = mem64[a0 + abi0.EditMesh.name_off]
            movi @t0, fm.F64_PI
            mem64[a1 + abi0.MeshExtra.post_rot_z] = t0
            addr @a0, g_m0
            a1 = 0
            invoke aglb.glb_tick_mesh_anim

            movi @a0, sys.AT_FDCWD
            addr @a1, s_hair_glb
            a2 = 17
            addr @a3, g_m1
            invoke iglb.glb_load_file_jailed
            movi @a0, sys.AT_FDCWD
            addr @a1, s_hair_tex
            a2 = 21
            addr @a3, g_m1
            a4 = 0
            invoke iglb.glb_load_png_tex_slot_jailed
            movi @a0, sys.AT_FDCWD
            addr @a1, s_clip_glb
            a2 = 27
            addr @a3, g_m1
            invoke aglb.glb_bind_anim_jailed
            addr @a0, g_m1
            a1 = mem64[a0 + abi0.EditMesh.name_off]
            movi @t0, fm.F64_PI
            mem64[a1 + abi0.MeshExtra.post_rot_z] = t0
            addr @a0, g_m1
            a1 = 0
            invoke aglb.glb_tick_mesh_anim

            movi @a0, sys.AT_FDCWD
            addr @a1, s_axe_glb
            a2 = 25
            addr @a3, g_m2
            invoke iglb.glb_load_file_jailed
            movi @a0, sys.AT_FDCWD
            addr @a1, s_axe_tex
            a2 = 23
            addr @a3, g_m2
            a4 = 0
            invoke iglb.glb_load_png_tex_slot_jailed
            addr @a0, g_m2
            addr @a1, g_m0
            addr @a2, s_bone_r
            a3 = 15
            invoke aglb.glb_attach_to_bone
            addr @a0, g_m2
            invoke aglb.glb_update_attached

            addr @a0, g_marr
            addr @t0, g_m0
            mem64[a0 + 0] = t0
            addr @t0, g_m1
            mem64[a0 + 8] = t0
            addr @t0, g_m2
            mem64[a0 + 16] = t0

            // Compute combined scene AABB g_sinv
            addr @a0, g_sinv
            movi @t0, fm.F64_POS_INF
            mem64[a0 + abi0.MeshInvariants.bbox_min_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_min_z] = t0
            movi @t0, fm.F64_NEG_INF
            mem64[a0 + abi0.MeshInvariants.bbox_max_x] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_y] = t0
            mem64[a0 + abi0.MeshInvariants.bbox_max_z] = t0
            t0 = 0
            mem64[stack + frame.wi] = t0
            while t0 <u 3 do
                addr @a0, g_marr
                a1 = t0
                a1 <<= 3
                a0 = mem64[a0 + a1]
                addr_stack @a1, frame.tmp_inv
                invoke em.mesh_compute_invariants
                addr @a0, g_sinv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_min
                addr @t0, g_sinv
                mem64[t0 + abi0.MeshInvariants.bbox_min_x] = r0
                addr @a0, g_sinv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_min
                addr @t0, g_sinv
                mem64[t0 + abi0.MeshInvariants.bbox_min_y] = r0
                addr @a0, g_sinv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_z]
                invoke fm.f64_min
                addr @t0, g_sinv
                mem64[t0 + abi0.MeshInvariants.bbox_min_z] = r0
                addr @a0, g_sinv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_x]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_x]
                invoke fm.f64_max
                addr @t0, g_sinv
                mem64[t0 + abi0.MeshInvariants.bbox_max_x] = r0
                addr @a0, g_sinv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_y]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_y]
                invoke fm.f64_max
                addr @t0, g_sinv
                mem64[t0 + abi0.MeshInvariants.bbox_max_y] = r0
                addr @a0, g_sinv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_max_z]
                addr_stack @a1, frame.tmp_inv
                a1 = mem64[a1 + abi0.MeshInvariants.bbox_max_z]
                invoke fm.f64_max
                addr @t0, g_sinv
                mem64[t0 + abi0.MeshInvariants.bbox_max_z] = r0
                t0 = mem64[stack + frame.wi]
                t0 += 1
                mem64[stack + frame.wi] = t0
            end

            // Setup 2 identical test cameras:
            //   g_cam_body: 3/4 Front-Right Hero Full Body (yaw=-0.45, pitch=+0.22, zoom=1.12)
            //   g_cam_face: 3.2x Face/Upper-Body Close-Up  (yaw=-0.22, pitch=+0.08, pan_z=+0.74, zoom=3.2)
            addr_stack @a0, frame.qc
            a1 = 64
            invoke mem.zero
            addr_stack @t0, frame.qc
            movi @t1, 0xBFDCCCCC00000000
            mem64[t0 + studio.QuadCam.yaw] = t1    // -0.45
            movi @t1, 0x3FCC28F5C28F5C29
            mem64[t0 + studio.QuadCam.pitch] = t1    // +0.22
            movi @t1, 0x3FF1EB851EB851EC
            mem64[t0 + studio.QuadCam.zoom] = t1    // 1.12
            addr @a0, g_cam_body
            addr @a1, g_sinv
            a2 = BENCH_W
            addr_stack @a3, frame.qc
            invoke studio.studio_cam_from_quad

            addr_stack @a0, frame.qc
            a1 = 64
            invoke mem.zero
            addr_stack @t0, frame.qc
            movi @t1, 0xBFCC28F5C28F5C29
            mem64[t0 + studio.QuadCam.yaw] = t1    // -0.22
            movi @t1, 0x3FB47AE147AE147B
            mem64[t0 + studio.QuadCam.pitch] = t1    // +0.08
            movi @t1, 0x3FE7AE147AE147AE
            mem64[t0 + studio.QuadCam.pan_z] = t1    // +0.74m (up to face!)
            movi @t1, 0x400999999999999A
            mem64[t0 + studio.QuadCam.zoom] = t1    // 3.2x zoom!
            addr @a0, g_cam_face
            addr @a1, g_sinv
            a2 = BENCH_W
            addr_stack @a3, frame.qc
            invoke studio.studio_cam_from_quad

            // Init StudioFb (512x512)
            a0 = fb
            a1 = BENCH_W
            a2 = BENCH_H
            invoke studio.studio_fb_init

            // 2. Render Ground-Truth Triangles (body + 3.2x face close-up)!
            addr_stack @t0, frame.vp
            t1 = 0
            mem32[t0 + studio.StudioVp.x] = t1:32
            mem32[t0 + studio.StudioVp.y] = t1:32
            t1 = BENCH_W
            mem32[t0 + studio.StudioVp.w] = t1:32
            mem32[t0 + studio.StudioVp.h] = t1:32

            invoke epl.clock_monotonic_ns
            mem64[stack + frame.t0_ns] = r0
            a0 = fb
            invoke studio.studio_clear
            a0 = fb
            addr @a1, g_m0
            addr @a2, g_cam_body
            addr_stack @a3, frame.vp
            invoke studio.studio_draw_mesh_vp
            a0 = fb
            addr @a1, g_m1
            addr @a2, g_cam_body
            addr_stack @a3, frame.vp
            invoke studio.studio_draw_mesh_vp
            a0 = fb
            addr @a1, g_m2
            addr @a2, g_cam_body
            addr_stack @a3, frame.vp
            invoke studio.studio_draw_mesh_vp
            invoke epl.clock_monotonic_ns
            a0 = r0
            a1 = mem64[stack + frame.t0_ns]
            a0 -= a1
            movi @a1, 1000
            invoke mops.div_u64_checked
            mem64[stack + frame.tb_us] = r0
            a0 = fb
            addr @a1, s_gt_body
            invoke _write_png_file

            invoke epl.clock_monotonic_ns
            mem64[stack + frame.t0_ns] = r0
            a0 = fb
            invoke studio.studio_clear
            a0 = fb
            addr @a1, g_m0
            addr @a2, g_cam_face
            addr_stack @a3, frame.vp
            invoke studio.studio_draw_mesh_vp
            a0 = fb
            addr @a1, g_m1
            addr @a2, g_cam_face
            addr_stack @a3, frame.vp
            invoke studio.studio_draw_mesh_vp
            a0 = fb
            addr @a1, g_m2
            addr @a2, g_cam_face
            addr_stack @a3, frame.vp
            invoke studio.studio_draw_mesh_vp
            invoke epl.clock_monotonic_ns
            a0 = r0
            a1 = mem64[stack + frame.t0_ns]
            a0 -= a1
            movi @a1, 1000
            invoke mops.div_u64_checked
            mem64[stack + frame.tf_us] = r0
            a0 = fb
            addr @a1, s_gt_face
            invoke _write_png_file

            addr @a0, s_gt_lbl
            invoke _print_z
            a0 = mem64[stack + frame.tb_us]
            invoke _print_u64
            addr @a0, s_face_us
            invoke _print_z
            a0 = mem64[stack + frame.tf_us]
            invoke _print_u64
            addr @a0, s_nl
            invoke _print_z

            // 3. Spawn 7 persistent worker threads (8 cores total!)
            addr @a0, g_bar_start
            a1 = 8
            invoke thr.barrier_init
            addr @a0, g_bar_done
            a1 = 8
            invoke thr.barrier_init
            movi @a0, 458752
            a1 = sys.PROT_READ | sys.PROT_WRITE
            invoke linux.mmap_anon
            mem64[stack + frame.stacks_p] = r0
            t0 = 1
            mem64[stack + frame.wi] = t0
            while t0 <u 8 do
                addr @a0, _worker_fn
                a1 = t0
                a2 = t0
                a2 <<= 16
                t1 = mem64[stack + frame.stacks_p]
                a2 += t1
                a3 = t0
                a3 <<= 2
                addr @t1, g_ctids
                a3 += t1
                invoke thr.spawn
                t0 = mem64[stack + frame.wi]
                t0 += 1
                mem64[stack + frame.wi] = t0
            end

            // 4. Benchmark Baseline v2: 256^3 Unsigned-Shell (grid_sdf.asm)
            addr @a0, g_gsdf
            invoke gsdf.sdf_grid_init
            invoke epl.clock_monotonic_ns
            mem64[stack + frame.t0_ns] = r0
            addr @a0, g_gsdf
            addr @a1, g_sinv
            invoke gsdf.sdf_grid_begin_build
            t0 = 1
            mem32[job + BenchJob.kind] = t0:32
            addr @t0, g_gsdf
            mem64[job + BenchJob.grid_p] = t0
            addr @t0, g_marr
            mem64[job + BenchJob.arr_p] = t0
            t0 = 3
            mem64[job + BenchJob.mcnt] = t0
            addr @a0, g_bar_start
            invoke thr.barrier_wait
            addr @a0, g_gsdf
            addr @a1, g_marr
            a2 = 3
            a3 = 0
            invoke gsdf.sdf_grid_build_zslab
            addr @a0, g_bar_done
            invoke thr.barrier_wait
            addr @a0, g_gsdf
            invoke gsdf.sdf_grid_finish_build
            invoke epl.clock_monotonic_ns
            a0 = r0
            a1 = mem64[stack + frame.t0_ns]
            a0 -= a1
            movi @a1, 1000
            invoke mops.div_u64_checked
            mem64[stack + frame.tb_us] = r0

            // Render U256 body & face (8-core)
            invoke epl.clock_monotonic_ns
            mem64[stack + frame.t0_ns] = r0
            t0 = 2
            mem32[job + BenchJob.kind] = t0:32
            mem64[job + BenchJob.fb_p] = fb
            addr @t0, g_cam_body
            mem64[job + BenchJob.cam_p] = t0
            addr @a0, g_bar_start
            invoke thr.barrier_wait
            addr_stack @a1, frame.rt
            t0 = mem64[fb + studio.StudioFb.rgba]
            mem64[a1 + gsdf.SdfRenderTarget.rgba] = t0
            t0 = mem64[fb + studio.StudioFb.zbuf]
            mem64[a1 + gsdf.SdfRenderTarget.zbuf] = t0
            t0 = BENCH_W
            mem32[a1 + gsdf.SdfRenderTarget.fb_w] = t0:32
            mem32[a1 + gsdf.SdfRenderTarget.vp_w] = t0:32
            t0 = BENCH_H
            mem32[a1 + gsdf.SdfRenderTarget.fb_h] = t0:32
            mem32[a1 + gsdf.SdfRenderTarget.vp_h] = t0:32
            t0 = 0
            mem32[a1 + gsdf.SdfRenderTarget.vp_x] = t0:32
            mem32[a1 + gsdf.SdfRenderTarget.vp_y] = t0:32
            t0 = 1
            mem32[a1 + gsdf.SdfRenderTarget.step] = t0:32
            t0 = 0
            mem32[a1 + gsdf.SdfRenderTarget.y_start] = t0:32
            t0 = 64
            mem32[a1 + gsdf.SdfRenderTarget.y_end] = t0:32
            addr @t0, g_cam_body
            mem64[a1 + gsdf.SdfRenderTarget.cam_p] = t0
            addr @a0, g_gsdf
            invoke gsdf.sdf_grid_render_vp
            addr @a0, g_bar_done
            invoke thr.barrier_wait
            invoke epl.clock_monotonic_ns
            a0 = r0
            a1 = mem64[stack + frame.t0_ns]
            a0 -= a1
            movi @a1, 1000
            invoke mops.div_u64_checked
            mem64[stack + frame.tf_us] = r0
            a0 = fb
            addr @a1, s_u256_body
            invoke _write_png_file

            addr @t0, g_cam_face
            mem64[job + BenchJob.cam_p] = t0
            addr @a0, g_bar_start
            invoke thr.barrier_wait
            addr_stack @a1, frame.rt
            addr @t0, g_cam_face
            mem64[a1 + gsdf.SdfRenderTarget.cam_p] = t0
            addr @a0, g_gsdf
            invoke gsdf.sdf_grid_render_vp
            addr @a0, g_bar_done
            invoke thr.barrier_wait
            a0 = fb
            addr @a1, s_u256_face
            invoke _write_png_file

            addr @a0, s_u256_lbl
            invoke _print_z
            a0 = mem64[stack + frame.tb_us]
            invoke _print_u64
            addr @a0, s_cfg_ren8b
            invoke _print_z
            a0 = mem64[stack + frame.tf_us]
            invoke _print_u64
            addr @a0, s_cfg_brk
            invoke _print_z
            addr @a0, g_gsdf
            a0 = mem32[a0 + gsdf.SdfGrid.brick_count]
            invoke _print_u64
            addr @a0, s_nl
            invoke _print_z
            addr @a0, g_gsdf
            invoke gsdf.sdf_grid_destroy

            // 5. Run Full ExactSdf Fidelity Matrix: 256^3, 512^3, 1024^3!
            addr @a0, g_esdf
            a1 = 256
            invoke esdf.exact_sdf_init

            // 256^3: Mode 0 (Baked RGB), Mode 2 (SurfaceRef + TriLight + Error Probe), Mode 1 (SurfaceRef + SDF AO)
            a0 = 256
            a1 = 0
            addr @a2, s_s256_rgb_b
            addr @a3, s_s256_rgb_f
            a4 = 1
            a5 = 0
            invoke _run_exact_cfg
            a0 = 256
            a1 = 2
            addr @a2, s_s256_srf_b
            addr @a3, s_s256_srf_f
            a4 = 0
            a5 = 1
            invoke _run_exact_cfg
            a0 = 256
            a1 = 1
            addr @a2, s_s256_ao_b
            addr @a3, s_s256_ao_f
            a4 = 0
            a5 = 0
            invoke _run_exact_cfg

            // 512^3: Mode 2 (SurfaceRef + TriLight + Error Probe + 1-core build) & Mode 1 (SurfaceRef + SDF AO)
            movi @a0, 512
            a1 = 2
            addr @a2, s_s512_srf_b
            addr @a3, s_s512_srf_f
            a4 = 1
            a5 = 1
            invoke _run_exact_cfg
            movi @a0, 512
            a1 = 1
            addr @a2, s_s512_ao_b
            addr @a3, s_s512_ao_f
            a4 = 0
            a5 = 0
            invoke _run_exact_cfg

            // 1024^3: Mode 2 (SurfaceRef + TriLight + Error Probe + 1-core build) & Mode 1 (SurfaceRef + SDF AO)
            movi @a0, 1024
            a1 = 2
            addr @a2, s_s1024_srf_b
            addr @a3, s_s1024_srf_f
            a4 = 1
            a5 = 1
            invoke _run_exact_cfg
            movi @a0, 1024
            a1 = 1
            addr @a2, s_s1024_ao_b
            addr @a3, s_s1024_ao_f
            a4 = 0
            a5 = 0
            invoke _run_exact_cfg

            // 6. Cleanly stop & join 7 worker threads
            t0 = 0
            mem32[job + BenchJob.kind] = t0:32
            addr @a0, g_bar_start
            invoke thr.barrier_wait
            t0 = 1
            mem64[stack + frame.wi] = t0
            while t0 <u 8 do
                a0 = t0
                a0 <<= 2
                addr @t1, g_ctids
                a0 += t1
                invoke thr.join
                t0 = mem64[stack + frame.wi]
                t0 += 1
                mem64[stack + frame.wi] = t0
            end

            addr @a0, g_esdf
            invoke esdf.exact_sdf_destroy
            a0 = fb
            invoke studio.studio_fb_destroy
            r0 = 0
        end
        ret
    end

// ---- Emit Regions ----
emit mem.text
emit str.text
emit fmt.text
emit prs.text
emit mops.text
emit math.text
emit linux.text
emit linux_fs.text
emit epl.text
emit sync.text
emit thr.text
emit atom.text
emit js.text
emit def.text
emit png.text
emit blake3.text
emit fm.text
emit em.text
emit gsdf.text
emit esdf.text
emit studio.text
emit iou.text_fs
emit iou.text_glb
emit iglb.text
emit aglb.text

align 0x1000
rx_end:

ro_start:
emit ro_local
emit math.rodata
emit def.rodata
emit png.rodata
emit iou.rodata
emit iglb.rodata
emit aglb.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_m0:        reserve abi0.EditMesh, align=16
    g_m1:        reserve abi0.EditMesh, align=16
    g_m2:        reserve abi0.EditMesh, align=16
    g_marr:      reserve u64[4], align=16
    g_sinv:      reserve abi0.MeshInvariants, align=16
    g_cam_body:  reserve studio.StudioCam, align=16
    g_cam_face:  reserve studio.StudioCam, align=16
    g_fb:        reserve studio.StudioFb, align=16
    g_gsdf:      reserve gsdf.SdfGrid, align=64
    g_esdf:      reserve esdf.ExactSdf, align=64
    g_job:       reserve BenchJob, align=64
    g_bar_start: reserve thr.Barrier, align=16
    g_bar_done:  reserve thr.Barrier, align=16
    g_ctids:     reserve u32[8], align=16
mem_end:
end
