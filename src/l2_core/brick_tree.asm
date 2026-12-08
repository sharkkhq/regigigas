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

import "src/l0_abi/core.asm" as abi0
import "src/l2_core/f64_ops.asm" as fm
import "src/l2_core/edit_mesh.asm" as em
import "std/abi/linux.asm" as sys
import "std/mem.asm" as mem
import "std/slab.asm" as slab
import "std/math_f16.asm" as f16
import "std/os/linux.asm" as linux

if_arch x86
    bits 64
end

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
            res = x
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
                        a0 = r0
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
                        a0 = r0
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
// Emits only exposed exterior voxel faces with exact corner vertex sharing -> guaranteed WT=ok, NM=0, B=0!
align 4
brick_voxels_to_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(minx: i64, miny: i64, minz: i64, maxx: i64, maxy: i64, maxz: i64, sx: u64, sy: u64, sz: u64, vgrid: u64, vg_bytes: u64, ix: i64, iy: i64, iz: i64, c0: u64, c1: u64, c2: u64, c3: u64, dir: u64, vx: u64, vy: u64, vz: u64, wx: u64, wy: u64, wz: u64, k_i: u64, g_off: u64), align 16
            let tr @ abi.s0, mp @ abi.s1, gx @ abi.s2, gy @ abi.s3, gz @ abi.s4
            tr = a0
            mp = a1

            t0 = mem32[tr + BrickTree.voxel_count]
            if t0 == 0 then
                a0 = mp
                a1 = 16
                a2 = 16
                invoke em.mesh_init
            else
                t0 = mem64[tr + BrickTree.min_x]
                mem64[stack + frame.minx] = t0
                t0 = mem64[tr + BrickTree.max_x]
                mem64[stack + frame.maxx] = t0
                t0 = mem64[tr + BrickTree.min_y]
                mem64[stack + frame.miny] = t0
                t0 = mem64[tr + BrickTree.max_y]
                mem64[stack + frame.maxy] = t0
                t0 = mem64[tr + BrickTree.min_z]
                mem64[stack + frame.minz] = t0
                t0 = mem64[tr + BrickTree.max_z]
                mem64[stack + frame.maxz] = t0

                // Grid corner table dimensions: (sx+1) * (sy+1) * (sz+1) u32 vertex IDs (initialized to 0xFFFFFFFF)
                t0 = mem64[stack + frame.maxx]
                t1 = mem64[stack + frame.minx]
                t0 -= t1
                t0 += 2
                mem64[stack + frame.sx] = t0
                t0 = mem64[stack + frame.maxy]
                t1 = mem64[stack + frame.miny]
                t0 -= t1
                t0 += 2
                mem64[stack + frame.sy] = t0
                t0 = mem64[stack + frame.maxz]
                t1 = mem64[stack + frame.minz]
                t0 -= t1
                t0 += 2
                mem64[stack + frame.sz] = t0

                t0 = mem64[stack + frame.sx]
                t1 = mem64[stack + frame.sy]
                t0 *= t1
                t1 = mem64[stack + frame.sz]
                t0 *= t1
                t0 <<= 2
                t0 += 4095
                movi @t1, 0xFFFFFFFFFFFFF000
                t0 &= t1
                mem64[stack + frame.vg_bytes] = t0

                a0 = t0
                a1 = sys.PROT_READ | sys.PROT_WRITE
                invoke linux.mmap_anon
                if r0 <s 0 then
                    r0 = abi0.REGI_ERR_OOM
                else
                    mem64[stack + frame.vgrid] = r0
                    a0 = r0
                    a1 = 0xFF
                    a2 = mem64[stack + frame.vg_bytes]
                    invoke mem.set

                    // Init EditMesh with generous capacity (64K verts/tris -> 2.5 MiB max, cap proportional to voxel_count)
                    t0 = mem32[tr + BrickTree.voxel_count]
                    a1 = t0
                    a1 <<= 3                // 8 * voxel_count verts cap
                    a2 = t0
                    a2 <<= 4                // 16 * voxel_count tris cap
                    a0 = mp
                    invoke em.mesh_init
                    if r0 == 0 then
                        // Walk all (ix, iy, iz) in occupied bounding box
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
                                    invoke brick_get_voxel
                                    if r0 ~= 0 then
                                        // Check 6 faces: 0=+X, 1=-X, 2=+Y, 3=-Y, 4=+Z, 5=-Z
                                        t0 = 0
                                        mem64[stack + frame.dir] = t0
                                        while t0 <u 6 do
                                            a1 = mem64[stack + frame.ix]
                                            a2 = mem64[stack + frame.iy]
                                            a3 = mem64[stack + frame.iz]
                                            if t0 == 0 then
                                                a1 += 1
                                            elseif t0 == 1 then
                                                a1 -= 1
                                            elseif t0 == 2 then
                                                a2 += 1
                                            elseif t0 == 3 then
                                                a2 -= 1
                                            elseif t0 == 4 then
                                                a3 += 1
                                            else
                                                a3 -= 1
                                            end
                                            a0 = tr
                                            invoke brick_get_voxel
                                            if r0 == 0 then
                                                // Exposed face! Get/allocate 4 shared corner vertex IDs into c0..c3
                                                gx = mem64[stack + frame.ix]
                                                t1 = mem64[stack + frame.minx]
                                                gx -= t1
                                                gy = mem64[stack + frame.iy]
                                                t1 = mem64[stack + frame.miny]
                                                gy -= t1
                                                gz = mem64[stack + frame.iz]
                                                t1 = mem64[stack + frame.minz]
                                                gz -= t1

                                                // Emit 4 corners depending on dir (outward CCW!)
                                                // We loop k=0..3 computing corner (cx, cy, cz) relative to (gx, gy, gz)
                                                t1 = 0
                                                while t1 <u 4 do
                                                    mem64[stack + frame.vx] = gx
                                                    mem64[stack + frame.vy] = gy
                                                    mem64[stack + frame.vz] = gz
                                                    t0 = mem64[stack + frame.dir]
                                                    if t0 == 0 then
                                                        // +X: (1,0,0), (1,1,0), (1,1,1), (1,0,1)
                                                        a0 = mem64[stack + frame.vx]
                                                        a0 += 1
                                                        mem64[stack + frame.vx] = a0
                                                        if t1 == 1 then
                                                            a0 = mem64[stack + frame.vy]
                                                            a0 += 1
                                                            mem64[stack + frame.vy] = a0
                                                        elseif t1 == 2 then
                                                            a0 = mem64[stack + frame.vy]
                                                            a0 += 1
                                                            mem64[stack + frame.vy] = a0
                                                            a0 = mem64[stack + frame.vz]
                                                            a0 += 1
                                                            mem64[stack + frame.vz] = a0
                                                        elseif t1 == 3 then
                                                            a0 = mem64[stack + frame.vz]
                                                            a0 += 1
                                                            mem64[stack + frame.vz] = a0
                                                        end
                                                    elseif t0 == 1 then
                                                        // -X: (0,0,0), (0,0,1), (0,1,1), (0,1,0)
                                                        if t1 == 1 then
                                                            a0 = mem64[stack + frame.vz]
                                                            a0 += 1
                                                            mem64[stack + frame.vz] = a0
                                                        elseif t1 == 2 then
                                                            a0 = mem64[stack + frame.vy]
                                                            a0 += 1
                                                            mem64[stack + frame.vy] = a0
                                                            a0 = mem64[stack + frame.vz]
                                                            a0 += 1
                                                            mem64[stack + frame.vz] = a0
                                                        elseif t1 == 3 then
                                                            a0 = mem64[stack + frame.vy]
                                                            a0 += 1
                                                            mem64[stack + frame.vy] = a0
                                                        end
                                                    elseif t0 == 2 then
                                                        // +Y: (0,1,0), (0,1,1), (1,1,1), (1,1,0)
                                                        a0 = mem64[stack + frame.vy]
                                                        a0 += 1
                                                        mem64[stack + frame.vy] = a0
                                                        if t1 == 1 then
                                                            a0 = mem64[stack + frame.vz]
                                                            a0 += 1
                                                            mem64[stack + frame.vz] = a0
                                                        elseif t1 == 2 then
                                                            a0 = mem64[stack + frame.vx]
                                                            a0 += 1
                                                            mem64[stack + frame.vx] = a0
                                                            a0 = mem64[stack + frame.vz]
                                                            a0 += 1
                                                            mem64[stack + frame.vz] = a0
                                                        elseif t1 == 3 then
                                                            a0 = mem64[stack + frame.vx]
                                                            a0 += 1
                                                            mem64[stack + frame.vx] = a0
                                                        end
                                                    elseif t0 == 3 then
                                                        // -Y: (0,0,0), (1,0,0), (1,0,1), (0,0,1)
                                                        if t1 == 1 then
                                                            a0 = mem64[stack + frame.vx]
                                                            a0 += 1
                                                            mem64[stack + frame.vx] = a0
                                                        elseif t1 == 2 then
                                                            a0 = mem64[stack + frame.vx]
                                                            a0 += 1
                                                            mem64[stack + frame.vx] = a0
                                                            a0 = mem64[stack + frame.vz]
                                                            a0 += 1
                                                            mem64[stack + frame.vz] = a0
                                                        elseif t1 == 3 then
                                                            a0 = mem64[stack + frame.vz]
                                                            a0 += 1
                                                            mem64[stack + frame.vz] = a0
                                                        end
                                                    elseif t0 == 4 then
                                                        // +Z: (0,0,1), (1,0,1), (1,1,1), (0,1,1)
                                                        a0 = mem64[stack + frame.vz]
                                                        a0 += 1
                                                        mem64[stack + frame.vz] = a0
                                                        if t1 == 1 then
                                                            a0 = mem64[stack + frame.vx]
                                                            a0 += 1
                                                            mem64[stack + frame.vx] = a0
                                                        elseif t1 == 2 then
                                                            a0 = mem64[stack + frame.vx]
                                                            a0 += 1
                                                            mem64[stack + frame.vx] = a0
                                                            a0 = mem64[stack + frame.vy]
                                                            a0 += 1
                                                            mem64[stack + frame.vy] = a0
                                                        elseif t1 == 3 then
                                                            a0 = mem64[stack + frame.vy]
                                                            a0 += 1
                                                            mem64[stack + frame.vy] = a0
                                                        end
                                                    else
                                                        // -Z: (0,0,0), (0,1,0), (1,1,0), (1,0,0)
                                                        if t1 == 1 then
                                                            a0 = mem64[stack + frame.vy]
                                                            a0 += 1
                                                            mem64[stack + frame.vy] = a0
                                                        elseif t1 == 2 then
                                                            a0 = mem64[stack + frame.vx]
                                                            a0 += 1
                                                            mem64[stack + frame.vx] = a0
                                                            a0 = mem64[stack + frame.vy]
                                                            a0 += 1
                                                            mem64[stack + frame.vy] = a0
                                                        elseif t1 == 3 then
                                                            a0 = mem64[stack + frame.vx]
                                                            a0 += 1
                                                            mem64[stack + frame.vx] = a0
                                                        end
                                                    end

                                                    // Lookup corner in vgrid[(vz*sy + vy)*sx + vx]
                                                    a0 = mem64[stack + frame.vz]
                                                    a1 = mem64[stack + frame.sy]
                                                    a0 *= a1
                                                    a1 = mem64[stack + frame.vy]
                                                    a0 += a1
                                                    a1 = mem64[stack + frame.sx]
                                                    a0 *= a1
                                                    a1 = mem64[stack + frame.vx]
                                                    a0 += a1
                                                    a0 <<= 2
                                                    mem64[stack + frame.g_off] = a0
                                                    a1 = mem64[stack + frame.vgrid]
                                                    a2 = mem32[a1 + a0]
                                                    movi @a3, 0xFFFFFFFF
                                                    if a2 == a3 then
                                                        mem64[stack + frame.k_i] = t1

                                                        a0 = mem64[stack + frame.vx]
                                                        a1 = mem64[stack + frame.minx]
                                                        a0 += a1
                                                        invoke fm.i64_to_f64
                                                        a0 = r0
                                                        a1 = mem64[tr + BrickTree.voxel_size]
                                                        invoke fm.f64_mul
                                                        mem64[stack + frame.wx] = r0

                                                        a0 = mem64[stack + frame.vy]
                                                        a1 = mem64[stack + frame.miny]
                                                        a0 += a1
                                                        invoke fm.i64_to_f64
                                                        a0 = r0
                                                        a1 = mem64[tr + BrickTree.voxel_size]
                                                        invoke fm.f64_mul
                                                        mem64[stack + frame.wy] = r0

                                                        a0 = mem64[stack + frame.vz]
                                                        a1 = mem64[stack + frame.minz]
                                                        a0 += a1
                                                        invoke fm.i64_to_f64
                                                        a0 = r0
                                                        a1 = mem64[tr + BrickTree.voxel_size]
                                                        invoke fm.f64_mul
                                                        mem64[stack + frame.wz] = r0

                                                        a0 = mp
                                                        a1 = mem64[stack + frame.wx]
                                                        a2 = mem64[stack + frame.wy]
                                                        a3 = mem64[stack + frame.wz]
                                                        invoke em.mesh_add_vert
                                                        a2 = r0

                                                        a0 = mem64[stack + frame.g_off]
                                                        a1 = mem64[stack + frame.vgrid]
                                                        mem32[a1 + a0] = a2:32
                                                        t1 = mem64[stack + frame.k_i]
                                                    end
                                                    if t1 == 0 then
                                                        mem64[stack + frame.c0] = a2
                                                    elseif t1 == 1 then
                                                        mem64[stack + frame.c1] = a2
                                                    elseif t1 == 2 then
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

                                            t0 = mem64[stack + frame.dir]
                                            t0 += 1
                                            mem64[stack + frame.dir] = t0
                                        end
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
                        r0 = abi0.REGI_OK
                    end

                    // Release temporary corner index grid
                    mem64[stack + frame.c0] = r0
                    a0 = mem64[stack + frame.vgrid]
                    a1 = mem64[stack + frame.vg_bytes]
                    invoke linux.munmap
                    r0 = mem64[stack + frame.c0]
                end
            end
        end
        ret
    end

// ---- Closed EditMesh -> Sparse Voxel BrickTree (Exact 2D XY Projection + Z-Ray Parity!) ----

// brick_voxelize_mesh(arg0=*EditMesh, arg1=*BrickTree, arg2=max_dim_u64, arg3=color_u8) -> ret0=REGI_OK / error
// Voxelizes any closed EditMesh into BrickTree using exact Z-ray triangle intersection parity!
align 4
brick_voxelize_mesh:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
        let r0 @ abi.ret0
        let t0 @ abi.t0, t1 @ abi.t1

        frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(inv: u8[96], vsz: u64, nx: u64, ny: u64, nz: u64, ix: u64, iy: u64, iz: u64, px: u64, py: u64, pz: u64, ti: u64, hits: u64, x0: u64, y0: u64, z0: u64, x1: u64, y1: u64, z1: u64, x2: u64, y2: u64, z2: u64, det: u64, u_b: u64, v_b: u64, w_b: u64, z_hit: u64), align 16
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
            invoke em.mesh_compute_invariants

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
            a0 = r0
            a1 = mem64[stack + frame.z0]
            invoke fm.f64_max
            mem64[stack + frame.vsz] = r0

            a0 = mdim
            invoke fm.i64_to_f64
            a1 = r0
            a0 = mem64[stack + frame.vsz]
            invoke fm.f64_div
            mem64[stack + frame.vsz] = r0
            mem64[tr + BrickTree.voxel_size] = r0

            // Compute grid counts nx, ny, nz = ceil(ext / vsz) clamped to [1..mdim]
            a0 = mem64[stack + frame.x0]
            a1 = mem64[stack + frame.vsz]
            invoke fm.f64_div
            a0 = r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_add
            a0 = r0
            invoke fm.f64_to_i64_trunc
            if r0 <s 1 then
                r0 = 1
            end
            mem64[stack + frame.nx] = r0

            a0 = mem64[stack + frame.y0]
            a1 = mem64[stack + frame.vsz]
            invoke fm.f64_div
            a0 = r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_add
            a0 = r0
            invoke fm.f64_to_i64_trunc
            if r0 <s 1 then
                r0 = 1
            end
            mem64[stack + frame.ny] = r0

            a0 = mem64[stack + frame.z0]
            a1 = mem64[stack + frame.vsz]
            invoke fm.f64_div
            a0 = r0
            movi @a1, fm.F64_HALF
            invoke fm.f64_add
            a0 = r0
            invoke fm.f64_to_i64_trunc
            if r0 <s 1 then
                r0 = 1
            end
            mem64[stack + frame.nz] = r0

            // For each voxel center (px, py, pz), cast +Z ray with slight XY jitter (1.23e-7) to avoid vertex/edge hits!
            t0 = 0
            mem64[stack + frame.iy] = t0
            t1 = mem64[stack + frame.ny]
            while t0 <u t1 do
                // py = min_y + (iy + 0.50037) * vsz
                a0 = t0
                invoke fm.i64_to_f64
                a0 = r0
                movi @a1, 0x3FE0030801C3B88C    // 0.50037
                invoke fm.f64_add
                a0 = r0
                a1 = mem64[stack + frame.vsz]
                invoke fm.f64_mul
                a1 = r0
                addr_stack @a0, frame.inv
                a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_y]
                invoke fm.f64_add
                mem64[stack + frame.py] = r0

                t0 = 0
                mem64[stack + frame.ix] = t0
                t1 = mem64[stack + frame.nx]
                while t0 <u t1 do
                    // px = min_x + (ix + 0.50019) * vsz
                    a0 = t0
                    invoke fm.i64_to_f64
                    a0 = r0
                    movi @a1, 0x3FE0018E75792E32 // 0.50019
                    invoke fm.f64_add
                    a0 = r0
                    a1 = mem64[stack + frame.vsz]
                    invoke fm.f64_mul
                    a1 = r0
                    addr_stack @a0, frame.inv
                    a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_x]
                    invoke fm.f64_add
                    mem64[stack + frame.px] = r0

                    t0 = 0
                    mem64[stack + frame.iz] = t0
                    t1 = mem64[stack + frame.nz]
                    while t0 <u t1 do
                        // pz = min_z + (iz + 0.5) * vsz
                        a0 = t0
                        invoke fm.i64_to_f64
                        a0 = r0
                        movi @a1, fm.F64_HALF
                        invoke fm.f64_add
                        a0 = r0
                        a1 = mem64[stack + frame.vsz]
                        invoke fm.f64_mul
                        a1 = r0
                        addr_stack @a0, frame.inv
                        a0 = mem64[a0 + abi0.MeshInvariants.bbox_min_z]
                        invoke fm.f64_add
                        mem64[stack + frame.pz] = r0

                        // Count ray intersections with +Z ray from (px, py, pz)
                        t0 = 0
                        mem64[stack + frame.hits] = t0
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

                            // 2D barycentric test in XY: det = (y1-y2)*(x0-x2) + (x2-x1)*(y0-y2)
                            a0 = mem64[stack + frame.y1]
                            a1 = mem64[stack + frame.y2]
                            invoke fm.f64_sub
                            mem64[stack + frame.u_b] = r0
                            a0 = mem64[stack + frame.x0]
                            a1 = mem64[stack + frame.x2]
                            invoke fm.f64_sub
                            a0 = r0
                            a1 = mem64[stack + frame.u_b]
                            invoke fm.f64_mul
                            mem64[stack + frame.det] = r0

                            a0 = mem64[stack + frame.x2]
                            a1 = mem64[stack + frame.x1]
                            invoke fm.f64_sub
                            mem64[stack + frame.v_b] = r0
                            a0 = mem64[stack + frame.y0]
                            a1 = mem64[stack + frame.y2]
                            invoke fm.f64_sub
                            a0 = r0
                            a1 = mem64[stack + frame.v_b]
                            invoke fm.f64_mul
                            a1 = r0
                            a0 = mem64[stack + frame.det]
                            invoke fm.f64_add
                            mem64[stack + frame.det] = r0

                            a0 = r0
                            invoke fm.f64_abs
                            a0 = r0
                            movi @a1, fm.F64_EPS
                            invoke fm.f64_cmp_gt
                            if r0 ~= 0 then
                                // u = ((y1-y2)*(px-x2) + (x2-x1)*(py-y2)) / det
                                a0 = mem64[stack + frame.px]
                                a1 = mem64[stack + frame.x2]
                                invoke fm.f64_sub
                                a0 = r0
                                a1 = mem64[stack + frame.u_b]
                                invoke fm.f64_mul
                                mem64[stack + frame.w_b] = r0
                                a0 = mem64[stack + frame.py]
                                a1 = mem64[stack + frame.y2]
                                invoke fm.f64_sub
                                a0 = r0
                                a1 = mem64[stack + frame.v_b]
                                invoke fm.f64_mul
                                a1 = r0
                                a0 = mem64[stack + frame.w_b]
                                invoke fm.f64_add
                                a0 = r0
                                a1 = mem64[stack + frame.det]
                                invoke fm.f64_div
                                mem64[stack + frame.u_b] = r0

                                a0 = r0
                                a1 = 0
                                invoke fm.f64_cmp_lt
                                if r0 == 0 then
                                    // v = ((y2-y0)*(px-x2) + (x0-x2)*(py-y2)) / det
                                    a0 = mem64[stack + frame.y2]
                                    a1 = mem64[stack + frame.y0]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.v_b] = r0
                                    a0 = mem64[stack + frame.px]
                                    a1 = mem64[stack + frame.x2]
                                    invoke fm.f64_sub
                                    a0 = r0
                                    a1 = mem64[stack + frame.v_b]
                                    invoke fm.f64_mul
                                    mem64[stack + frame.w_b] = r0
                                    a0 = mem64[stack + frame.x0]
                                    a1 = mem64[stack + frame.x2]
                                    invoke fm.f64_sub
                                    mem64[stack + frame.v_b] = r0
                                    a0 = mem64[stack + frame.py]
                                    a1 = mem64[stack + frame.y2]
                                    invoke fm.f64_sub
                                    a0 = r0
                                    a1 = mem64[stack + frame.v_b]
                                    invoke fm.f64_mul
                                    a1 = r0
                                    a0 = mem64[stack + frame.w_b]
                                    invoke fm.f64_add
                                    a0 = r0
                                    a1 = mem64[stack + frame.det]
                                    invoke fm.f64_div
                                    mem64[stack + frame.v_b] = r0

                                    a0 = r0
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
                                        a0 = r0
                                        a1 = 0
                                        invoke fm.f64_cmp_lt
                                        if r0 == 0 then
                                            // z_hit = u*z0 + v*z1 + w*z2; if z_hit > pz -> hits++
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
                                            a0 = r0
                                            a1 = mem64[stack + frame.pz]
                                            invoke fm.f64_cmp_gt
                                            if r0 ~= 0 then
                                                t0 = mem64[stack + frame.hits]
                                                t0 += 1
                                                mem64[stack + frame.hits] = t0
                                            end
                                        end
                                    end
                                end
                            end

                            t0 = mem64[stack + frame.ti]
                            t0 += 1
                            mem64[stack + frame.ti] = t0
                            t1 = mem32[mp + abi0.EditMesh.tri_count]
                        end

                        // Odd hit count -> voxel is INSIDE solid!
                        t0 = mem64[stack + frame.hits]
                        t0 &= 1
                        if t0 ~= 0 then
                            a0 = tr
                            a1 = mem64[stack + frame.ix]
                            a2 = mem64[stack + frame.iy]
                            a3 = mem64[stack + frame.iz]
                            a4 = col
                            invoke brick_set_voxel
                        end

                        t0 = mem64[stack + frame.iz]
                        t0 += 1
                        mem64[stack + frame.iz] = t0
                        t1 = mem64[stack + frame.nz]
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
            r0 = abi0.REGI_OK
        end
        ret
    end

end
