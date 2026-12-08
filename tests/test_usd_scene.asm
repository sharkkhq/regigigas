// tests/test_usd_scene.asm — Dual-Arch Verification of OpenUSD (.usda), Biovision (.bvh),
//                            Niantic SPZ v2 Gaussian Splatting Codec & Interchange Loss Disclosure

if_arch x86
    bits 64
end
org 0x400000

import "src/l0_abi/core.asm" as abi0
import "std/abi/elf64.asm" as elf
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/str.asm" as str
import "std/os/linux.asm" as linux
import "std/math_f64.asm" as math
import "std/fmt.asm" as fmt
import "std/fmt_float.asm" as ff
import "std/ds/bytebuf.asm" as bb
import "std/crypto/blake3.asm" as blake3
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "src/l3_domain/rig/armature.asm" as rig
import "src/l6_io/io_util.asm" as iou
import "src/l6_io/codec/usd_scene.asm" as usd

// ---- Test f64 Constants ----
T_F64_DT        = 0x3FA5555673AA1BC8    // 0.0416667
T_F64_TOL_1E3   = 0x3F50624DD2F1A9FC    // 0.001
T_F64_TOL_COL   = 0x3F847AE147AE147B    // 0.01
T_F64_TOL_SCL   = 0x3FB1EB851EB851EC    // 0.07

T_F64_NEG_1_5   = 0xBFF8000000000000    // -1.5
T_F64_2_25      = 0x4002000000000000    // 2.25
T_F64_0_5       = 0x3FE0000000000000    // 0.5
T_F64_3_0       = 0x4008000000000000    // 3.0
T_F64_NEG_0_75  = 0xBFE8000000000000    // -0.75
T_F64_NEG_2_0   = 0xC000000000000000    // -2.0
T_F64_0_125     = 0x3FC0000000000000    // 0.125
T_F64_NEG_4_5   = 0xC012000000000000    // -4.5
T_F64_1_3333    = 0x3FF55532617C1BDA    // 1.3333
T_F64_NEG_0_333 = 0xBFD554C985F06F69    // -0.3333
T_F64_NEG_5_75  = 0xC017000000000000    // -5.75
T_F64_0_25      = 0x3FD0000000000000    // 0.25
T_F64_0_8       = 0x3FE999999999999A    // 0.8
T_F64_0_2       = 0x3FC999999999999A    // 0.2
T_F64_0_4       = 0x3FD999999999999A    // 0.4
T_F64_0_6       = 0x3FE3333333333333    // 0.6
T_F64_0_9       = 0x3FECCCCCCCCCCCCD    // 0.9
T_F64_NEG_4_0   = 0xC010000000000000    // -4.0

ehdr:
    emit elf.elf64_wx3_header(entry=_start, base=ehdr, rx_size=rx_end - ehdr, ro_off=ro_start - ehdr, ro_vaddr=ro_start, ro_size=ro_end - ro_start, rw_off=rw_start - ehdr, rw_vaddr=rw_start, rw_filesz=0, rw_memsz=mem_end - rw_start)

contract _has_substr
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 64
    stack_net 0
end

contract _f64_near
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 64
    stack_net 0
end

contract run_tests
    inputs    none
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 2048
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

// _has_substr(arg0=hay, arg1=hay_len, arg2=needle, arg3=needle_len) -> ret0=1 found / 0 miss
align 4
_has_substr:
    do
        let r0 @ abi.ret0, r1 @ abi.ret1
        frame save abi.lr, align 16
            invoke str.find_substr
            r0 = r1
        end
        ret
    end

// _f64_near(arg0=a, arg1=b, arg2=tol) -> ret0=1 if |a - b| < tol else 0
align 4
_f64_near:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
        let r0 @ abi.ret0
        frame save abi.lr, abi.s0, align 16
            let tolv @ abi.s0
            tolv = a2
            invoke fm.f64_sub
            a0 = r0
            invoke fm.f64_abs
            a0 = r0
            a1 = tolv
            invoke fm.f64_cmp_lt
        end
        ret
    end

align 4
run_tests:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, abi.s5, locals(out_len: u64, err_code: u64), align 16
            let bbp @ abi.s0, buf @ abi.s1, ma @ abi.s2, idx @ abi.s3, sp_in @ abi.s4, sp_out @ abi.s5
            addr @bbp, g_out_bb
            addr @buf, g_out_buf
            addr @ma, g_box
            t0 = 0
            mem64[stack + frame.err_code] = t0

            // Init shared output ByteBuf (64 KiB)
            a0 = bbp
            a1 = buf
            movi @a2, 65536
            invoke bb.init

            // ================================================================
            // TEST 1: export_usda on a 2x2x2 EditMesh box
            // ================================================================
            a0 = ma
            movi @a1, fm.F64_TWO
            movi @a2, fm.F64_TWO
            movi @a3, fm.F64_TWO
            invoke em.mesh_make_box
            if r0 ~= 0 then
                t0 = 10
                mem64[stack + frame.err_code] = t0
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                addr @t1, g_mesh_arr
                mem64[t1] = ma
                a0 = t1
                a1 = 1
                a2 = bbp
                invoke usd.export_usda
                if r0 ~= abi0.REGI_OK then
                    t0 = 11
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = bbp
                invoke bb.len
                mem64[stack + frame.out_len] = r0

                // Must start with "#usda 1.0" at exact offset 0
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_usda_hdr
                addr @a3, s_chk_usda_hdr_end
                a3 -= a2
                invoke str.find_substr
                if r1 == 0 then
                    t0 = 12
                    mem64[stack + frame.err_code] = t0
                elseif r0 ~= 0 then
                    t0 = 13
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_upaxis
                addr @a3, s_chk_upaxis_end
                a3 -= a2
                invoke _has_substr
                if r0 == 0 then
                    t0 = 14
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_part0
                addr @a3, s_chk_part0_end
                a3 -= a2
                invoke _has_substr
                if r0 == 0 then
                    t0 = 15
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_fvc
                addr @a3, s_chk_fvc_end
                a3 -= a2
                invoke _has_substr
                if r0 == 0 then
                    t0 = 16
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_fvi
                addr @a3, s_chk_fvi_end
                a3 -= a2
                invoke _has_substr
                if r0 == 0 then
                    t0 = 17
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_pts
                addr @a3, s_chk_pts_end
                a3 -= a2
                invoke _has_substr
                if r0 == 0 then
                    t0 = 18
                    mem64[stack + frame.err_code] = t0
                end
            end

            a0 = ma
            invoke em.mesh_free

            // ================================================================
            // TEST 2: export_bvh on a 2-bone rig.Bone arm (3 frames, dt=0.0416667)
            // ================================================================
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = bbp
                invoke bb.reset

                // Zero and populate 2-bone arm
                addr @a0, g_bones
                movi @a1, 528                   // 2 * 264
                invoke mem.zero

                addr @t0, g_bones
                // Bone 0: root (parent = -1), head=(0,0,0), tail=(1,0,0)
                movi @t1, 0xFFFFFFFF
                mem32[t0 + rig.Bone.parent_idx] = t1:32
                movi @t1, fm.F64_ONE
                mem64[t0 + rig.Bone.rest_tail + 0] = t1

                // Bone 1: child of 0 (parent = 0), head=(1,0,0), tail=(2,0,0)
                t0 += rig.Bone.SIZE
                t1 = 0
                mem32[t0 + rig.Bone.parent_idx] = t1:32
                movi @t1, fm.F64_ONE
                mem64[t0 + rig.Bone.rest_head + 0] = t1
                movi @t1, fm.F64_TWO
                mem64[t0 + rig.Bone.rest_tail + 0] = t1

                addr @a0, g_bones
                a1 = 2
                a2 = 3
                movi @a3, T_F64_DT
                a4 = bbp
                invoke usd.export_bvh
                if r0 ~= abi0.REGI_OK then
                    t0 = 20
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = bbp
                invoke bb.len
                mem64[stack + frame.out_len] = r0

                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_hier
                addr @a3, s_chk_hier_end
                a3 -= a2
                invoke _has_substr
                if r0 == 0 then
                    t0 = 21
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_root0
                addr @a3, s_chk_root0_end
                a3 -= a2
                invoke _has_substr
                if r0 == 0 then
                    t0 = 22
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_joint1
                addr @a3, s_chk_joint1_end
                a3 -= a2
                invoke _has_substr
                if r0 == 0 then
                    t0 = 23
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_endsite
                addr @a3, s_chk_endsite_end
                a3 -= a2
                invoke _has_substr
                if r0 == 0 then
                    t0 = 24
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_motion
                addr @a3, s_chk_motion_end
                a3 -= a2
                invoke _has_substr
                if r0 == 0 then
                    t0 = 25
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                addr @a2, s_chk_frames3
                addr @a3, s_chk_frames3_end
                a3 -= a2
                invoke _has_substr
                if r0 == 0 then
                    t0 = 26
                    mem64[stack + frame.err_code] = t0
                end
            end

            // ================================================================
            // TEST 3: spz_encode -> spz_decode round-trip (4 splats, +/- coords)
            // ================================================================
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = bbp
                invoke bb.reset

                addr @sp_in, g_splats_in
                addr @sp_out, g_splats_out

                // Splat 0: (-1.5, 2.25, 0.5), rgb=(1.0, 0.5, 0.25), alpha=0.8, scale=-1.5
                t0 = sp_in
                movi @t1, T_F64_NEG_1_5
                mem64[t0 + usd.SpzSplat.x] = t1
                movi @t1, T_F64_2_25
                mem64[t0 + usd.SpzSplat.y] = t1
                movi @t1, T_F64_0_5
                mem64[t0 + usd.SpzSplat.z] = t1
                movi @t1, fm.F64_ONE
                mem64[t0 + usd.SpzSplat.r] = t1
                movi @t1, T_F64_0_5
                mem64[t0 + usd.SpzSplat.g] = t1
                movi @t1, T_F64_0_25
                mem64[t0 + usd.SpzSplat.b] = t1
                movi @t1, T_F64_0_8
                mem64[t0 + usd.SpzSplat.alpha] = t1
                movi @t1, T_F64_NEG_1_5
                mem64[t0 + usd.SpzSplat.scale] = t1

                // Splat 1: (3.0, -0.75, -2.0), rgb=(0.2, 0.4, 0.6), alpha=1.0, scale=0.0
                t0 += usd.SpzSplat.SIZE
                movi @t1, T_F64_3_0
                mem64[t0 + usd.SpzSplat.x] = t1
                movi @t1, T_F64_NEG_0_75
                mem64[t0 + usd.SpzSplat.y] = t1
                movi @t1, T_F64_NEG_2_0
                mem64[t0 + usd.SpzSplat.z] = t1
                movi @t1, T_F64_0_2
                mem64[t0 + usd.SpzSplat.r] = t1
                movi @t1, T_F64_0_4
                mem64[t0 + usd.SpzSplat.g] = t1
                movi @t1, T_F64_0_6
                mem64[t0 + usd.SpzSplat.b] = t1
                movi @t1, fm.F64_ONE
                mem64[t0 + usd.SpzSplat.alpha] = t1
                t1 = 0
                mem64[t0 + usd.SpzSplat.scale] = t1

                // Splat 2: (0.125, -4.5, 1.3333), rgb=(0.0, 1.0, 0.0), alpha=0.5, scale=2.25
                t0 += usd.SpzSplat.SIZE
                movi @t1, T_F64_0_125
                mem64[t0 + usd.SpzSplat.x] = t1
                movi @t1, T_F64_NEG_4_5
                mem64[t0 + usd.SpzSplat.y] = t1
                movi @t1, T_F64_1_3333
                mem64[t0 + usd.SpzSplat.z] = t1
                t1 = 0
                mem64[t0 + usd.SpzSplat.r] = t1
                movi @t1, fm.F64_ONE
                mem64[t0 + usd.SpzSplat.g] = t1
                t1 = 0
                mem64[t0 + usd.SpzSplat.b] = t1
                movi @t1, T_F64_0_5
                mem64[t0 + usd.SpzSplat.alpha] = t1
                movi @t1, T_F64_2_25
                mem64[t0 + usd.SpzSplat.scale] = t1

                // Splat 3: (-0.3333, 0.0, -5.75), rgb=(0.8, 0.2, 0.9), alpha=0.25, scale=-4.0
                t0 += usd.SpzSplat.SIZE
                movi @t1, T_F64_NEG_0_333
                mem64[t0 + usd.SpzSplat.x] = t1
                t1 = 0
                mem64[t0 + usd.SpzSplat.y] = t1
                movi @t1, T_F64_NEG_5_75
                mem64[t0 + usd.SpzSplat.z] = t1
                movi @t1, T_F64_0_8
                mem64[t0 + usd.SpzSplat.r] = t1
                movi @t1, T_F64_0_2
                mem64[t0 + usd.SpzSplat.g] = t1
                movi @t1, T_F64_0_9
                mem64[t0 + usd.SpzSplat.b] = t1
                movi @t1, T_F64_0_25
                mem64[t0 + usd.SpzSplat.alpha] = t1
                movi @t1, T_F64_NEG_4_0
                mem64[t0 + usd.SpzSplat.scale] = t1

                a0 = sp_in
                a1 = 4
                a2 = bbp
                invoke usd.spz_encode
                if r0 ~= abi0.REGI_OK then
                    t0 = 30
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = bbp
                invoke bb.len
                mem64[stack + frame.out_len] = r0
                // Expect exact 16 + 4 * 14 = 72 bytes
                if r0 ~= 72 then
                    t0 = 31
                    mem64[stack + frame.err_code] = t0
                else
                    // Verify NGSP magic and version == 2
                    t0 = mem32[buf + 0]
                    movi @t1, usd.SPZ_MAGIC
                    if t0 ~= t1 then
                        t0 = 32
                        mem64[stack + frame.err_code] = t0
                    else
                        t0 = mem32[buf + 4]
                        if t0 ~= 2 then
                            t0 = 33
                            mem64[stack + frame.err_code] = t0
                        end
                    end
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                // Decode all 4 splats
                a0 = buf
                a1 = mem64[stack + frame.out_len]
                a2 = sp_out
                a3 = 4
                invoke usd.spz_decode
                if r0 ~= 4 then
                    t0 = 34
                    mem64[stack + frame.err_code] = t0
                else
                    // Check every splat's XYZ within 1e-3, RGBA within 0.01, scale within 0.07
                    idx = 0
                    while idx <u 4 do
                        t0 = idx
                        t0 <<= 6
                        a0 = sp_in
                        a0 += t0
                        a1 = sp_out
                        a1 += t0
                        ma = a0         // reuse ma as cur_in, check fields
                        // X
                        a0 = mem64[ma + usd.SpzSplat.x]
                        a1 = mem64[a1 + usd.SpzSplat.x]
                        movi @a2, T_F64_TOL_1E3
                        invoke _f64_near
                        if r0 == 0 then
                            t0 = 35
                            mem64[stack + frame.err_code] = t0
                        end
                        // Y
                        t0 = idx
                        t0 <<= 6
                        t1 = sp_out
                        t1 += t0
                        a0 = mem64[ma + usd.SpzSplat.y]
                        a1 = mem64[t1 + usd.SpzSplat.y]
                        movi @a2, T_F64_TOL_1E3
                        invoke _f64_near
                        if r0 == 0 then
                            t0 = 36
                            mem64[stack + frame.err_code] = t0
                        end
                        // Z
                        t0 = idx
                        t0 <<= 6
                        t1 = sp_out
                        t1 += t0
                        a0 = mem64[ma + usd.SpzSplat.z]
                        a1 = mem64[t1 + usd.SpzSplat.z]
                        movi @a2, T_F64_TOL_1E3
                        invoke _f64_near
                        if r0 == 0 then
                            t0 = 37
                            mem64[stack + frame.err_code] = t0
                        end
                        // Alpha
                        t0 = idx
                        t0 <<= 6
                        t1 = sp_out
                        t1 += t0
                        a0 = mem64[ma + usd.SpzSplat.alpha]
                        a1 = mem64[t1 + usd.SpzSplat.alpha]
                        movi @a2, T_F64_TOL_COL
                        invoke _f64_near
                        if r0 == 0 then
                            t0 = 38
                            mem64[stack + frame.err_code] = t0
                        end
                        // R, G, B
                        t0 = idx
                        t0 <<= 6
                        t1 = sp_out
                        t1 += t0
                        a0 = mem64[ma + usd.SpzSplat.r]
                        a1 = mem64[t1 + usd.SpzSplat.r]
                        movi @a2, T_F64_TOL_COL
                        invoke _f64_near
                        if r0 == 0 then
                            t0 = 39
                            mem64[stack + frame.err_code] = t0
                        end
                        t0 = idx
                        t0 <<= 6
                        t1 = sp_out
                        t1 += t0
                        a0 = mem64[ma + usd.SpzSplat.g]
                        a1 = mem64[t1 + usd.SpzSplat.g]
                        movi @a2, T_F64_TOL_COL
                        invoke _f64_near
                        if r0 == 0 then
                            t0 = 40
                            mem64[stack + frame.err_code] = t0
                        end
                        t0 = idx
                        t0 <<= 6
                        t1 = sp_out
                        t1 += t0
                        a0 = mem64[ma + usd.SpzSplat.b]
                        a1 = mem64[t1 + usd.SpzSplat.b]
                        movi @a2, T_F64_TOL_COL
                        invoke _f64_near
                        if r0 == 0 then
                            t0 = 41
                            mem64[stack + frame.err_code] = t0
                        end
                        // Scale
                        t0 = idx
                        t0 <<= 6
                        t1 = sp_out
                        t1 += t0
                        a0 = mem64[ma + usd.SpzSplat.scale]
                        a1 = mem64[t1 + usd.SpzSplat.scale]
                        movi @a2, T_F64_TOL_SCL
                        invoke _f64_near
                        if r0 == 0 then
                            t0 = 42
                            mem64[stack + frame.err_code] = t0
                        end

                        idx += 1
                    end
                end
            end

            // Verify truncated SPZ buffers rejected with REGI_ERR_INVAL
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = 71                         // 1 byte short
                a2 = sp_out
                a3 = 4
                invoke usd.spz_decode
                t0 = abi0.REGI_ERR_INVAL
                if r0 ~= t0 then
                    t0 = 43
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = buf
                a1 = 10                         // shorter than header
                a2 = sp_out
                a3 = 4
                invoke usd.spz_decode
                t0 = abi0.REGI_ERR_INVAL
                if r0 ~= t0 then
                    t0 = 44
                    mem64[stack + frame.err_code] = t0
                end
            end

            // Verify corrupt magic rejected with REGI_ERR_INVAL
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                t1 = 0x58                       // 'X' instead of 'N'
                mem8[buf] = t1
                a0 = buf
                a1 = 72
                a2 = sp_out
                a3 = 4
                invoke usd.spz_decode
                t0 = abi0.REGI_ERR_INVAL
                if r0 ~= t0 then
                    t0 = 45
                    mem64[stack + frame.err_code] = t0
                end
            end

            // ================================================================
            // TEST 4: io_loss_report for 1..13 (valid) and 0, 14 (rejected)
            // ================================================================
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                idx = 1
                while idx <=u usd.FMT_COUNT do
                    a0 = bbp
                    invoke bb.reset

                    a0 = idx
                    a1 = bbp
                    invoke usd.io_loss_report
                    if r0 ~= abi0.REGI_OK then
                        t0 = 50
                        mem64[stack + frame.err_code] = t0
                    else
                        a0 = bbp
                        invoke bb.len
                        if r0 == 0 then
                            t0 = 51
                            mem64[stack + frame.err_code] = t0
                        else
                            a1 = r0
                            a0 = buf
                            addr @a2, s_chk_lost
                            addr @a3, s_chk_lost_end
                            a3 -= a2
                            invoke _has_substr
                            if r0 == 0 then
                                t0 = 52
                                mem64[stack + frame.err_code] = t0
                            end
                        end
                    end
                    idx += 1
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = 0
                a1 = bbp
                invoke usd.io_loss_report
                t0 = abi0.REGI_ERR_INVAL
                if r0 ~= t0 then
                    t0 = 53
                    mem64[stack + frame.err_code] = t0
                end
            end

            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = 14
                a1 = bbp
                invoke usd.io_loss_report
                t0 = abi0.REGI_ERR_INVAL
                if r0 ~= t0 then
                    t0 = 54
                    mem64[stack + frame.err_code] = t0
                end
            end

            // ================================================================
            // Final Result
            // ================================================================
            t0 = mem64[stack + frame.err_code]
            if t0 == 0 then
                a0 = 1
                addr @a1, s_pass
                addr @a2, s_pass_end
                a2 -= a1
                invoke linux.write_all
                r0 = 0
            else
                r0 = t0
            end
        end
        ret
    end

emit mem.text
emit str.text
emit linux.text
emit math.text
emit fmt.text
emit ff.text
emit bb.text
emit blake3.text
emit fm.text
emit em.text
emit iou.text
emit iou.text_f64
emit usd.text

align 0x1000
rx_end:

ro_start:
s_chk_usda_hdr: byte "#usda 1.0"
s_chk_usda_hdr_end:
s_chk_upaxis:   byte "upAxis = \"Z\""
s_chk_upaxis_end:
s_chk_part0:    byte "def Mesh \"Part_0\""
s_chk_part0_end:
s_chk_fvc:      byte "faceVertexCounts"
s_chk_fvc_end:
s_chk_fvi:      byte "faceVertexIndices"
s_chk_fvi_end:
s_chk_pts:      byte "point3f[] points"
s_chk_pts_end:
s_chk_hier:     byte "HIERARCHY"
s_chk_hier_end:
s_chk_root0:    byte "ROOT Bone_0"
s_chk_root0_end:
s_chk_joint1:   byte "JOINT Bone_1"
s_chk_joint1_end:
s_chk_endsite:  byte "End Site"
s_chk_endsite_end:
s_chk_motion:   byte "MOTION"
s_chk_motion_end:
s_chk_frames3:  byte "Frames: 3"
s_chk_frames3_end:
s_chk_lost:     byte "\"lost\":"
s_chk_lost_end:
s_pass:         byte "PASS: test_usd_scene (OpenUSD .usda, Biovision .bvh, Niantic SPZ v2 encode/decode, Loss Disclosure 1..13)\n"
s_pass_end:

emit math.rodata
emit usd.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
    g_box:        reserve abi0.EditMesh, align=8
    g_mesh_arr:   reserve u64[4], align=8
    g_bones:      reserve rig.Bone[2], align=8
    g_splats_in:  reserve usd.SpzSplat[4], align=8
    g_splats_out: reserve usd.SpzSplat[4], align=8
    g_out_bb:     reserve bb.ByteBuf, align=8
    g_out_buf:    reserve u8[65536], align=16
mem_end:
end
