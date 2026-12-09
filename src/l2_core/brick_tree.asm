// src/l2_core/brick_tree.asm — Layer 2: Unified 2-Level Sparse BrickTree (Voxels + f16 DistanceField)
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l2_core/edit_mesh.asm,
//               std/abi/linux.asm, std/mem.asm, std/slab.asm, std/math_f16.asm, std/os/linux.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Unified Sparse 3D Storage (docs/spec/08, 09, 10):
//   - Level 0: Open-addressed hash table of 256 BrickTile buckets (each tile = 4^3 = 64 slots = 32^3 voxels).
//   - Level 1: Each BrickSlot holds an 8^3 = 512-element VoxelBrick (u8[512] palette idx) OR
//              DistanceBrick (u16[512] IEEE-754 f16 signed distance via std/math_f16.asm).
//   - Mesh <-> Voxel coexistence: exact Z-ray triangle parity voxelizer (`brick_voxelize_mesh`) and
//     exposed-face-culled welded `brick_voxels_to_mesh` producing watertight WT=ok EditMeshes.

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/slab.asm" as slab
import "std/math_f16.asm" as f16
import "std/os/linux.asm" as linux

// ---- BrickTree Constants ----
BRICK_HASH_CAP      = 256               // power-of-2 hash buckets
BRICK_MAX_TILES     = 128               // up to 128 active 32^3 tiles
BRICK_MAX_VBRICKS   = 1024              // up to 1024 active 8^3 VoxelBricks (512 KiB)
BRICK_MAX_SBRICKS   = 512               // up to 512 active 8^3 DistanceBricks (512 KiB)

SLOT_EMPTY          = 0
SLOT_SOLID          = 1
SLOT_VOXEL          = 2
SLOT_SDF            = 3

// ---- Level-1 BrickSlot (16 bytes) ----
struct BrickSlot, layout=c
    payload_ptr: u64                    // +0  *u8[512] (VoxelBrick) or *u16[512] (DistanceBrick)
    kind:        u16                    // +8  SLOT_*
    flags:       u16                    // +10
    solid_val:   u32                    // +12 constant color or f16 value
end
assert BrickSlot.SIZE == 16

// ---- Level-0 BrickTile (1056 bytes = 32 B hdr + 64 * 16 B BrickSlots; covers 32^3 voxels) ----
struct BrickTile, layout=c
    tx:           i32                   // +0   tile coord X = floor(x / 32)
    ty:           i32                   // +4   tile coord Y = floor(y / 32)
    tz:           i32                   // +8   tile coord Z = floor(z / 32)
    active_slots: u32                   // +12
    next_tile:    u64                   // +16  hash bucket chain pointer (*BrickTile or 0)
    _pad0:        u64                   // +24
    slots:        u8[1024]              // +32..1055  BrickSlot[64] indexed by (sz<<4)|(sy<<2)|sx
end
assert BrickTile.SIZE == 1056
assert BrickTile.slots == 32

// ---- Unified BrickTree Handle (320 bytes) ----
struct BrickTree, layout=c
    tile_pool:   u8[80]                 // +0   slab.SlabPool (BrickTile 1056 B)
    vbrick_pool: u8[80]                 // +80  slab.SlabPool (VoxelBrick 512 B)
    sbrick_pool: u8[80]                 // +160 slab.SlabPool (DistanceBrick 1024 B)
    buckets:     u64                    // +240 *u64[256] hash buckets (2048 B)
    palette:     u64                    // +248 *u32[256] RGBA8 palette (1024 B)
    voxel_size:  u64                    // +256 f64 meters per voxel
    voxel_count: u32                    // +264 total non-zero voxels
    tile_count:  u32                    // +268 active BrickTile count
    min_x:       i64                    // +272 occupied voxel min/max bounds
    min_y:       i64                    // +280
    min_z:       i64                    // +288
    max_x:       i64                    // +296
    max_y:       i64                    // +304
    max_z:       i64                    // +312
end
assert BrickTree.SIZE == 320
assert BrickTree.vbrick_pool == 80
assert BrickTree.sbrick_pool == 160
assert BrickTree.buckets == 240

// ---- Contracts ----

contract brick_tree_init
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 320
    stack_net 0
end

contract brick_tree_destroy
    inputs    abi.arg0
    outputs   none
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

contract brick_set_voxel
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 320
    stack_net 0
end

contract brick_get_voxel
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 320
    stack_net 0
end

contract brick_set_sdf_f32
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 320
    stack_net 0
end

contract brick_get_sdf_f32
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0, abi.ret1
    clobbers  abi.volatile_gp, flags
    stack_max 320
    stack_net 0
end

contract brick_voxels_to_mesh
    inputs    abi.arg0, abi.arg1
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 768
    stack_net 0
end

contract brick_voxelize_mesh
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
    outputs   abi.ret0
    clobbers  abi.volatile, flags
    stack_max 960
    stack_net 0
end

// Internal helpers
contract _tile_find_or_alloc
    inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 192
    stack_net 0
end

contract _floor_div32
    inputs    abi.arg0
    outputs   abi.ret0
    clobbers  abi.t0, flags
    stack_max 0
    stack_net 0
end

region text

// ---- Signed Floor Division by 32 Helper ----
align 4
_floor_div32:
    do
        let x @ abi.arg0, res @ abi.ret0, t0 @ abi.t0
        if x <s 0 then
            t0 = 0
            t0 -= x
            t0 += 31
            t0 >>= 5
            res = 0
            res -= t0
        else
            res := x
            res >>= 5
        end
        ret
    end

// ---- Tile Hash Table Lookup / Allocation ----
// _tile_find_or_alloc(arg0=*BrickTree, arg1=tx, arg2=ty, arg3=tz, arg4=create_flag) -> ret0=*BrickTile or 0
align 4
_tile_find_or_alloc:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(cr_f: u64, b_idx: u64), align 16
            let tr @ abi.s0, tx @ abi.s1, ty @ abi.s2, tz @ abi.s3, cur @ abi.s4
            tr = a0
            tx = a1
            ty = a2
            tz = a3
            mem64[stack + frame.cr_f] = a4

            // Bucket hash = (tx * 73856093 ^ ty * 19349663 ^ tz * 83492791) & 255
            t0 = tx
            movi @t1, 73856093
            t0 *= t1
            a0 = ty
            movi @t1, 19349663
            a0 *= t1
            t0 ^= a0
            a0 = tz
            movi @t1, 83492791
            a0 *= t1
            t0 ^= a0
            t0 &= 255
            mem64[stack + frame.b_idx] = t0

            t0 <<= 3
            a0 = mem64[tr + BrickTree.buckets]
            cur = mem64[a0 + t0]

            // Walk bucket chain comparing (tx, ty, tz) as low 32 bits
            a1 = tx
            movi @a2, 0xFFFFFFFF
            a1 &= a2
            a3 = ty
            a3 &= a2
            a4 = tz
            a4 &= a2
            while cur ~= 0 do
                t0 = mem32[cur + BrickTile.tx]
                if t0 == a1 then
                    t0 = mem32[cur + BrickTile.ty]
                    if t0 == a3 then
                        t0 = mem32[cur + BrickTile.tz]
                        if t0 == a4 then
                            break
                        end
                    end
                end
                cur = mem64[cur + BrickTile.next_tile]
            end

            if cur == 0 then
                t0 = mem64[stack + frame.cr_f]
                if t0 ~= 0 then
                    a0 = tr
                    invoke slab.alloc
                    if r1 == 0 then
                        cur = r0
                        mem32[cur + BrickTile.tx] = tx:32
                        mem32[cur + BrickTile.ty] = ty:32
                        mem32[cur + BrickTile.tz] = tz:32

                        t0 = mem64[stack + frame.b_idx]
                        t0 <<= 3
                        a0 = mem64[tr + BrickTree.buckets]
                        t1 = mem64[a0 + t0]
                        mem64[cur + BrickTile.next_tile] = t1
                        mem64[a0 + t0] = cur

                        t0 = mem32[tr + BrickTree.tile_count]
                        t0 += 1
                        mem32[tr + BrickTree.tile_count] = t0:32
                    end
                end
            end
            r0 = cur
        end
        ret
    end

// ---- Lifecycle ----

// brick_tree_init(arg0=*BrickTree, arg1=voxel_size_f64, arg2=page_size) -> ret0=REGI_OK / error
align 4
brick_tree_init:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
            let tr @ abi.s0, vsz @ abi.s1, pgsz @ abi.s2
            tr = a0
            vsz = a1
            pgsz = a2
            if pgsz == 0 then
                pgsz = 4096
            end

            a0 = tr
            a1 = BrickTree.SIZE
            invoke mem.zero
            mem64[tr + BrickTree.voxel_size] = vsz

            // Init min/max bounds to +/- 0x3FFFFFFF
            movi @t0, 0x3FFFFFFF
            mem64[tr + BrickTree.min_x] = t0
            mem64[tr + BrickTree.min_y] = t0
            mem64[tr + BrickTree.min_z] = t0
            t1 = 0
            t1 -= t0
            mem64[tr + BrickTree.max_x] = t1
            mem64[tr + BrickTree.max_y] = t1
            mem64[tr + BrickTree.max_z] = t1

            // Tile slab (1056 B x 128)
            a0 = tr
            a1 = BrickTile.SIZE
            a2 = BRICK_MAX_TILES
            a3 = slab.FLAG_GUARD_PAGES | slab.FLAG_ZERO_ALLOC
            a4 = pgsz
            invoke slab.init_mmap
            if r0 ~= 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                // VoxelBrick slab (512 B x 1024)
                a0 = tr
                a0 += BrickTree.vbrick_pool
                a1 = 512
                a2 = BRICK_MAX_VBRICKS
                a3 = slab.FLAG_GUARD_PAGES | slab.FLAG_ZERO_ALLOC
                a4 = pgsz
                invoke slab.init_mmap
                if r0 ~= 0 then
                    a0 = tr
                    invoke slab.destroy_mmap
                    r0 = abi0.REGI_ERR_OOM
                else
                    // DistanceBrick slab (1024 B x 512)
                    a0 = tr
                    a0 += BrickTree.sbrick_pool
                    a1 = 1024
                    a2 = BRICK_MAX_SBRICKS
                    a3 = slab.FLAG_GUARD_PAGES | slab.FLAG_ZERO_ALLOC
                    a4 = pgsz
                    invoke slab.init_mmap
                    if r0 ~= 0 then
                        a0 = tr
                        a0 += BrickTree.vbrick_pool
                        invoke slab.destroy_mmap
                        a0 = tr
                        invoke slab.destroy_mmap
                        r0 = abi0.REGI_ERR_OOM
                    else
                        // 1 page (4096 B): [0..2048) hash buckets + [2048..3072) 256-color RGBA palette
                        a0 = 4096
                        a1 = sys.PROT_READ | sys.PROT_WRITE
                        invoke linux.mmap_anon
                        if r0 <s 0 then
                            a0 = tr
                            a0 += BrickTree.sbrick_pool
                            invoke slab.destroy_mmap
                            a0 = tr
                            a0 += BrickTree.vbrick_pool
                            invoke slab.destroy_mmap
                            a0 = tr
                            invoke slab.destroy_mmap
                            r0 = abi0.REGI_ERR_OOM
                        else
                            mem64[tr + BrickTree.buckets] = r0
                            t0 = r0
                            t0 += 2048
                            mem64[tr + BrickTree.palette] = t0

                            // Populate default studio palette (index 1 = clay, 2 = terracotta, 3 = steel, 4 = brass, rest warm gray)
                            movi @t1, em.DEFAULT_MAT_RGBA
                            a0 = 0
                            while a0 <u 256 do
                                a1 = a0
                                a1 <<= 2
                                mem32[t0 + a1] = t1:32
                                a0 += 1
                            end
                            movi @t1, 0xFF5A78DC
                            mem32[t0 + 8] = t1:32
                            movi @t1, 0xFFAAA098
                            mem32[t0 + 12] = t1:32
                            movi @t1, 0xFF50B8D8
                            mem32[t0 + 16] = t1:32
                            r0 = abi0.REGI_OK
                        end
                    end
                end
            end
        end
        ret
    end

// brick_tree_destroy(arg0=*BrickTree)
align 4
brick_tree_destroy:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1
        frame save abi.lr, abi.s0, align 16
            let tr @ abi.s0
            tr = a0
            a0 = mem64[tr + BrickTree.buckets]
            if a0 ~= 0 then
                a1 = 4096
                invoke linux.munmap
            end
            a0 = tr
            a0 += BrickTree.sbrick_pool
            invoke slab.destroy_mmap
            a0 = tr
            a0 += BrickTree.vbrick_pool
            invoke slab.destroy_mmap
            a0 = tr
            invoke slab.destroy_mmap
        end
        ret
    end

// ---- Sparse Voxel Read / Write ----

// brick_set_voxel(arg0=*BrickTree, arg1=x_i64, arg2=y_i64, arg3=z_i64, arg4=color_u8) -> ret0=REGI_OK / error
align 4
brick_set_voxel:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(col: u64, tx: i64, ty: i64, tz: i64, slot_p: u64), align 16
            let tr @ abi.s0, x @ abi.s1, y @ abi.s2, z @ abi.s3, tile @ abi.s4
            tr = a0
            x = a1
            y = a2
            z = a3
            mem64[stack + frame.col] = a4

            a0 = x
            invoke _floor_div32
            mem64[stack + frame.tx] = r0
            a0 = y
            invoke _floor_div32
            mem64[stack + frame.ty] = r0
            a0 = z
            invoke _floor_div32
            mem64[stack + frame.tz] = r0

            a0 = tr
            a1 = mem64[stack + frame.tx]
            a2 = mem64[stack + frame.ty]
            a3 = mem64[stack + frame.tz]
            a4 = 1
            invoke _tile_find_or_alloc
            if r0 == 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                tile = r0
                // slot_idx = ((z&31)>>3)<<4 | ((y&31)>>3)<<2 | ((x&31)>>3)
                t0 = z
                t0 &= 31
                t0 >>= 3
                t0 <<= 4
                t1 = y
                t1 &= 31
                t1 >>= 3
                t1 <<= 2
                t0 |= t1
                t1 = x
                t1 &= 31
                t1 >>= 3
                t0 |= t1

                t0 <<= 4                    // * BrickSlot.SIZE (16)
                t0 += BrickTile.slots
                t0 += tile
                mem64[stack + frame.slot_p] = t0

                a0 = mem64[t0 + BrickSlot.payload_ptr]
                if a0 == 0 then
                    a0 = tr
                    a0 += BrickTree.vbrick_pool
                    invoke slab.alloc
                    if r1 ~= 0 then
                        r0 = abi0.REGI_ERR_OOM
                        a0 = 0
                    else
                        t0 = mem64[stack + frame.slot_p]
                        mem64[t0 + BrickSlot.payload_ptr] = r0
                        t1 = SLOT_VOXEL
                        mem16[t0 + BrickSlot.kind] = t1
                        t1 = mem32[tile + BrickTile.active_slots]
                        t1 += 1
                        mem32[tile + BrickTile.active_slots] = t1:32
                        a0 := r0
                    end
                else
                    t1 = mem16[t0 + BrickSlot.kind]
                    if t1 ~= SLOT_VOXEL then
                        r0 = abi0.REGI_ERR_INVAL
                        a0 = 0
                    end
                end

                if a0 ~= 0 then
                    // local idx = ((z&7)<<6) | ((y&7)<<3) | (x&7)
                    t0 = z
                    t0 &= 7
                    t0 <<= 6
                    t1 = y
                    t1 &= 7
                    t1 <<= 3
                    t0 |= t1
                    t1 = x
                    t1 &= 7
                    t0 |= t1

                    t1 = mem8[a0 + t0]
                    a1 = mem64[stack + frame.col]
                    mem8[a0 + t0] = a1

                    // Maintain voxel_count & occupied min/max bounds
                    if t1 == 0 then
                        if a1 ~= 0 then
                            t0 = mem32[tr + BrickTree.voxel_count]
                            t0 += 1
                            mem32[tr + BrickTree.voxel_count] = t0:32
                        end
                    elseif a1 == 0 then
                        t0 = mem32[tr + BrickTree.voxel_count]
                        t0 -= 1
                        mem32[tr + BrickTree.voxel_count] = t0:32
                    end

                    if a1 ~= 0 then
                        t0 = mem64[tr + BrickTree.min_x]
                        if x <s t0 then
                            mem64[tr + BrickTree.min_x] = x
                        end
                        t0 = mem64[tr + BrickTree.max_x]
                        if x >s t0 then
                            mem64[tr + BrickTree.max_x] = x
                        end

                        t0 = mem64[tr + BrickTree.min_y]
                        if y <s t0 then
                            mem64[tr + BrickTree.min_y] = y
                        end
                        t0 = mem64[tr + BrickTree.max_y]
                        if y >s t0 then
                            mem64[tr + BrickTree.max_y] = y
                        end

                        t0 = mem64[tr + BrickTree.min_z]
                        if z <s t0 then
                            mem64[tr + BrickTree.min_z] = z
                        end
                        t0 = mem64[tr + BrickTree.max_z]
                        if z >s t0 then
                            mem64[tr + BrickTree.max_z] = z
                        end
                    end
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// brick_get_voxel(arg0=*BrickTree, arg1=x_i64, arg2=y_i64, arg3=z_i64) -> ret0=color_u8 (0=empty)
align 4
brick_get_voxel:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tx: i64, ty: i64, tz: i64), align 16
            let tr @ abi.s0, x @ abi.s1, y @ abi.s2, z @ abi.s3
            tr = a0
            x = a1
            y = a2
            z = a3

            a0 = x
            invoke _floor_div32
            mem64[stack + frame.tx] = r0
            a0 = y
            invoke _floor_div32
            mem64[stack + frame.ty] = r0
            a0 = z
            invoke _floor_div32
            mem64[stack + frame.tz] = r0

            a0 = tr
            a1 = mem64[stack + frame.tx]
            a2 = mem64[stack + frame.ty]
            a3 = mem64[stack + frame.tz]
            a4 = 0
            invoke _tile_find_or_alloc
            if r0 == 0 then
                r0 = 0
            else
                t0 = z
                t0 &= 31
                t0 >>= 3
                t0 <<= 4
                t1 = y
                t1 &= 31
                t1 >>= 3
                t1 <<= 2
                t0 |= t1
                t1 = x
                t1 &= 31
                t1 >>= 3
                t0 |= t1
                t0 <<= 4
                t0 += BrickTile.slots
                t0 += r0
                t1 = mem16[t0 + BrickSlot.kind]
                if t1 ~= SLOT_VOXEL then
                    r0 = 0
                else
                    a0 = mem64[t0 + BrickSlot.payload_ptr]
                    if a0 == 0 then
                        r0 = 0
                    else
                        t0 = z
                        t0 &= 7
                        t0 <<= 6
                        t1 = y
                        t1 &= 7
                        t1 <<= 3
                        t0 |= t1
                        t1 = x
                        t1 &= 7
                        t0 |= t1
                        r0 = mem8[a0 + t0]
                    end
                end
            end
        end
        ret
    end

// ---- Sparse IEEE-754 f16 DistanceBrick Read / Write (via std/math_f16.asm!) ----

// brick_set_sdf_f32(arg0=*BrickTree, arg1=x_i64, arg2=y_i64, arg3=z_i64, arg4=f32_bits) -> ret0=REGI_OK / error
align 4
brick_set_sdf_f32:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(f16_v: u64, tx: i64, ty: i64, tz: i64, slot_p: u64), align 16
            let tr @ abi.s0, x @ abi.s1, y @ abi.s2, z @ abi.s3, tile @ abi.s4
            tr = a0
            x = a1
            y = a2
            z = a3

            // Convert f32 -> IEEE-754 binary16 via official std/math_f16.asm!
            a0 = a4
            invoke f16.f32_to_f16_bits
            mem64[stack + frame.f16_v] = r0

            a0 = x
            invoke _floor_div32
            mem64[stack + frame.tx] = r0
            a0 = y
            invoke _floor_div32
            mem64[stack + frame.ty] = r0
            a0 = z
            invoke _floor_div32
            mem64[stack + frame.tz] = r0

            a0 = tr
            a1 = mem64[stack + frame.tx]
            a2 = mem64[stack + frame.ty]
            a3 = mem64[stack + frame.tz]
            a4 = 1
            invoke _tile_find_or_alloc
            if r0 == 0 then
                r0 = abi0.REGI_ERR_OOM
            else
                tile = r0
                t0 = z
                t0 &= 31
                t0 >>= 3
                t0 <<= 4
                t1 = y
                t1 &= 31
                t1 >>= 3
                t1 <<= 2
                t0 |= t1
                t1 = x
                t1 &= 31
                t1 >>= 3
                t0 |= t1
                t0 <<= 4
                t0 += BrickTile.slots
                t0 += tile
                mem64[stack + frame.slot_p] = t0

                a0 = mem64[t0 + BrickSlot.payload_ptr]
                if a0 == 0 then
                    a0 = tr
                    a0 += BrickTree.sbrick_pool
                    invoke slab.alloc
                    if r1 ~= 0 then
                        r0 = abi0.REGI_ERR_OOM
                        a0 = 0
                    else
                        t0 = mem64[stack + frame.slot_p]
                        mem64[t0 + BrickSlot.payload_ptr] = r0
                        t1 = SLOT_SDF
                        mem16[t0 + BrickSlot.kind] = t1
                        t1 = mem32[tile + BrickTile.active_slots]
                        t1 += 1
                        mem32[tile + BrickTile.active_slots] = t1:32
                        a0 := r0
                    end
                else
                    t1 = mem16[t0 + BrickSlot.kind]
                    if t1 ~= SLOT_SDF then
                        r0 = abi0.REGI_ERR_INVAL
                        a0 = 0
                    end
                end

                if a0 ~= 0 then
                    t0 = z
                    t0 &= 7
                    t0 <<= 6
                    t1 = y
                    t1 &= 7
                    t1 <<= 3
                    t0 |= t1
                    t1 = x
                    t1 &= 7
                    t0 |= t1
                    t0 <<= 1                // u16 stride
                    t1 = mem64[stack + frame.f16_v]
                    mem16[a0 + t0] = t1
                    r0 = abi0.REGI_OK
                end
            end
        end
        ret
    end

// brick_get_sdf_f32(arg0=*BrickTree, arg1=x_i64, arg2=y_i64, arg3=z_i64) -> (ret0=f32_bits, ret1=found 1|0)
align 4
brick_get_sdf_f32:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0, r1 @ abi.ret1
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(tx: i64, ty: i64, tz: i64), align 16
            let tr @ abi.s0, x @ abi.s1, y @ abi.s2, z @ abi.s3
            tr = a0
            x = a1
            y = a2
            z = a3

            a0 = x
            invoke _floor_div32
            mem64[stack + frame.tx] = r0
            a0 = y
            invoke _floor_div32
            mem64[stack + frame.ty] = r0
            a0 = z
            invoke _floor_div32
            mem64[stack + frame.tz] = r0

            a0 = tr
            a1 = mem64[stack + frame.tx]
            a2 = mem64[stack + frame.ty]
            a3 = mem64[stack + frame.tz]
            a4 = 0
            invoke _tile_find_or_alloc
            if r0 == 0 then
                r0 = 0
                r1 = 0
            else
                t0 = z
                t0 &= 31
                t0 >>= 3
                t0 <<= 4
                t1 = y
                t1 &= 31
                t1 >>= 3
                t1 <<= 2
                t0 |= t1
                t1 = x
                t1 &= 31
                t1 >>= 3
                t0 |= t1
                t0 <<= 4
                t0 += BrickTile.slots
                t0 += r0
                t1 = mem16[t0 + BrickSlot.kind]
                if t1 ~= SLOT_SDF then
                    r0 = 0
                    r1 = 0
                else
                    a0 = mem64[t0 + BrickSlot.payload_ptr]
                    if a0 == 0 then
                        r0 = 0
                        r1 = 0
                    else
                        t0 = z
                        t0 &= 7
                        t0 <<= 6
                        t1 = y
                        t1 &= 7
                        t1 <<= 3
                        t0 |= t1
                        t1 = x
                        t1 &= 7
                        t0 |= t1
                        t0 <<= 1
                        a0 = mem16[a0 + t0]
                        invoke f16.f16_to_f32_bits
                        r1 = 1
                    end
                end
            end
        end
        ret
    end

// ---- Voxel BrickTree -> Watertight Exposed-Face-Culled EditMesh ----

// brick_voxels_to_mesh(arg0=*BrickTree, arg1=*EditMesh out_mesh) -> ret0=REGI_OK / error
// Sparse 2-pass tile/slot traversal + open-addressed corner hash table: zero dense vgrid OOM,
// exact capacity allocation (vert_cap=4*F, tri_cap=2*F), and guaranteed WT=ok, NM=0, B=0!
align 4
brick_voxels_to_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(pass: u64, exposed: u64, b_idx: u64, tile: u64, s_idx: u64, tx0: i64, ty0: i64, tz0: i64, bx: i64, by: i64, bz: i64, payload: u64, v_idx: u64, ix: i64, iy: i64, iz: i64, dir: u64, ht_ptr: u64, ht_bytes: u64, ht_mask: u64, c0: u64, c1: u64, c2: u64, c3: u64, vx: i64, vy: i64, vz: i64, wx: u64, wy: u64, wz: u64, k_i: u64, ent_p: u64, err: u64), align 16
            let tr @ abi.s0, mp @ abi.s1, gx @ abi.s2, gy @ abi.s3, gz @ abi.s4
            tr = a0
            mp = a1

            t0 = 0
            mem64[stack + frame.ht_ptr] = t0
            mem64[stack + frame.ht_bytes] = t0
            mem64[stack + frame.exposed] = t0
            mem64[stack + frame.err] = t0

            t0 = mem32[tr + BrickTree.voxel_count]
            if t0 == 0 then
                a0 = mp
                a1 = 16
                a2 = 16
                invoke em.mesh_init
            else
                t0 = 0
                mem64[stack + frame.pass] = t0
                while t0 <u 2 do
                    if t0 == 1 then
                        t1 = mem64[stack + frame.exposed]
                        if t1 == 0 then
                            a0 = mp
                            a1 = 16
                            a2 = 16
                            invoke em.mesh_init
                            mem64[stack + frame.err] = r0
                            break
                        end

                        // Allocate exact EditMesh capacity: vert_cap = 4 * exposed, tri_cap = 2 * exposed
                        a0 = mp
                        a1 = t1
                        a1 <<= 2
                        a2 = t1
                        a2 <<= 1
                        invoke em.mesh_init
                        if r0 ~= 0 then
                            mem64[stack + frame.err] = r0
                            break
                        end

                        // Allocate open-addressed corner hash table: ht_cap = next pow2 >= max(64, exposed * 4)
                        t1 = mem64[stack + frame.exposed]
                        t1 <<= 2
                        a0 = 64
                        while a0 <u t1 do
                            a0 <<= 1
                        end
                        a1 = a0
                        a1 -= 1
                        mem64[stack + frame.ht_mask] = a1

                        a0 <<= 5                // 32 B per entry (cx, cy, cz, vid, used)
                        a0 += 4095
                        movi @t1, 0xFFFFFFFFFFFFF000
                        a0 &= t1
                        mem64[stack + frame.ht_bytes] = a0
                        a1 = sys.PROT_READ | sys.PROT_WRITE
                        invoke linux.mmap_anon
                        if r0 <s 0 then
                            a0 = mp
                            invoke em.mesh_free
                            movi @t0, abi0.REGI_ERR_OOM
                            mem64[stack + frame.err] = t0
                            break
                        end
                        mem64[stack + frame.ht_ptr] = r0
                    end

                    // Iterate directly over hash buckets -> BrickTiles -> active SLOT_VOXEL BrickSlots
                    t0 = 0
                    mem64[stack + frame.b_idx] = t0
                    while t0 <u BRICK_HASH_CAP do
                        t1 = t0
                        t1 <<= 3
                        a0 = mem64[tr + BrickTree.buckets]
                        a0 = mem64[a0 + t1]
                        mem64[stack + frame.tile] = a0
                        while a0 ~= 0 do
                            // Sign-extend tile.(tx, ty, tz) and scale by 32
                            t0 = mem32[a0 + BrickTile.tx]
                            movi @t1, 0x80000000
                            if t0 >=u t1 then
                                movi @t1, 0xFFFFFFFF00000000
                                t0 |= t1
                            end
                            t0 <<= 5
                            mem64[stack + frame.tx0] = t0

                            t0 = mem32[a0 + BrickTile.ty]
                            movi @t1, 0x80000000
                            if t0 >=u t1 then
                                movi @t1, 0xFFFFFFFF00000000
                                t0 |= t1
                            end
                            t0 <<= 5
                            mem64[stack + frame.ty0] = t0

                            t0 = mem32[a0 + BrickTile.tz]
                            movi @t1, 0x80000000
                            if t0 >=u t1 then
                                movi @t1, 0xFFFFFFFF00000000
                                t0 |= t1
                            end
                            t0 <<= 5
                            mem64[stack + frame.tz0] = t0

                            t0 = 0
                            mem64[stack + frame.s_idx] = t0
                            while t0 <u 64 do
                                a0 = mem64[stack + frame.tile]
                                t1 = t0
                                t1 <<= 4
                                t1 += BrickTile.slots
                                a0 += t1
                                a1 = mem16[a0 + BrickSlot.kind]
                                if a1 == SLOT_VOXEL then
                                    a1 = mem64[a0 + BrickSlot.payload_ptr]
                                    if a1 ~= 0 then
                                        mem64[stack + frame.payload] = a1

                                        // Compute brick world origin (bx, by, bz)
                                        a2 = t0
                                        a2 &= 3
                                        a2 <<= 3
                                        a3 = mem64[stack + frame.tx0]
                                        a3 += a2
                                        mem64[stack + frame.bx] = a3

                                        a2 = t0
                                        a2 >>= 2
                                        a2 &= 3
                                        a2 <<= 3
                                        a3 = mem64[stack + frame.ty0]
                                        a3 += a2
                                        mem64[stack + frame.by] = a3

                                        a2 = t0
                                        a2 >>= 4
                                        a2 &= 3
                                        a2 <<= 3
                                        a3 = mem64[stack + frame.tz0]
                                        a3 += a2
                                        mem64[stack + frame.bz] = a3

                                        t0 = 0
                                        mem64[stack + frame.v_idx] = t0
                                        while t0 <u 512 do
                                            a0 = mem64[stack + frame.payload]
                                            a1 = mem8[a0 + t0]
                                            if a1 ~= 0 then
                                                gx = t0
                                                gx &= 7                 // lx
                                                gy = t0
                                                gy >>= 3
                                                gy &= 7                 // ly
                                                gz = t0
                                                gz >>= 6                // lz

                                                a2 = mem64[stack + frame.bx]
                                                a2 += gx
                                                mem64[stack + frame.ix] = a2
                                                a2 = mem64[stack + frame.by]
                                                a2 += gy
                                                mem64[stack + frame.iy] = a2
                                                a2 = mem64[stack + frame.bz]
                                                a2 += gz
                                                mem64[stack + frame.iz] = a2

                                                // Check 6 faces: 0=+X, 1=-X, 2=+Y, 3=-Y, 4=+Z, 5=-Z
                                                t0 = 0
                                                mem64[stack + frame.dir] = t0
                                                while t0 <u 6 do
                                                    a0 = mem64[stack + frame.payload]
                                                    a4 = mem64[stack + frame.v_idx]
                                                    match t0
                                                    when 0 then
                                                        if gx <u 7 then
                                                            a4 += 1
                                                            r0 = mem8[a0 + a4]
                                                        else
                                                            a0 = tr
                                                            a1 = mem64[stack + frame.ix]
                                                            a1 += 1
                                                            a2 = mem64[stack + frame.iy]
                                                            a3 = mem64[stack + frame.iz]
                                                            invoke brick_get_voxel
                                                        end
                                                    when 1 then
                                                        if gx >u 0 then
                                                            a4 -= 1
                                                            r0 = mem8[a0 + a4]
                                                        else
                                                            a0 = tr
                                                            a1 = mem64[stack + frame.ix]
                                                            a1 -= 1
                                                            a2 = mem64[stack + frame.iy]
                                                            a3 = mem64[stack + frame.iz]
                                                            invoke brick_get_voxel
                                                        end
                                                    when 2 then
                                                        if gy <u 7 then
                                                            a4 += 8
                                                            r0 = mem8[a0 + a4]
                                                        else
                                                            a0 = tr
                                                            a1 = mem64[stack + frame.ix]
                                                            a2 = mem64[stack + frame.iy]
                                                            a2 += 1
                                                            a3 = mem64[stack + frame.iz]
                                                            invoke brick_get_voxel
                                                        end
                                                    when 3 then
                                                        if gy >u 0 then
                                                            a4 -= 8
                                                            r0 = mem8[a0 + a4]
                                                        else
                                                            a0 = tr
                                                            a1 = mem64[stack + frame.ix]
                                                            a2 = mem64[stack + frame.iy]
                                                            a2 -= 1
                                                            a3 = mem64[stack + frame.iz]
                                                            invoke brick_get_voxel
                                                        end
                                                    when 4 then
                                                        if gz <u 7 then
                                                            a4 += 64
                                                            r0 = mem8[a0 + a4]
                                                        else
                                                            a0 = tr
                                                            a1 = mem64[stack + frame.ix]
                                                            a2 = mem64[stack + frame.iy]
                                                            a3 = mem64[stack + frame.iz]
                                                            a3 += 1
                                                            invoke brick_get_voxel
                                                        end
                                                    else
                                                        if gz >u 0 then
                                                            a4 -= 64
                                                            r0 = mem8[a0 + a4]
                                                        else
                                                            a0 = tr
                                                            a1 = mem64[stack + frame.ix]
                                                            a2 = mem64[stack + frame.iy]
                                                            a3 = mem64[stack + frame.iz]
                                                            a3 -= 1
                                                            invoke brick_get_voxel
                                                        end
                                                    end

                                                    if r0 == 0 then
                                                        t1 = mem64[stack + frame.pass]
                                                        if t1 == 0 then
                                                            a0 = mem64[stack + frame.exposed]
                                                            a0 += 1
                                                            mem64[stack + frame.exposed] = a0
                                                        else
                                                            // Emit 4 shared corners via corner hash table (outward CCW!)
                                                            t1 = 0
                                                            while t1 <u 4 do
                                                                a0 = mem64[stack + frame.ix]
                                                                mem64[stack + frame.vx] = a0
                                                                a0 = mem64[stack + frame.iy]
                                                                mem64[stack + frame.vy] = a0
                                                                a0 = mem64[stack + frame.iz]
                                                                mem64[stack + frame.vz] = a0
                                                                t0 = mem64[stack + frame.dir]
                                                                match t0
                                                                when 0 then
                                                                    // +X: (1,0,0), (1,1,0), (1,1,1), (1,0,1)
                                                                    a0 = mem64[stack + frame.vx]
                                                                    a0 += 1
                                                                    mem64[stack + frame.vx] = a0
                                                                    match t1
                                                                    when 1 then
                                                                        a0 = mem64[stack + frame.vy]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vy] = a0
                                                                    when 2 then
                                                                        a0 = mem64[stack + frame.vy]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vy] = a0
                                                                        a0 = mem64[stack + frame.vz]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vz] = a0
                                                                    when 3 then
                                                                        a0 = mem64[stack + frame.vz]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vz] = a0
                                                                    end
                                                                when 1 then
                                                                    // -X: (0,0,0), (0,0,1), (0,1,1), (0,1,0)
                                                                    match t1
                                                                    when 1 then
                                                                        a0 = mem64[stack + frame.vz]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vz] = a0
                                                                    when 2 then
                                                                        a0 = mem64[stack + frame.vy]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vy] = a0
                                                                        a0 = mem64[stack + frame.vz]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vz] = a0
                                                                    when 3 then
                                                                        a0 = mem64[stack + frame.vy]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vy] = a0
                                                                    end
                                                                when 2 then
                                                                    // +Y: (0,1,0), (0,1,1), (1,1,1), (1,1,0)
                                                                    a0 = mem64[stack + frame.vy]
                                                                    a0 += 1
                                                                    mem64[stack + frame.vy] = a0
                                                                    match t1
                                                                    when 1 then
                                                                        a0 = mem64[stack + frame.vz]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vz] = a0
                                                                    when 2 then
                                                                        a0 = mem64[stack + frame.vx]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vx] = a0
                                                                        a0 = mem64[stack + frame.vz]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vz] = a0
                                                                    when 3 then
                                                                        a0 = mem64[stack + frame.vx]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vx] = a0
                                                                    end
                                                                when 3 then
                                                                    // -Y: (0,0,0), (1,0,0), (1,0,1), (0,0,1)
                                                                    match t1
                                                                    when 1 then
                                                                        a0 = mem64[stack + frame.vx]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vx] = a0
                                                                    when 2 then
                                                                        a0 = mem64[stack + frame.vx]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vx] = a0
                                                                        a0 = mem64[stack + frame.vz]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vz] = a0
                                                                    when 3 then
                                                                        a0 = mem64[stack + frame.vz]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vz] = a0
                                                                    end
                                                                when 4 then
                                                                    // +Z: (0,0,1), (1,0,1), (1,1,1), (0,1,1)
                                                                    a0 = mem64[stack + frame.vz]
                                                                    a0 += 1
                                                                    mem64[stack + frame.vz] = a0
                                                                    match t1
                                                                    when 1 then
                                                                        a0 = mem64[stack + frame.vx]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vx] = a0
                                                                    when 2 then
                                                                        a0 = mem64[stack + frame.vx]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vx] = a0
                                                                        a0 = mem64[stack + frame.vy]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vy] = a0
                                                                    when 3 then
                                                                        a0 = mem64[stack + frame.vy]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vy] = a0
                                                                    end
                                                                else
                                                                    // -Z: (0,0,0), (0,1,0), (1,1,0), (1,0,0)
                                                                    match t1
                                                                    when 1 then
                                                                        a0 = mem64[stack + frame.vy]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vy] = a0
                                                                    when 2 then
                                                                        a0 = mem64[stack + frame.vx]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vx] = a0
                                                                        a0 = mem64[stack + frame.vy]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vy] = a0
                                                                    when 3 then
                                                                        a0 = mem64[stack + frame.vx]
                                                                        a0 += 1
                                                                        mem64[stack + frame.vx] = a0
                                                                    end
                                                                end

                                                                mem64[stack + frame.k_i] = t1

                                                                // Hash (vx, vy, vz) -> open-addressed corner table
                                                                a0 = mem64[stack + frame.vx]
                                                                movi @t0, 73856093
                                                                a0 *= t0
                                                                a1 = mem64[stack + frame.vy]
                                                                movi @t0, 19349663
                                                                a1 *= t0
                                                                a0 ^= a1
                                                                a1 = mem64[stack + frame.vz]
                                                                movi @t0, 83492791
                                                                a1 *= t0
                                                                a0 ^= a1
                                                                a3 = mem64[stack + frame.ht_mask]
                                                                a0 &= a3
                                                                a4 = mem64[stack + frame.ht_ptr]

                                                                // Probe until empty (used==0) or exact (vx, vy, vz) match
                                                                t0 = a0
                                                                t0 <<= 5
                                                                a1 = a4
                                                                a1 += t0
                                                                t1 = mem32[a1 + 28]
                                                                while t1 ~= 0 do
                                                                    a2 = mem64[a1 + 0]
                                                                    t0 = mem64[stack + frame.vx]
                                                                    if a2 == t0 then
                                                                        a2 = mem64[a1 + 8]
                                                                        t0 = mem64[stack + frame.vy]
                                                                        if a2 == t0 then
                                                                            a2 = mem64[a1 + 16]
                                                                            t0 = mem64[stack + frame.vz]
                                                                            if a2 == t0 then
                                                                                break
                                                                            end
                                                                        end
                                                                    end
                                                                    a0 += 1
                                                                    a0 &= a3
                                                                    t0 = a0
                                                                    t0 <<= 5
                                                                    a1 = a4
                                                                    a1 += t0
                                                                    t1 = mem32[a1 + 28]
                                                                end

                                                                if t1 ~= 0 then
                                                                    a2 = mem32[a1 + 24]
                                                                else
                                                                    mem64[stack + frame.ent_p] = a1

                                                                    a0 = mem64[stack + frame.vx]
                                                                    invoke fm.i64_to_f64
                                                                    a0 := r0
                                                                    a1 = mem64[tr + BrickTree.voxel_size]
                                                                    invoke fm.f64_mul
                                                                    mem64[stack + frame.wx] = r0

                                                                    a0 = mem64[stack + frame.vy]
                                                                    invoke fm.i64_to_f64
                                                                    a0 := r0
                                                                    a1 = mem64[tr + BrickTree.voxel_size]
                                                                    invoke fm.f64_mul
                                                                    mem64[stack + frame.wy] = r0

                                                                    a0 = mem64[stack + frame.vz]
                                                                    invoke fm.i64_to_f64
                                                                    a0 := r0
                                                                    a1 = mem64[tr + BrickTree.voxel_size]
                                                                    invoke fm.f64_mul
                                                                    mem64[stack + frame.wz] = r0

                                                                    a0 = mp
                                                                    a1 = mem64[stack + frame.wx]
                                                                    a2 = mem64[stack + frame.wy]
                                                                    a3 = mem64[stack + frame.wz]
                                                                    invoke em.mesh_add_vert
                                                                    a2 = r0

                                                                    a1 = mem64[stack + frame.ent_p]
                                                                    t0 = mem64[stack + frame.vx]
                                                                    mem64[a1 + 0] = t0
                                                                    t0 = mem64[stack + frame.vy]
                                                                    mem64[a1 + 8] = t0
                                                                    t0 = mem64[stack + frame.vz]
                                                                    mem64[a1 + 16] = t0
                                                                    mem32[a1 + 24] = a2:32
                                                                    t0 = 1
                                                                    mem32[a1 + 28] = t0:32
                                                                end

                                                                t1 = mem64[stack + frame.k_i]
                                                                match t1
                                                                when 0 then
                                                                    mem64[stack + frame.c0] = a2
                                                                when 1 then
                                                                    mem64[stack + frame.c1] = a2
                                                                when 2 then
                                                                    mem64[stack + frame.c2] = a2
                                                                else
                                                                    mem64[stack + frame.c3] = a2
                                                                end
                                                                t1 += 1
                                                            end

                                                            a0 = mp
                                                            a1 = mem64[stack + frame.c0]
                                                            a2 = mem64[stack + frame.c1]
                                                            a3 = mem64[stack + frame.c2]
                                                            a4 = mem64[stack + frame.c3]
                                                            a5 = abi0.TAG_SIDE
                                                            invoke em.mesh_add_quad
                                                        end
                                                    end

                                                    t0 = mem64[stack + frame.dir]
                                                    t0 += 1
                                                    mem64[stack + frame.dir] = t0
                                                end
                                            end

                                            t0 = mem64[stack + frame.v_idx]
                                            t0 += 1
                                            mem64[stack + frame.v_idx] = t0
                                        end
                                    end
                                end

                                t0 = mem64[stack + frame.s_idx]
                                t0 += 1
                                mem64[stack + frame.s_idx] = t0
                            end

                            a0 = mem64[stack + frame.tile]
                            a0 = mem64[a0 + BrickTile.next_tile]
                            mem64[stack + frame.tile] = a0
                        end

                        t0 = mem64[stack + frame.b_idx]
                        t0 += 1
                        mem64[stack + frame.b_idx] = t0
                    end

                    t0 = mem64[stack + frame.pass]
                    t0 += 1
                    mem64[stack + frame.pass] = t0
                end

                // Release corner hash table if allocated
                a0 = mem64[stack + frame.ht_ptr]
                if a0 ~= 0 then
                    a1 = mem64[stack + frame.ht_bytes]
                    invoke linux.munmap
                end
                r0 = mem64[stack + frame.err]
            end
        end
        ret
    end

// ---- Closed EditMesh -> Sparse Voxel BrickTree (Exact 2D XY Projection + Z-Ray Parity!) ----

// brick_voxelize_mesh(arg0=*EditMesh, arg1=*BrickTree, arg2=max_dim_u64, arg3=color_u8) -> ret0=REGI_OK / error
// Voxelizes any closed EditMesh into BrickTree using 2D triangle-AABB-clipped XY barycentrics + O(1) Z-parity suffix-XOR!
align 4
brick_voxelize_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], vsz: u64, inv_vsz: u64, nx: u64, ny: u64, nz: u64, par_ptr: u64, par_bytes: u64, ix: u64, iy: u64, iz: u64, px: u64, py: u64, ti: u64, tx0: i64, tx1: i64, ty0: i64, ty1: i64, x0: u64, y0: u64, z0: u64, x1: u64, y1: u64, z1: u64, x2: u64, y2: u64, z2: u64, dy12: u64, dx21: u64, dy20: u64, dx02: u64, inv_det: u64, u_b: u64, v_b: u64, w_b: u64, z_hit: u64, acc: u64), align 16
            let mp @ abi.s0, tr @ abi.s1, mdim @ abi.s2, col @ abi.s3, k @ abi.s4
            mp = a0
            tr = a1
            mdim = a2
            col = a3
            if mdim <u 4 then
                mdim = 16
            end

            a0 = mp
            addr_stack @a1, frame.inv
            invoke em.mesh_compute_aabb

            t0 = mem32[mp + abi0.EditMesh.vert_count]
            if t0 == 0 then
                r0 = abi0.REGI_ERR_INVAL
            else
                // voxel_size = max(ext_x, ext_y, ext_z) / mdim
                addr_stack @k, frame.inv
                a0 = mem64[k + abi0.MeshInvariants.bbox_max_x]
                a1 = mem64[k + abi0.MeshInvariants.bbox_min_x]
                invoke fm.f64_sub
                mem64[stack + frame.x0] = r0
                a0 = mem64[k + abi0.MeshInvariants.bbox_max_y]
                a1 = mem64[k + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_sub
                mem64[stack + frame.y0] = r0
                a0 = mem64[k + abi0.MeshInvariants.bbox_max_z]
                a1 = mem64[k + abi0.MeshInvariants.bbox_min_z]
                invoke fm.f64_sub
                mem64[stack + frame.z0] = r0

                a0 = mem64[stack + frame.x0]
                a1 = mem64[stack + frame.y0]
                invoke fm.f64_max
                a0 := r0
                a1 = mem64[stack + frame.z0]
                invoke fm.f64_max
                mem64[stack + frame.vsz] = r0

                // Guard zero-extent (max_ext <= 0.0 -> REGI_ERR_INVAL)
                a0 := r0
                a1 = 0
                invoke fm.f64_cmp_le
                if r0 ~= 0 then
                    r0 = abi0.REGI_ERR_INVAL
                else
                    a0 = mdim
                    invoke fm.i64_to_f64
                    a1 = r0
                    a0 = mem64[stack + frame.vsz]
                    invoke fm.f64_div
                    mem64[stack + frame.vsz] = r0
                    mem64[tr + BrickTree.voxel_size] = r0

                    // inv_vsz = 1.0 / vsz
                    a1 = r0
                    movi @a0, fm.F64_ONE
                    invoke fm.f64_div
                    mem64[stack + frame.inv_vsz] = r0

                    // Compute grid counts nx, ny, nz = trunc(ext / vsz + 0.5) clamped to >= 1
                    a0 = mem64[stack + frame.x0]
                    a1 = mem64[stack + frame.inv_vsz]
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, fm.F64_HALF
                    invoke fm.f64_add
                    a0 := r0
                    invoke fm.f64_to_i64_trunc
                    if r0 <s 1 then
                        r0 = 1
                    end
                    mem64[stack + frame.nx] = r0

                    a0 = mem64[stack + frame.y0]
                    a1 = mem64[stack + frame.inv_vsz]
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, fm.F64_HALF
                    invoke fm.f64_add
                    a0 := r0
                    invoke fm.f64_to_i64_trunc
                    if r0 <s 1 then
                        r0 = 1
                    end
                    mem64[stack + frame.ny] = r0

                    a0 = mem64[stack + frame.z0]
                    a1 = mem64[stack + frame.inv_vsz]
                    invoke fm.f64_mul
                    a0 := r0
                    movi @a1, fm.F64_HALF
                    invoke fm.f64_add
                    a0 := r0
                    invoke fm.f64_to_i64_trunc
                    if r0 <s 1 then
                        r0 = 1
                    end
                    mem64[stack + frame.nz] = r0

                    // Allocate zero-initialized u8[nx * ny * nz] Z-parity suffix-XOR grid
                    t0 = mem64[stack + frame.nx]
                    t1 = mem64[stack + frame.ny]
                    t0 *= t1
                    t1 = mem64[stack + frame.nz]
                    t0 *= t1
                    t0 += 4095
                    movi @t1, 0xFFFFFFFFFFFFF000
                    t0 &= t1
                    if t0 == 0 then
                        t0 = 4096
                    end
                    mem64[stack + frame.par_bytes] = t0
                    a0 = t0
                    a1 = sys.PROT_READ | sys.PROT_WRITE
                    invoke linux.mmap_anon
                    if r0 <s 0 then
                        r0 = abi0.REGI_ERR_OOM
                    else
                        mem64[stack + frame.par_ptr] = r0

                        // Pass 1: Triangle-outer loop with 2D XY AABB clipping & hoisted barycentrics!
                        t0 = 0
                        mem64[stack + frame.ti] = t0
                        t1 = mem32[mp + abi0.EditMesh.tri_count]
                        while t0 <u t1 do
                            t1 = t0
                            t1 <<= 2
                            a0 = mem64[mp + abi0.EditMesh.tris_i0]
                            k = mem32[a0 + t1]
                            k <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_x]
                            a1 = mem64[a0 + k]
                            mem64[stack + frame.x0] = a1
                            a0 = mem64[mp + abi0.EditMesh.verts_y]
                            a1 = mem64[a0 + k]
                            mem64[stack + frame.y0] = a1
                            a0 = mem64[mp + abi0.EditMesh.verts_z]
                            a1 = mem64[a0 + k]
                            mem64[stack + frame.z0] = a1

                            a0 = mem64[mp + abi0.EditMesh.tris_i1]
                            k = mem32[a0 + t1]
                            k <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_x]
                            a1 = mem64[a0 + k]
                            mem64[stack + frame.x1] = a1
                            a0 = mem64[mp + abi0.EditMesh.verts_y]
                            a1 = mem64[a0 + k]
                            mem64[stack + frame.y1] = a1
                            a0 = mem64[mp + abi0.EditMesh.verts_z]
                            a1 = mem64[a0 + k]
                            mem64[stack + frame.z1] = a1

                            a0 = mem64[mp + abi0.EditMesh.tris_i2]
                            k = mem32[a0 + t1]
                            k <<= 3
                            a0 = mem64[mp + abi0.EditMesh.verts_x]
                            a1 = mem64[a0 + k]
                            mem64[stack + frame.x2] = a1
                            a0 = mem64[mp + abi0.EditMesh.verts_y]
                            a1 = mem64[a0 + k]
                            mem64[stack + frame.y2] = a1
                            a0 = mem64[mp + abi0.EditMesh.verts_z]
                            a1 = mem64[a0 + k]
                            mem64[stack + frame.z2] = a1

                            // Precompute 2D XY edge deltas and det ONCE per triangle
                            a0 = mem64[stack + frame.y1]
                            a1 = mem64[stack + frame.y2]
                            invoke fm.f64_sub
                            mem64[stack + frame.dy12] = r0

                            a0 = mem64[stack + frame.x0]
                            a1 = mem64[stack + frame.x2]
                            invoke fm.f64_sub
                            mem64[stack + frame.dx02] = r0

                            a0 := r0
                            a1 = mem64[stack + frame.dy12]
                            invoke fm.f64_mul
                            mem64[stack + frame.inv_det] = r0

                            a0 = mem64[stack + frame.x2]
                            a1 = mem64[stack + frame.x1]
                            invoke fm.f64_sub
                            mem64[stack + frame.dx21] = r0

                            a0 = mem64[stack + frame.y0]
                            a1 = mem64[stack + frame.y2]
                            invoke fm.f64_sub
                            a0 := r0
                            a1 = mem64[stack + frame.dx21]
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[stack + frame.inv_det]
                            invoke fm.f64_add
                            mem64[stack + frame.inv_det] = r0

                            a0 := r0
                            invoke fm.f64_abs
                            a0 := r0
                            movi @a1, fm.F64_EPS
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                // inv_det = 1.0 / det; dy20 = y2 - y0
                                a1 = mem64[stack + frame.inv_det]
                                movi @a0, fm.F64_ONE
                                invoke fm.f64_div
                                mem64[stack + frame.inv_det] = r0

                                a0 = mem64[stack + frame.y2]
                                a1 = mem64[stack + frame.y0]
                                invoke fm.f64_sub
                                mem64[stack + frame.dy20] = r0

                                // Compute 2D triangle AABB [tx0..tx1] x [ty0..ty1] clamped to [0..nx-1] x [0..ny-1]
                                a0 = mem64[stack + frame.x0]
                                a1 = mem64[stack + frame.x1]
                                invoke fm.f64_min
                                a0 := r0
                                a1 = mem64[stack + frame.x2]
                                invoke fm.f64_min
                                a0 := r0
                                addr_stack @a1, frame.inv
                                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_x]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.inv_vsz]
                                invoke fm.f64_mul
                                a0 := r0
                                invoke fm.f64_floor
                                a0 := r0
                                invoke fm.f64_to_i64_trunc
                                r0 -= 1
                                if r0 <s 0 then
                                    r0 = 0
                                end
                                mem64[stack + frame.tx0] = r0

                                a0 = mem64[stack + frame.x0]
                                a1 = mem64[stack + frame.x1]
                                invoke fm.f64_max
                                a0 := r0
                                a1 = mem64[stack + frame.x2]
                                invoke fm.f64_max
                                a0 := r0
                                addr_stack @a1, frame.inv
                                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_x]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.inv_vsz]
                                invoke fm.f64_mul
                                a0 := r0
                                invoke fm.f64_floor
                                a0 := r0
                                invoke fm.f64_to_i64_trunc
                                r0 += 1
                                t0 = mem64[stack + frame.nx]
                                t0 -= 1
                                if r0 >s t0 then
                                    r0 = t0
                                end
                                mem64[stack + frame.tx1] = r0

                                a0 = mem64[stack + frame.y0]
                                a1 = mem64[stack + frame.y1]
                                invoke fm.f64_min
                                a0 := r0
                                a1 = mem64[stack + frame.y2]
                                invoke fm.f64_min
                                a0 := r0
                                addr_stack @a1, frame.inv
                                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_y]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.inv_vsz]
                                invoke fm.f64_mul
                                a0 := r0
                                invoke fm.f64_floor
                                a0 := r0
                                invoke fm.f64_to_i64_trunc
                                r0 -= 1
                                if r0 <s 0 then
                                    r0 = 0
                                end
                                mem64[stack + frame.ty0] = r0

                                a0 = mem64[stack + frame.y0]
                                a1 = mem64[stack + frame.y1]
                                invoke fm.f64_max
                                a0 := r0
                                a1 = mem64[stack + frame.y2]
                                invoke fm.f64_max
                                a0 := r0
                                addr_stack @a1, frame.inv
                                a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_y]
                                invoke fm.f64_sub
                                a0 := r0
                                a1 = mem64[stack + frame.inv_vsz]
                                invoke fm.f64_mul
                                a0 := r0
                                invoke fm.f64_floor
                                a0 := r0
                                invoke fm.f64_to_i64_trunc
                                r0 += 1
                                t0 = mem64[stack + frame.ny]
                                t0 -= 1
                                if r0 >s t0 then
                                    r0 = t0
                                end
                                mem64[stack + frame.ty1] = r0

                                // Iterate ONLY over 2D triangle AABB [ty0..ty1] x [tx0..tx1]!
                                t0 = mem64[stack + frame.ty0]
                                mem64[stack + frame.iy] = t0
                                t1 = mem64[stack + frame.ty1]
                                while t0 <=s t1 do
                                    // py = min_y + (iy + 0.50037) * vsz
                                    a0 = t0
                                    invoke fm.i64_to_f64
                                    a0 := r0
                                    movi @a1, 0x3FE0030801C3B88C    // 0.50037
                                    invoke fm.f64_add
                                    a0 := r0
                                    a1 = mem64[stack + frame.vsz]
                                    invoke fm.f64_mul
                                    a1 = r0
                                    addr_stack @a0, frame.inv
                                    a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
                                    invoke fm.f64_add
                                    mem64[stack + frame.py] = r0

                                    t0 = mem64[stack + frame.tx0]
                                    mem64[stack + frame.ix] = t0
                                    t1 = mem64[stack + frame.tx1]
                                    while t0 <=s t1 do
                                        // px = min_x + (ix + 0.50019) * vsz
                                        a0 = t0
                                        invoke fm.i64_to_f64
                                        a0 := r0
                                        movi @a1, 0x3FE0018E75792E32 // 0.50019
                                        invoke fm.f64_add
                                        a0 := r0
                                        a1 = mem64[stack + frame.vsz]
                                        invoke fm.f64_mul
                                        a1 = r0
                                        addr_stack @a0, frame.inv
                                        a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
                                        invoke fm.f64_add
                                        mem64[stack + frame.px] = r0

                                        // u = ((y1-y2)*(px-x2) + (x2-x1)*(py-y2)) * inv_det
                                        a0 := r0
                                        a1 = mem64[stack + frame.x2]
                                        invoke fm.f64_sub
                                        a0 := r0
                                        a1 = mem64[stack + frame.dy12]
                                        invoke fm.f64_mul
                                        mem64[stack + frame.w_b] = r0

                                        a0 = mem64[stack + frame.py]
                                        a1 = mem64[stack + frame.y2]
                                        invoke fm.f64_sub
                                        a0 := r0
                                        a1 = mem64[stack + frame.dx21]
                                        invoke fm.f64_mul
                                        a1 = r0
                                        a0 = mem64[stack + frame.w_b]
                                        invoke fm.f64_add
                                        a0 := r0
                                        a1 = mem64[stack + frame.inv_det]
                                        invoke fm.f64_mul
                                        mem64[stack + frame.u_b] = r0

                                        a0 := r0
                                        a1 = 0
                                        invoke fm.f64_cmp_lt
                                        if r0 == 0 then
                                            // v = ((y2-y0)*(px-x2) + (x0-x2)*(py-y2)) * inv_det
                                            a0 = mem64[stack + frame.px]
                                            a1 = mem64[stack + frame.x2]
                                            invoke fm.f64_sub
                                            a0 := r0
                                            a1 = mem64[stack + frame.dy20]
                                            invoke fm.f64_mul
                                            mem64[stack + frame.w_b] = r0

                                            a0 = mem64[stack + frame.py]
                                            a1 = mem64[stack + frame.y2]
                                            invoke fm.f64_sub
                                            a0 := r0
                                            a1 = mem64[stack + frame.dx02]
                                            invoke fm.f64_mul
                                            a1 = r0
                                            a0 = mem64[stack + frame.w_b]
                                            invoke fm.f64_add
                                            a0 := r0
                                            a1 = mem64[stack + frame.inv_det]
                                            invoke fm.f64_mul
                                            mem64[stack + frame.v_b] = r0

                                            a0 := r0
                                            a1 = 0
                                            invoke fm.f64_cmp_lt
                                            if r0 == 0 then
                                                // w = 1 - u - v >= 0
                                                a0 = mem64[stack + frame.u_b]
                                                a1 = mem64[stack + frame.v_b]
                                                invoke fm.f64_add
                                                a1 = r0
                                                movi @a0, fm.F64_ONE
                                                invoke fm.f64_sub
                                                mem64[stack + frame.w_b] = r0

                                                a0 := r0
                                                a1 = 0
                                                invoke fm.f64_cmp_lt
                                                if r0 == 0 then
                                                    // z_hit = u*z0 + v*z1 + w*z2
                                                    a0 = mem64[stack + frame.u_b]
                                                    a1 = mem64[stack + frame.z0]
                                                    invoke fm.f64_mul
                                                    mem64[stack + frame.z_hit] = r0
                                                    a0 = mem64[stack + frame.v_b]
                                                    a1 = mem64[stack + frame.z1]
                                                    invoke fm.f64_mul
                                                    a1 = r0
                                                    a0 = mem64[stack + frame.z_hit]
                                                    invoke fm.f64_add
                                                    mem64[stack + frame.z_hit] = r0
                                                    a0 = mem64[stack + frame.w_b]
                                                    a1 = mem64[stack + frame.z2]
                                                    invoke fm.f64_mul
                                                    a1 = r0
                                                    a0 = mem64[stack + frame.z_hit]
                                                    invoke fm.f64_add

                                                    // z_rel = (z_hit - min_z) * inv_vsz - 0.5
                                                    a0 := r0
                                                    addr_stack @a1, frame.inv
                                                    a1 = mem64[a1 + abi0.MeshInvariants.bbox_min_z]
                                                    invoke fm.f64_sub
                                                    a0 := r0
                                                    a1 = mem64[stack + frame.inv_vsz]
                                                    invoke fm.f64_mul
                                                    a0 := r0
                                                    movi @a1, fm.F64_HALF
                                                    invoke fm.f64_sub
                                                    mem64[stack + frame.z_hit] = r0

                                                    a0 := r0
                                                    a1 = 0
                                                    invoke fm.f64_cmp_gt
                                                    if r0 ~= 0 then
                                                        // iz_end = ceil(z_rel) clamped to [1..nz]
                                                        a0 = mem64[stack + frame.z_hit]
                                                        invoke fm.f64_to_i64_trunc
                                                        k = r0
                                                        a0 = k
                                                        invoke fm.i64_to_f64
                                                        a1 = r0
                                                        a0 = mem64[stack + frame.z_hit]
                                                        invoke fm.f64_cmp_gt
                                                        if r0 ~= 0 then
                                                            k += 1
                                                        end
                                                        t0 = mem64[stack + frame.nz]
                                                        if k >u t0 then
                                                            k = t0
                                                        end
                                                        if k >u 0 then
                                                            k -= 1
                                                            a0 = mem64[stack + frame.iy]
                                                            a1 = mem64[stack + frame.nx]
                                                            a0 *= a1
                                                            a1 = mem64[stack + frame.ix]
                                                            a0 += a1
                                                            a1 = mem64[stack + frame.nz]
                                                            a0 *= a1
                                                            a0 += k
                                                            a1 = mem64[stack + frame.par_ptr]
                                                            t0 = mem8[a1 + a0]
                                                            t0 ^= 1
                                                            mem8[a1 + a0] = t0
                                                        end
                                                    end
                                                end
                                            end
                                        end

                                        t0 = mem64[stack + frame.ix]
                                        t0 += 1
                                        mem64[stack + frame.ix] = t0
                                        t1 = mem64[stack + frame.tx1]
                                    end

                                    t0 = mem64[stack + frame.iy]
                                    t0 += 1
                                    mem64[stack + frame.iy] = t0
                                    t1 = mem64[stack + frame.ty1]
                                end
                            end

                            t0 = mem64[stack + frame.ti]
                            t0 += 1
                            mem64[stack + frame.ti] = t0
                            t1 = mem32[mp + abi0.EditMesh.tri_count]
                        end

                        // Pass 2: Suffix-XOR sweep along Z from nz-1 down to 0 -> emit odd-parity voxels!
                        t0 = 0
                        mem64[stack + frame.iy] = t0
                        t1 = mem64[stack + frame.ny]
                        while t0 <u t1 do
                            t0 = 0
                            mem64[stack + frame.ix] = t0
                            t1 = mem64[stack + frame.nx]
                            while t0 <u t1 do
                                a0 = 0
                                mem64[stack + frame.acc] = a0

                                a0 = mem64[stack + frame.iy]
                                a1 = mem64[stack + frame.nx]
                                a0 *= a1
                                a1 = mem64[stack + frame.ix]
                                a0 += a1
                                a1 = mem64[stack + frame.nz]
                                a0 *= a1
                                k = a0                  // base offset for column (ix, iy)

                                t0 = mem64[stack + frame.nz]
                                mem64[stack + frame.iz] = t0
                                while t0 >u 0 do
                                    t0 -= 1
                                    mem64[stack + frame.iz] = t0
                                    a0 = k
                                    a0 += t0
                                    a1 = mem64[stack + frame.par_ptr]
                                    a2 = mem8[a1 + a0]
                                    a3 = mem64[stack + frame.acc]
                                    a3 ^= a2
                                    mem64[stack + frame.acc] = a3
                                    if a3 ~= 0 then
                                        a0 = tr
                                        a1 = mem64[stack + frame.ix]
                                        a2 = mem64[stack + frame.iy]
                                        a3 = mem64[stack + frame.iz]
                                        a4 = col
                                        invoke brick_set_voxel
                                    end
                                    t0 = mem64[stack + frame.iz]
                                end

                                t0 = mem64[stack + frame.ix]
                                t0 += 1
                                mem64[stack + frame.ix] = t0
                                t1 = mem64[stack + frame.nx]
                            end

                            t0 = mem64[stack + frame.iy]
                            t0 += 1
                            mem64[stack + frame.iy] = t0
                            t1 = mem64[stack + frame.ny]
                        end

                        a0 = mem64[stack + frame.par_ptr]
                        a1 = mem64[stack + frame.par_bytes]
                        invoke linux.munmap
                        r0 = abi0.REGI_OK
                    end
                end
            end
        end
        ret
    end

end
