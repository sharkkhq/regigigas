// src/l6_io/codec_vox.asm — Layer 6: Native Dual-Arch MagicaVoxel (.vox v150) Binary Writer & Reader
// Dependencies: src/l0_abi/core.asm, src/l2_core/brick_tree.asm, std/ds/bytebuf.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/brick_tree.asm" as bt
import "std/ds/bytebuf.asm" as bb

if_arch x86
    bits 64
end

VOX_MAGIC           = 0x20584F56        // "VOX "
VOX_VERSION         = 150
VOX_CHUNK_MAIN      = 0x4E49414D        // "MAIN"
VOX_CHUNK_SIZE      = 0x455A4953        // "SIZE"
VOX_CHUNK_XYZI      = 0x495A5958        // "XYZI"
VOX_CHUNK_RGBA      = 0x41424752        // "RGBA"

// ---- Contracts ----

contract export_vox_tree
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

contract export_vox
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 1536
    stack_net 0
end

contract import_vox
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 512
    stack_net 0
end

region text

// export_vox_tree(arg0=*BrickTree, arg1=*ByteBuf out_bb) -> ret0=REGI_OK / error
// Writes a spec-compliant MagicaVoxel 150 .vox container (MAIN -> SIZE + XYZI + RGBA).
align 4
export_vox_tree:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(minx: i64, miny: i64, minz: i64, maxx: i64, maxy: i64, maxz: i64, sx: u64, sy: u64, sz: u64, vcnt: u64, ix: i64, iy: i64, iz: i64), align 16
            let tr @ abi.s0, outb @ abi.s1, pal @ abi.s2, i @ abi.s3, tmp @ abi.s4
            tr = a0
            outb = a1

            t0 = mem32[tr + bt.BrickTree.voxel_count]
            mem64[stack + frame.vcnt] = t0
            if t0 == 0 then
                t1 = 0
                mem64[stack + frame.minx] = t1
                mem64[stack + frame.miny] = t1
                mem64[stack + frame.minz] = t1
                t1 = 1
                mem64[stack + frame.sx] = t1
                mem64[stack + frame.sy] = t1
                mem64[stack + frame.sz] = t1
                t1 = -1
                mem64[stack + frame.maxx] = t1
                mem64[stack + frame.maxy] = t1
                mem64[stack + frame.maxz] = t1
            else
                t0 = mem64[tr + bt.BrickTree.min_x]
                mem64[stack + frame.minx] = t0
                t1 = mem64[tr + bt.BrickTree.max_x]
                mem64[stack + frame.maxx] = t1
                t1 -= t0
                t1 += 1
                mem64[stack + frame.sx] = t1

                t0 = mem64[tr + bt.BrickTree.min_y]
                mem64[stack + frame.miny] = t0
                t1 = mem64[tr + bt.BrickTree.max_y]
                mem64[stack + frame.maxy] = t1
                t1 -= t0
                t1 += 1
                mem64[stack + frame.sy] = t1

                t0 = mem64[tr + bt.BrickTree.min_z]
                mem64[stack + frame.minz] = t0
                t1 = mem64[tr + bt.BrickTree.max_z]
                mem64[stack + frame.maxz] = t1
                t1 -= t0
                t1 += 1
                mem64[stack + frame.sz] = t1
            end

            // Header: "VOX " + u32(150)
            a0 = outb
            movi @a1, VOX_MAGIC
            invoke bb.push_u32_le
            a0 = outb
            a1 = VOX_VERSION
            invoke bb.push_u32_le

            // MAIN chunk: children_size = 24 (SIZE) + (16 + 4*vcnt) (XYZI) + 1036 (RGBA) = 1076 + 4*vcnt
            a0 = outb
            movi @a1, VOX_CHUNK_MAIN
            invoke bb.push_u32_le
            a0 = outb
            a1 = 0
            invoke bb.push_u32_le
            a1 = mem64[stack + frame.vcnt]
            a1 <<= 2
            movi @t0, 1076
            a1 += t0
            a0 = outb
            invoke bb.push_u32_le

            // SIZE chunk (24 B)
            a0 = outb
            movi @a1, VOX_CHUNK_SIZE
            invoke bb.push_u32_le
            a0 = outb
            a1 = 12
            invoke bb.push_u32_le
            a0 = outb
            a1 = 0
            invoke bb.push_u32_le
            a0 = outb
            a1 = mem64[stack + frame.sx]
            invoke bb.push_u32_le
            a0 = outb
            a1 = mem64[stack + frame.sy]
            invoke bb.push_u32_le
            a0 = outb
            a1 = mem64[stack + frame.sz]
            invoke bb.push_u32_le

            // XYZI chunk (16 + 4*vcnt B)
            a0 = outb
            movi @a1, VOX_CHUNK_XYZI
            invoke bb.push_u32_le
            a1 = mem64[stack + frame.vcnt]
            a1 <<= 2
            a1 += 4
            a0 = outb
            invoke bb.push_u32_le
            a0 = outb
            a1 = 0
            invoke bb.push_u32_le
            a0 = outb
            a1 = mem64[stack + frame.vcnt]
            invoke bb.push_u32_le

            // Emit each occupied voxel as (x-minx, y-miny, z-minz, color_idx)
            t0 = mem64[stack + frame.minz]
            mem64[stack + frame.iz] = t0
            t1 = mem64[stack + frame.maxz]
            while t0 <=s t1 do
                t0 = mem64[stack + frame.miny]
                mem64[stack + frame.iy] = t0
                t1 = mem64[stack + frame.maxy]
                while t0 <=s t1 do
                    t0 = mem64[stack + frame.minx]
                    mem64[stack + frame.ix] = t0
                    t1 = mem64[stack + frame.maxx]
                    while t0 <=s t1 do
                        a0 = tr
                        a1 = mem64[stack + frame.ix]
                        a2 = mem64[stack + frame.iy]
                        a3 = mem64[stack + frame.iz]
                        invoke bt.brick_get_voxel
                        if r0 ~= 0 then
                            tmp = r0
                            a1 = mem64[stack + frame.ix]
                            t0 = mem64[stack + frame.minx]
                            a1 -= t0
                            a0 = outb
                            invoke bb.push_u8
                            a1 = mem64[stack + frame.iy]
                            t0 = mem64[stack + frame.miny]
                            a1 -= t0
                            a0 = outb
                            invoke bb.push_u8
                            a1 = mem64[stack + frame.iz]
                            t0 = mem64[stack + frame.minz]
                            a1 -= t0
                            a0 = outb
                            invoke bb.push_u8
                            a0 = outb
                            a1 = tmp
                            invoke bb.push_u8
                        end
                        t0 = mem64[stack + frame.ix]
                        t0 += 1
                        mem64[stack + frame.ix] = t0
                        t1 = mem64[stack + frame.maxx]
                    end
                    t0 = mem64[stack + frame.iy]
                    t0 += 1
                    mem64[stack + frame.iy] = t0
                    t1 = mem64[stack + frame.maxy]
                end
                t0 = mem64[stack + frame.iz]
                t0 += 1
                mem64[stack + frame.iz] = t0
                t1 = mem64[stack + frame.maxz]
            end

            // RGBA palette chunk (1036 B; MagicaVoxel maps color c in 1..255 -> RGBA[c-1])
            a0 = outb
            movi @a1, VOX_CHUNK_RGBA
            invoke bb.push_u32_le
            a0 = outb
            movi @a1, 1024
            invoke bb.push_u32_le
            a0 = outb
            a1 = 0
            invoke bb.push_u32_le

            pal = mem64[tr + bt.BrickTree.palette]
            i = 1
            while i <u 256 do
                t0 = i
                t0 <<= 2
                a1 = mem32[pal + t0]
                a0 = outb
                invoke bb.push_u32_le
                i += 1
            end
            a0 = outb
            a1 = 0
            invoke bb.push_u32_le

            a0 = outb
            invoke bb.error
            if r0 ~= 0 then
                r0 = abi0.REGI_ERR_CAP
            else
                r0 = abi0.REGI_OK
            end
        end
        ret
    end

// export_vox(arg0=**EditMesh array, arg1=mesh_count, arg2=*ByteBuf out_bb) -> ret0=REGI_OK / error
// Voxelizes scene meshes (up to 16-voxel max dim) into a BrickTree and encodes as .vox v150!
align 4
export_vox:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tree: u8[320], mi: u64, st_ret: i64), align 16
            let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, trp @ abi.s3
            arr = a0
            cnt = a1
            outb = a2
            addr_stack @trp, frame.tree

            a0 = trp
            movi @a1, 0x3F50624DD2F1A9FC    // default 1mm voxel size
            a2 = 4096
            invoke bt.brick_tree_init
            if r0 == 0 then
                t0 = 0
                mem64[stack + frame.mi] = t0
                while t0 <u cnt do
                    t1 = t0
                    t1 <<= 3
                    a0 = mem64[arr + t1]
                    // Store mesh material RGBA into palette slot (mi + 1), guarded to < 256
                    a1 = mem32[a0 + abi0.EditMesh.mat_rgba]
                    a2 = t0
                    a2 += 1
                    if a2 <u 256 then
                        a3 = a2
                        a3 <<= 2
                        t1 = mem64[trp + bt.BrickTree.palette]
                        mem32[t1 + a3] = a1:32
                    else
                        a2 = 255
                    end

                    a1 = trp
                    a3 = a2                 // color_idx = min(mi + 1, 255)
                    a2 = 16                 // 16-voxel grid resolution
                    invoke bt.brick_voxelize_mesh

                    t0 = mem64[stack + frame.mi]
                    t0 += 1
                    mem64[stack + frame.mi] = t0
                end

                a0 = trp
                a1 = outb
                invoke export_vox_tree
                mem64[stack + frame.st_ret] = r0

                a0 = trp
                invoke bt.brick_tree_destroy
                r0 = mem64[stack + frame.st_ret]
            end
        end
        ret
    end

// import_vox(arg0=vox_ptr, arg1=vox_len, arg2=*BrickTree out_tree) -> ret0=REGI_OK / error
// Parses MagicaVoxel 150 binary container (VOX + MAIN -> SIZE/XYZI/RGBA) into BrickTree.
align 4
import_vox:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cid: u64, csz: u64, chsz: u64, vcnt: u64, vi: u64, vx: u64, vy: u64, vz: u64, vc: u64), align 16
            let src @ abi.s0, slen @ abi.s1, tr @ abi.s2, pos @ abi.s3, endp @ abi.s4
            src = a0
            slen = a1
            tr = a2

            if slen <u 20 then
                r0 = abi0.REGI_ERR_PARSE
            else
                t0 = mem32[src]
                movi @t1, VOX_MAGIC
                if t0 ~= t1 then
                    r0 = abi0.REGI_ERR_PARSE
                else
                    // Verify MAIN chunk FourCC at offset +8 (slen >= 20 already verified)
                    t0 = mem32[src + 8]
                    movi @t1, VOX_CHUNK_MAIN
                    if t0 ~= t1 then
                        r0 = abi0.REGI_ERR_PARSE
                    else
                    // Skip 8-byte header + 12-byte MAIN chunk header -> pos = 20
                    pos = 20
                    r0 = abi0.REGI_OK
                    mem64[stack + frame.vc] = r0
                    while pos <u slen do
                        t0 = slen
                        t0 -= pos
                        if t0 <u 12 then
                            break
                        end
                        t0 = mem32[src + pos]
                        mem64[stack + frame.cid] = t0
                        t1 = pos
                        t1 += 4
                        t0 = mem32[src + t1]
                        mem64[stack + frame.csz] = t0
                        t1 = pos
                        t1 += 8
                        t0 = mem32[src + t1]
                        mem64[stack + frame.chsz] = t0
                        pos += 12

                        t0 = slen
                        t0 -= pos
                        t1 = mem64[stack + frame.csz]
                        if t1 >u t0 then
                            t0 = abi0.REGI_ERR_PARSE
                            mem64[stack + frame.vc] = t0
                            break
                        end

                        t0 = mem64[stack + frame.cid]
                        movi @t1, VOX_CHUNK_XYZI
                        if t0 == t1 then
                            a0 = mem64[stack + frame.csz]
                            if a0 <u 4 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.vc] = t0
                                break
                            end
                            t1 = mem32[src + pos]
                            mem64[stack + frame.vcnt] = t1
                            a1 = t1
                            a1 <<= 2
                            a1 += 4
                            if a1 >u a0 then
                                t0 = abi0.REGI_ERR_PARSE
                                mem64[stack + frame.vc] = t0
                                break
                            end
                            endp = pos
                            endp += 4
                            t0 = 0
                            mem64[stack + frame.vi] = t0
                            while t0 <u t1 do
                                a1 = mem8[src + endp]
                                a2 = endp
                                a2 += 1
                                a2 = mem8[src + a2]
                                a3 = endp
                                a3 += 2
                                a3 = mem8[src + a3]
                                a4 = endp
                                a4 += 3
                                a4 = mem8[src + a4]
                                a0 = tr
                                invoke bt.brick_set_voxel
                                endp += 4
                                t0 = mem64[stack + frame.vi]
                                t0 += 1
                                mem64[stack + frame.vi] = t0
                                t1 = mem64[stack + frame.vcnt]
                            end
                        else
                            movi @t1, VOX_CHUNK_RGBA
                            if t0 == t1 then
                                t1 = mem64[stack + frame.csz]
                                if t1 >=u 1020 then
                                    a1 = mem64[tr + bt.BrickTree.palette]
                                    t0 = 0
                                    while t0 <u 255 do
                                        a2 = t0
                                        a2 <<= 2
                                        a3 = pos
                                        a3 += a2
                                        a3 = mem32[src + a3]
                                        a2 += 4             // RGBA[i] -> palette[i+1]
                                        mem32[a1 + a2] = a3:32
                                        t0 += 1
                                    end
                                end
                            end
                        end

                        t0 = mem64[stack + frame.csz]
                        pos += t0
                    end
                    r0 = mem64[stack + frame.vc]
                    end
                end
            end
        end
        ret
    end

end
