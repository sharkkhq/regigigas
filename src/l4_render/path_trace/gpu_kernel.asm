// src/l4_render/path_trace/gpu_kernel.asm — Layer 4: Adreno-Safe (<=31 vreg, <=16 KiB LDS) Portable GPU ShaderIr
//                                           Wavefront SDF/Mixed Path-Trace Compute Kernel (ir3 + RDNA3 + SPIR-V 1.0)
// Dependencies: src/l0_abi/core.asm, std/gpu/{shader_ir,adreno/ir3,amd/rdna,spirv}.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "std/gpu/shader_ir.asm" as shir
import "std/gpu/adreno/ir3.asm" as ir3
import "std/gpu/amd/rdna.asm" as rdna
import "std/gpu/spirv.asm" as spirv

if_arch x86
    bits 64
end

// Canonical Adreno-Safe Wavefront Kernel Budgets (docs/spec/05 §2.2)
GPU_WF_LOCAL_X       = 64
GPU_WF_LDS_BYTES     = 8192             // 8 KiB <= 16 KiB ceiling (32-deep BVH2/SDF stack)
GPU_WF_MAX_VREGS     = 31               // Adreno A7xx ir3 hard limit (our kernel uses v0..v21 = 22 vregs!)

// ---- Contracts ----

// gpu_build_wf_sdf_trace(arg0=*shir.ShaderIr, arg1=*shir.ShaderIrOp buf, arg2=cap_ops) -> ret0=REGI_OK|err
contract gpu_build_wf_sdf_trace
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 256
    stack_net 0
end

// gpu_verify_adreno_rdna_spirv(arg0=*shir.ShaderIr, arg1=*u8 scratch_64KiB, arg2=*u64 out_bytes_3) -> ret0=REGI_OK|err
contract gpu_verify_adreno_rdna_spirv
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 3584
    stack_net 0
end

region text

// ---- Build Portable Wavefront SDF Trace + Shade Compute Shader (v0..v21, 8 KiB LDS, 4 buffers, u0..u5) ----
// Buffer Contract (docs/spec/05 §2.2):
//   buf0: scene/SDF parameters
//   buf1: camera/material/light block
//   buf2: wavefront ray queue (32 B/ray: ox, oy, oz, tmin, dx, dy, dz, tmax)
//   buf3: HDR RGBA32F output + atomic hit counter at byte offset 0
// Uniforms (u0..u5, strictly <= 8 for RDNA CS compatibility!):
//   u0: ray_count (u32), u1: sphere_r (f32), u2: inv_lipschitz (f32),
//   u3..u5: key light unit dir (lx, ly, lz f32)
align 4
gpu_build_wf_sdf_trace:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, align 16
            let ir @ abi.s0
            ir = a0

            // Initialize ShaderIr directly (portable across x86-64 & AArch64 without 7th-arg stack quirk!)
            mem64[ir + shir.ShaderIr.ops] = a1
            t0 = 0
            mem64[ir + shir.ShaderIr.count] = t0
            mem64[ir + shir.ShaderIr.cap] = a2
            t0 = GPU_WF_LOCAL_X
            mem32[ir + shir.ShaderIr.local_x] = t0:32
            t0 = 1
            mem32[ir + shir.ShaderIr.local_y] = t0:32
            mem32[ir + shir.ShaderIr.local_z] = t0:32
            t0 = 4                              // 4 storage buffers (buf0..buf3), stage = SH_STAGE_COMPUTE (0)
            mem32[ir + shir.ShaderIr.num_bufs] = t0:32

            // Declare 8 KiB workgroup LDS (<= 16 KiB Adreno budget!)
            a0 = ir
            a1 = shir.SH_OP_SHARED_BYTES
            a2 = 0
            a3 = 0
            a4 = 0
            movi @a5, GPU_WF_LDS_BYTES
            invoke shir.shir_emit

            // v0 = GLOBAL_ID_X; v1 = u0 (ray_count)
            a0 = ir
            a1 = 0
            a2 = shir.SH_SYS_GLOBAL_ID_X
            invoke shir.shir_mov_sys
            a0 = ir
            a1 = 1
            a2 = 0
            invoke shir.shir_mov_uniform

            // if (v0 < u32 v1) {
            a0 = ir
            a1 = shir.SH_CMPTYPE_U32
            a2 = shir.SH_CMP_LT
            a3 = 0
            a4 = 1
            invoke shir.shir_if

            // v2 = byte_off = v0 << 5 (32 B per ray in buf2)
            a0 = ir
            a1 = shir.SH_OP_SHL_U32_IMM
            a2 = 2
            a3 = 0
            a4 = 0
            a5 = 5
            invoke shir.shir_emit

            // Load ox(v3), oy(v4), oz(v5), dx(v6), dy(v7), dz(v8) from buf2
            a0 = ir
            a1 = 3
            a2 = 2
            a3 = 2
            invoke shir.shir_load_u32

            a0 = ir
            a1 = shir.SH_OP_ADD_U32_IMM
            a2 = 9
            a3 = 2
            a4 = 0
            a5 = 4
            invoke shir.shir_emit
            a0 = ir
            a1 = 4
            a2 = 2
            a3 = 9
            invoke shir.shir_load_u32

            a0 = ir
            a1 = shir.SH_OP_ADD_U32_IMM
            a2 = 9
            a3 = 2
            a4 = 0
            a5 = 8
            invoke shir.shir_emit
            a0 = ir
            a1 = 5
            a2 = 2
            a3 = 9
            invoke shir.shir_load_u32

            a0 = ir
            a1 = shir.SH_OP_ADD_U32_IMM
            a2 = 9
            a3 = 2
            a4 = 0
            a5 = 16
            invoke shir.shir_emit
            a0 = ir
            a1 = 6
            a2 = 2
            a3 = 9
            invoke shir.shir_load_u32

            a0 = ir
            a1 = shir.SH_OP_ADD_U32_IMM
            a2 = 9
            a3 = 2
            a4 = 0
            a5 = 20
            invoke shir.shir_emit
            a0 = ir
            a1 = 7
            a2 = 2
            a3 = 9
            invoke shir.shir_load_u32

            a0 = ir
            a1 = shir.SH_OP_ADD_U32_IMM
            a2 = 9
            a3 = 2
            a4 = 0
            a5 = 24
            invoke shir.shir_emit
            a0 = ir
            a1 = 8
            a2 = 2
            a3 = 9
            invoke shir.shir_load_u32

            // Load uniforms: v10 = R (u1), v11 = inv_L (u2)
            a0 = ir
            a1 = 10
            a2 = 1
            invoke shir.shir_mov_uniform
            a0 = ir
            a1 = 11
            a2 = 2
            invoke shir.shir_mov_uniform

            // v12 = t (0.001f), v13 = step (0u), v14 = max_steps (64u), v15 = tol (1e-4f)
            a0 = ir
            a1 = 12
            movi @a2, 0x3A83126F                // 0.001f
            invoke shir.shir_mov_imm
            a0 = ir
            a1 = 13
            a2 = 0
            invoke shir.shir_mov_imm
            a0 = ir
            a1 = 14
            a2 = 64
            invoke shir.shir_mov_imm
            a0 = ir
            a1 = 15
            movi @a2, 0x38D1B717                // 1e-4f
            invoke shir.shir_mov_imm

            // while (v13 < u32 v14) {
            a0 = ir
            invoke shir.shir_while_begin
            a0 = ir
            a1 = shir.SH_CMPTYPE_U32
            a2 = shir.SH_CMP_LT
            a3 = 13
            a4 = 14
            invoke shir.shir_while_cond

            // px(v16) = ox + t*dx, py(v17) = oy + t*dy, pz(v18) = oz + t*dz
            a0 = ir
            a1 = 16
            a2 = 6
            a3 = 12
            a4 = 3
            invoke shir.shir_fma
            a0 = ir
            a1 = 17
            a2 = 7
            a3 = 12
            a4 = 4
            invoke shir.shir_fma
            a0 = ir
            a1 = 18
            a2 = 8
            a3 = 12
            a4 = 5
            invoke shir.shir_fma

            // dist2(v19) = px*px + py*py + pz*pz; d(v20) = sqrt(dist2) - R
            a0 = ir
            a1 = shir.SH_OP_FMUL
            a2 = 19
            a3 = 16
            a4 = 16
            invoke shir.shir_binop
            a0 = ir
            a1 = 19
            a2 = 17
            a3 = 17
            a4 = 19
            invoke shir.shir_fma
            a0 = ir
            a1 = 19
            a2 = 18
            a3 = 18
            a4 = 19
            invoke shir.shir_fma
            a0 = ir
            a1 = shir.SH_OP_FSQRT
            a2 = 20
            a3 = 19
            invoke shir.shir_unop
            a0 = ir
            a1 = shir.SH_OP_FSUB
            a2 = 20
            a3 = 20
            a4 = 10
            invoke shir.shir_binop

            // Advance t += max(d, 0.0) * inv_L (v12 = fma(v20, v11, v12))
            a0 = ir
            a1 = 21
            a2 = 0
            invoke shir.shir_mov_imm
            a0 = ir
            a1 = shir.SH_OP_FMAX
            a2 = 20
            a3 = 20
            a4 = 21
            invoke shir.shir_binop
            a0 = ir
            a1 = 12
            a2 = 20
            a3 = 11
            a4 = 12
            invoke shir.shir_fma

            // step++ (v13 += 1)
            a0 = ir
            a1 = shir.SH_OP_ADD_U32_IMM
            a2 = 13
            a3 = 13
            a4 = 0
            a5 = 1
            invoke shir.shir_emit

            a0 = ir
            invoke shir.shir_while_end

            // Store hit distance t(v12) into buf3 at byte offset (v0 + 1) * 4
            a0 = ir
            a1 = shir.SH_OP_ADD_U32_IMM
            a2 = 9
            a3 = 0
            a4 = 0
            a5 = 1
            invoke shir.shir_emit
            a0 = ir
            a1 = shir.SH_OP_SHL_U32_IMM
            a2 = 9
            a3 = 9
            a4 = 0
            a5 = 2
            invoke shir.shir_emit
            a0 = ir
            a1 = 3
            a2 = 9
            a3 = 12
            invoke shir.shir_store_u32

            // Atomic completed-ray counter in buf3[0]
            a0 = ir
            a1 = 21
            a2 = 0
            invoke shir.shir_mov_imm
            a0 = ir
            a1 = 19
            a2 = 1
            invoke shir.shir_mov_imm
            a0 = ir
            a1 = shir.SH_OP_ATOMIC_ADD_U32
            a2 = 20
            a3 = 21
            a4 = 19
            a5 = 3
            invoke shir.shir_emit

            a0 = ir
            invoke shir.shir_endif
            a0 = ir
            invoke shir.shir_end

            r0 = abi0.REGI_OK
        end
        ret
    end

// ---- Lower & Certify ShaderIr on ALL 3 GPU Backends (Adreno ir3 <=31 vreg + RDNA3 + SPIR-V 1.0) ----

// gpu_verify_adreno_rdna_spirv(arg0=*shir.ShaderIr, arg1=*u8 scratch_64KiB, arg2=*u64 out_bytes_3) -> ret0=REGI_OK|err
align 4
gpu_verify_adreno_rdna_spirv:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0

        frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(art: u8[32]), align 16
            let ir @ abi.s0, scr @ abi.s1, outm @ abi.s2
            ir = a0
            scr = a1
            outm = a2

            // 1. Adreno A7xx ir3 lowering (hard-rejects max_vreg >= 32!)
            a0 = ir
            a1 = scr
            movi @a2, 8192                      // 8192 qwords = 64 KiB
            addr_stack @a3, frame.art
            invoke ir3.ir3_lower_shader_ir
            if r0 == 0 then
                r0 = abi0.REGI_ERR_STRICT
            else
                // Verify Adreno LDS <= 16 KiB (shared_kib packed in flags[15:8]) & code_bytes > 0
                addr_stack @a0, frame.art
                t0 = mem32[a0 + shir.ShaderArtifact.flags]
                t0 >>= 8
                t0 &= 0xFF
                if t0 >u 16 then
                    r0 = abi0.REGI_ERR_CAP
                else
                    t0 = mem64[a0 + shir.ShaderArtifact.code_bytes]
                    if t0 == 0 then
                        r0 = abi0.REGI_ERR_INVAL
                    else
                        mem64[outm + 0] = t0

                        // 2. AMD RDNA 3 Wave32 lowering
                        a0 = ir
                        a1 = scr
                        movi @a2, 16384         // 16384 dwords = 64 KiB
                        addr_stack @a3, frame.art
                        invoke rdna.rdna3_lower_shader_ir
                        if r0 == 0 then
                            r0 = abi0.REGI_ERR_STRICT
                        else
                            addr_stack @a0, frame.art
                            t0 = mem64[a0 + shir.ShaderArtifact.code_bytes]
                            if t0 == 0 then
                                r0 = abi0.REGI_ERR_INVAL
                            else
                                mem64[outm + 8] = t0

                                // 3. SPIR-V 1.0 (Vulkan 1.0) lowering & magic verification (0x07230203)
                                a0 = ir
                                a1 = scr
                                movi @a2, 16384
                                addr_stack @a3, frame.art
                                invoke spirv.spirv_lower_shader_ir
                                if r0 == 0 then
                                    r0 = abi0.REGI_ERR_STRICT
                                else
                                    t0 = mem32[scr]
                                    movi @a1, 0x07230203
                                    if t0 ~= a1 then
                                        r0 = abi0.REGI_ERR_INVAL
                                    else
                                        addr_stack @a0, frame.art
                                        t0 = mem64[a0 + shir.ShaderArtifact.code_bytes]
                                        mem64[outm + 16] = t0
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

end
