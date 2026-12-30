// tests/test_compositor.asm — Dual-Arch Verification of Unified 87-Node Compositor
// Verifies all 17 implemented RGBA8 operators (Bright/Contrast, Color Balance, Separable Blur,
// Fog-Glow/Bloom Glare, Alpha Over, Chroma Key, Invert, Pixelate, Radial Vignette, Sobel Edge,
// Warm Grade, Exposure, Gamma, Saturation, Mix Add, Mix Multiply, 3x3 Unsharp-Mask Sharpen)
// plus REGI_ERR_INVAL on out-of-range IDs and REGI_ERR_UNSUP on unimplemented IDs (18..87).

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/mem_simd.hydro" as smem
import "std/bifrost/drivers/cpu_pixel.hydro" as spix
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "l2_core/f64_ops.asm" as fm
import "l4_render/compositor/compositor.asm" as comp

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 3072
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(img1: u8[32], img2: u8[32], bad_img: u8[32]), align 16
			let buf1 @ abi.s0, buf2 @ abi.s1, fail @ abi.s2
			addr @buf1, g_buf1
			addr @buf2, g_buf2
			fail = 0

			// Initialize 32x32 CompImage descriptors
			addr_stack @a0, frame.img1
			mem64[a0 + comp.CompImage.rgba8] = buf1
			t0 = 32
			mem32[a0 + comp.CompImage.width] = t0:32
			mem32[a0 + comp.CompImage.height] = t0:32

			addr_stack @a0, frame.img2
			mem64[a0 + comp.CompImage.rgba8] = buf2
			t0 = 32
			mem32[a0 + comp.CompImage.width] = t0:32
			mem32[a0 + comp.CompImage.height] = t0:32

			// 1. Registry count == 87 & invalid node IDs (0, 88) -> REGI_ERR_INVAL
			invoke comp.node_count
			if r0 ~= 87 then
				fail = 1
			end

			if fail == 0 then
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = 0
				a3 = 0
				a4 = 0
				invoke comp.apply_node
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					fail = 2
				end
			end

			if fail == 0 then
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = 88
				a3 = 0
				a4 = 0
				invoke comp.apply_node
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					fail = 2
				end
			end

			// 2. Fog-Glow / Bloom Glare on 32x32 image with bright 4x4 center square (14..17, 14..17)
			if fail == 0 then
				a0 = buf1
				movi @a1, 4096
				invoke mem.zero
				t0 = 14
				while t0 <u 18 do
					t1 = 14
					while t1 <u 18 do
						a0 = t0
						a0 <<= 5                // y * 32
						a0 += t1
						a0 <<= 2                // * 4
						a0 += buf1
						movi @a1, 0xFFFFFFFF
						mem32[a0] = a1:32
						t1 += 1
					end
					t0 += 1
				end

				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.NodeKind.GLARE_BLOOM
				a3 = 200                        // threshold 200
				a4 = 3                          // blur radius 3
				invoke comp.apply_node
				if r0 ~= abi0.REGI_OK then
					fail = 3
				else
					// Halo pixel at (12, 16) was 0, MUST now glow (> 5)!
					a0 = 16
					a0 <<= 5
					a0 += 12
					a0 <<= 2
					t0 = mem8[buf1 + a0]
					if t0 <=u 5 then
						fail = 4
					end
				end
			end

			// 3. Radial Vignette on uniform gray (200,200,200): corner (0,0) < center (16,16)!
			if fail == 0 then
				a0 = buf1
				a1 = 200
				movi @a2, 4096
				invoke mem.set
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.NodeKind.VIGNETTE
				a3 = 45                         // 45% corner darkening
				a4 = 0
				invoke comp.apply_node
				if r0 ~= abi0.REGI_OK then
					fail = 5
				else
					t0 = mem8[buf1 + 0]         // corner (0,0)
					a0 = 16
					a0 <<= 5
					a0 += 16
					a0 <<= 2
					t1 = mem8[buf1 + a0]        // center (16,16)
					if t0 >=u t1 then
						fail = 5
					end
				end
			end

			// 4. Chroma Key green (0,255,0) -> alpha=0 + Alpha Over onto blue background!
			if fail == 0 then
				t0 = 0
				while t0 <u 1024 do
					t1 = t0
					t1 <<= 2
					movi @a0, 0xFFFF0000        // solid blue
					mem32[buf1 + t1] = a0:32
					movi @a0, 0xFF00FF00        // solid green
					mem32[buf2 + t1] = a0:32
					t0 += 1
				end
				movi @a0, 0xFF0000FF            // pixel 0 = solid red
				mem32[buf2 + 0] = a0:32

				// Key out green on img2 -> 1023 pixels keyed!
				addr_stack @a0, frame.img2
				movi @a1, 0xFF00FF00
				a2 = 20
				invoke comp.chroma_key
				if r0 ~= 1023 then
					fail = 6
				else
					// Also verify apply_node(CHROMA_KEY) returns REGI_OK
					addr_stack @a0, frame.img2
					a1 = 0
					a2 = comp.NodeKind.CHROMA_KEY
					movi @a3, 0xFF00FF00
					a4 = 20
					invoke comp.apply_node
					if r0 ~= abi0.REGI_OK then
						fail = 6
					end
				end

				if fail == 0 then
					// Alpha Over img2 onto img1 -> pixel 0 becomes red (R=255), pixel 1 stays blue (B=255)!
					addr_stack @a0, frame.img1
					addr_stack @a1, frame.img2
					a2 = comp.NodeKind.ALPHA_OVER
					a3 = 255
					a4 = 0
					invoke comp.apply_node
					t0 = mem8[buf1 + 0]         // pix 0 R == 255
					t1 = mem8[buf1 + 6]         // pix 1 B == 255
					if t0 ~= 255 then
						fail = 7
					elseif t1 ~= 255 then
						fail = 8
					end
				end
			end

			// 5. Invert node -> pix 0 R becomes 0!
			if fail == 0 then
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.NodeKind.INVERT
				a3 = 0
				a4 = 0
				invoke comp.apply_node
				t0 = mem8[buf1 + 0]
				if r0 ~= abi0.REGI_OK then
					fail = 9
				elseif t0 ~= 0 then
					fail = 9
				end
			end

			// 6. BRIGHT_CONTRAST: uniform (100,100,100) + brightness=+40, contrast=100% -> 140!
			if fail == 0 then
				a0 = buf1
				a1 = 100
				movi @a2, 4096
				invoke mem.set
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.NodeKind.BRIGHT_CONTRAST
				a3 = 40
				a4 = 100
				invoke comp.apply_node
				t0 = mem8[buf1 + 0]
				if r0 ~= abi0.REGI_OK then
					fail = 10
				elseif t0 <u 138 then
					fail = 10
				elseif t0 >u 142 then
					fail = 10
				end
			end

			// 7. BLUR: single bright pixel at (16,16)=255 spreads into neighbor (17,16) > 0 and drops center < 200
			if fail == 0 then
				a0 = buf1
				movi @a1, 4096
				invoke mem.zero
				a0 = 16
				a0 <<= 5
				a0 += 16
				a0 <<= 2
				movi @t0, 0xFFFFFFFF
				mem32[buf1 + a0] = t0:32
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.NodeKind.BLUR
				a3 = 1
				a4 = 0
				invoke comp.apply_node
				if r0 ~= abi0.REGI_OK then
					fail = 11
				else
					a0 = 16
					a0 <<= 5
					a0 += 16
					a0 <<= 2
					t0 = mem8[buf1 + a0]        // center dropped
					a0 += 4
					t1 = mem8[buf1 + a0]        // neighbor (17,16) gained energy
					if t0 >=u 200 then
						fail = 11
					elseif t1 == 0 then
						fail = 11
					end
				end
			end

			// 8. COLOR_BALANCE: uniform (100,100,100) with R=150%, G=100%, B=50% -> R>140, B<60!
			if fail == 0 then
				a0 = buf1
				a1 = 100
				movi @a2, 4096
				invoke mem.set
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.NodeKind.COLOR_BALANCE
				movi @a3, (150 | (100 << 16) | (50 << 32))
				a4 = 0
				invoke comp.apply_node
				t0 = mem8[buf1 + 0]             // R ~ 150
				t1 = mem8[buf1 + 2]             // B ~ 50
				if r0 ~= abi0.REGI_OK then
					fail = 12
				elseif t0 <=u 140 then
					fail = 12
				elseif t1 >=u 60 then
					fail = 13
				end
			end

			// 9. PIXELATE (block_size=4): pixel (0,0)=white, rest=black -> (3,3)=255, (4,0)=0!
			if fail == 0 then
				a0 = buf1
				movi @a1, 4096
				invoke mem.zero
				movi @a0, 0xFFFFFFFF
				mem32[buf1 + 0] = a0:32
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.NodeKind.PIXELATE
				a3 = 4
				a4 = 0
				invoke comp.apply_node
				if r0 ~= abi0.REGI_OK then
					fail = 14
				else
					a0 = 3
					a0 <<= 5
					a0 += 3
					a0 <<= 2
					t0 = mem8[buf1 + a0]        // (3,3) R == 255
					t1 = mem8[buf1 + 16]        // (4,0) R == 0
					if t0 ~= 255 then
						fail = 14
					elseif t1 ~= 0 then
						fail = 15
					end
				end
			end

			// 10. SOBEL_EDGE: left half (x<16)=0, right half (x>=16)=200 -> edge (16,16)>200, flat (4,16)==0!
			if fail == 0 then
				a0 = buf1
				movi @a1, 4096
				invoke mem.zero
				t0 = 0
				while t0 <u 32 do
					t1 = 16
					while t1 <u 32 do
						a0 = t0
						a0 <<= 5
						a0 += t1
						a0 <<= 2
						a0 += buf1
						movi @a1, 0xFFC8C8C8
						mem32[a0] = a1:32
						t1 += 1
					end
					t0 += 1
				end
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.NodeKind.SOBEL_EDGE
				a3 = 0
				a4 = 0
				invoke comp.apply_node
				if r0 ~= abi0.REGI_OK then
					fail = 16
				else
					a0 = 16
					a0 <<= 5
					a0 += 16
					a0 <<= 2
					t0 = mem8[buf1 + a0]        // edge (16,16) > 200
					a0 = 16
					a0 <<= 5
					a0 += 4
					a0 <<= 2
					t1 = mem8[buf1 + a0]        // flat (4,16) == 0
					if t0 <=u 200 then
						fail = 16
					elseif t1 ~= 0 then
						fail = 17
					end
				end
			end

			// 11. WARM_GRADE: highlight (200,200,200) -> R > B; shadow (40,40,40) -> B > R!
			if fail == 0 then
				a0 = buf1
				a1 = 200
				movi @a2, 4096
				invoke mem.set
				movi @a0, 0xFF282828            // pixel 1 = dark shadow (40,40,40)
				mem32[buf1 + 4] = a0:32
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.NodeKind.WARM_GRADE
				a3 = 50
				a4 = 0
				invoke comp.apply_node
				if r0 ~= abi0.REGI_OK then
					fail = 18
				else
					t0 = mem8[buf1 + 0]         // hi R
					t1 = mem8[buf1 + 2]         // hi B
					if t0 <=u t1 then
						fail = 18
					else
						t0 = mem8[buf1 + 4]     // lo R
						t1 = mem8[buf1 + 6]     // lo B
						if t1 <=u t0 then
							fail = 19
						end
					end
				end
			end

			// 12. EXPOSURE: +100 centi-EV (+1 stop = 2x) doubles 80 -> 160; -100 centi-EV halves 160 -> 80!
			if fail == 0 then
				a0 = buf1
				a1 = 80
				movi @a2, 4096
				invoke mem.set
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.CompOp.EXPOSURE
				a3 = 100
				a4 = 0
				invoke comp.apply_node
				t0 = mem8[buf1 + 0]
				if r0 ~= abi0.REGI_OK then
					fail = 20
				elseif t0 ~= 160 then
					fail = 21
				else
					addr_stack @a0, frame.img1
					a1 = 0
					a2 = comp.CompOp.EXPOSURE
					movi @a3, -100
					a4 = 0
					invoke comp.apply_node
					t0 = mem8[buf1 + 0]
					if r0 ~= abi0.REGI_OK then
						fail = 22
					elseif t0 ~= 80 then
						fail = 23
					end
				end
			end

			// 13. GAMMA: gamma=2.2 (p0=220) darkens 128 -> ~56; gamma=0.5 (p0=50) brightens 64 -> ~128!
			if fail == 0 then
				a0 = buf1
				a1 = 128
				movi @a2, 4096
				invoke mem.set
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.CompOp.GAMMA
				a3 = 220
				a4 = 0
				invoke comp.apply_node
				t0 = mem8[buf1 + 0]
				if r0 ~= abi0.REGI_OK then
					fail = 24
				elseif t0 <u 52 then
					fail = 25
				elseif t0 >u 60 then
					fail = 25
				else
					a0 = buf1
					a1 = 64
					movi @a2, 4096
					invoke mem.set
					addr_stack @a0, frame.img1
					a1 = 0
					a2 = comp.CompOp.GAMMA
					a3 = 50
					a4 = 0
					invoke comp.apply_node
					t0 = mem8[buf1 + 0]
					if r0 ~= abi0.REGI_OK then
						fail = 26
					elseif t0 <u 124 then
						fail = 27
					elseif t0 >u 132 then
						fail = 27
					end
				end
			end

			// 14. SATURATION: p0=0 desaturates (200,50,50) to grayscale R==G==B (~95); p0=200 boosts (160,100,100) -> R>190, G<90!
			if fail == 0 then
				t0 = 0
				while t0 <u 1024 do
					t1 = t0
					t1 <<= 2
					movi @a0, 0xFF3232C8        // R=200, G=50, B=50, A=255
					mem32[buf1 + t1] = a0:32
					t0 += 1
				end
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.CompOp.SATURATION
				a3 = 0
				a4 = 0
				invoke comp.apply_node
				if r0 ~= abi0.REGI_OK then
					fail = 28
				else
					t0 = mem8[buf1 + 0]
					t1 = mem8[buf1 + 1]
					a0 = mem8[buf1 + 2]
					if t0 ~= t1 then
						fail = 29
					elseif t0 ~= a0 then
						fail = 29
					elseif t0 <u 90 then
						fail = 30
					elseif t0 >u 100 then
						fail = 30
					end
				end

				if fail == 0 then
					movi @a0, 0xFF6464A0        // R=160, G=100, B=100, A=255
					mem32[buf1 + 0] = a0:32
					addr_stack @a0, frame.img1
					a1 = 0
					a2 = comp.CompOp.SATURATION
					a3 = 200
					a4 = 0
					invoke comp.apply_node
					t0 = mem8[buf1 + 0]         // R boosted > 190
					t1 = mem8[buf1 + 1]         // G pushed < 90
					if t0 <=u 190 then
						fail = 31
					elseif t1 >=u 90 then
						fail = 32
					end
				end
			end

			// 15. MIX_ADD: (100,150,220) + (50,60,100) @ fac=255 -> (150,210,255); null src_b -> REGI_ERR_INVAL!
			if fail == 0 then
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.CompOp.MIX_ADD
				a3 = 255
				a4 = 0
				invoke comp.apply_node
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					fail = 33
				else
					movi @a0, 0xFFDC9664        // R=100, G=150, B=220, A=255
					mem32[buf1 + 0] = a0:32
					movi @a0, 0xFF643C32        // R=50, G=60, B=100, A=255
					mem32[buf2 + 0] = a0:32
					addr_stack @a0, frame.img1
					addr_stack @a1, frame.img2
					a2 = comp.CompOp.MIX_ADD
					a3 = 255
					a4 = 0
					invoke comp.apply_node
					if r0 ~= abi0.REGI_OK then
						fail = 34
					else
						t0 = mem8[buf1 + 0]
						t1 = mem8[buf1 + 1]
						a0 = mem8[buf1 + 2]
						if t0 ~= 150 then
							fail = 35
						elseif t1 ~= 210 then
							fail = 36
						elseif a0 ~= 255 then
							fail = 37
						end
					end
				end
			end

			// 16. MIX_MULTIPLY: (200,100,255) * (128,255,0) @ fac=255 -> (100,100,0); null src_b -> REGI_ERR_INVAL!
			if fail == 0 then
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.CompOp.MIX_MULTIPLY
				a3 = 255
				a4 = 0
				invoke comp.apply_node
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					fail = 38
				else
					movi @a0, 0xFFFF64C8        // R=200, G=100, B=255, A=255
					mem32[buf1 + 0] = a0:32
					movi @a0, 0xFF00FF80        // R=128, G=255, B=0, A=255
					mem32[buf2 + 0] = a0:32
					addr_stack @a0, frame.img1
					addr_stack @a1, frame.img2
					a2 = comp.CompOp.MIX_MULTIPLY
					a3 = 255
					a4 = 0
					invoke comp.apply_node
					if r0 ~= abi0.REGI_OK then
						fail = 39
					else
						t0 = mem8[buf1 + 0]
						t1 = mem8[buf1 + 1]
						a0 = mem8[buf1 + 2]
						if t0 ~= 100 then
							fail = 40
						elseif t1 ~= 100 then
							fail = 41
						elseif a0 ~= 0 then
							fail = 42
						end
					end
				end
			end

			// 17. SHARPEN (3x3 unsharp mask): step edge 60|180 -> flat(4,16)==60, dark edge(15,16)<40, bright edge(16,16)>200!
			if fail == 0 then
				t0 = 0
				while t0 <u 32 do
					t1 = 0
					while t1 <u 32 do
						a0 = t0
						a0 <<= 5
						a0 += t1
						a0 <<= 2
						a0 += buf1
						if t1 <u 16 then
							movi @a1, 0xFF3C3C3C    // 60
						else
							movi @a1, 0xFFB4B4B4    // 180
						end
						mem32[a0] = a1:32
						t1 += 1
					end
					t0 += 1
				end

				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.CompOp.SHARPEN
				a3 = 100                        // 1.0x unsharp mask
				a4 = 0
				invoke comp.apply_node
				if r0 ~= abi0.REGI_OK then
					fail = 43
				else
					a0 = 16
					a0 <<= 5
					a0 += 4
					a0 <<= 2
					t0 = mem8[buf1 + a0]        // flat interior (4,16) == 60
					if t0 ~= 60 then
						fail = 44
					end
					if fail == 0 then
						a0 = 16
						a0 <<= 5
						a0 += 15
						a0 <<= 2
						t0 = mem8[buf1 + a0]    // dark side of edge (15,16) == 30 (< 40)
						a0 = 16
						a0 <<= 5
						a0 += 16
						a0 <<= 2
						t1 = mem8[buf1 + a0]    // bright side of edge (16,16) == 210 (> 200)
						if t0 >=u 40 then
							fail = 45
						elseif t1 <=u 200 then
							fail = 46
						end
					end
				end
			end

			// 18. Unimplemented node IDs (18, 50, 87) honestly return REGI_ERR_UNSUP!
			if fail == 0 then
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = 18
				a3 = 0
				a4 = 0
				invoke comp.apply_node
				t0 = abi0.REGI_ERR_UNSUP
				if r0 ~= t0 then
					fail = 47
				end
			end
			if fail == 0 then
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = 50
				a3 = 0
				a4 = 0
				invoke comp.apply_node
				t0 = abi0.REGI_ERR_UNSUP
				if r0 ~= t0 then
					fail = 48
				end
			end
			if fail == 0 then
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = 87
				a3 = 0
				a4 = 0
				invoke comp.apply_node
				t0 = abi0.REGI_ERR_UNSUP
				if r0 ~= t0 then
					fail = 49
				end
			end

			// 19. Track 10C Regressions: SHARPEN bounds, MIX null rgba8, negative VIGNETTE/BLUR no-op!
			if fail == 0 then
				// 19a. SHARPEN rejects w==0 and w==16385 with REGI_ERR_INVAL
				addr_stack @a0, frame.bad_img
				mem64[a0 + comp.CompImage.rgba8] = buf1
				t0 = 0
				mem32[a0 + comp.CompImage.width] = t0:32
				t0 = 32
				mem32[a0 + comp.CompImage.height] = t0:32
				a1 = 0
				a2 = comp.CompOp.SHARPEN
				a3 = 100
				a4 = 0
				invoke comp.apply_node
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					fail = 50
				end
			end
			if fail == 0 then
				addr_stack @a0, frame.bad_img
				mem64[a0 + comp.CompImage.rgba8] = buf1
				movi @t0, 16385
				mem32[a0 + comp.CompImage.width] = t0:32
				t0 = 32
				mem32[a0 + comp.CompImage.height] = t0:32
				a1 = 0
				a2 = comp.CompOp.SHARPEN
				a3 = 100
				a4 = 0
				invoke comp.apply_node
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					fail = 51
				end
			end
			if fail == 0 then
				// 19b. MIX_ADD and MIX_MULTIPLY reject non-null src_b with src_b->rgba8 == 0
				addr_stack @a1, frame.bad_img
				t0 = 0
				mem64[a1 + comp.CompImage.rgba8] = t0
				t0 = 32
				mem32[a1 + comp.CompImage.width] = t0:32
				mem32[a1 + comp.CompImage.height] = t0:32
				addr_stack @a0, frame.img1
				a2 = comp.CompOp.MIX_ADD
				a3 = 255
				a4 = 0
				invoke comp.apply_node
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					fail = 52
				end
			end
			if fail == 0 then
				addr_stack @a0, frame.img1
				addr_stack @a1, frame.bad_img
				a2 = comp.CompOp.MIX_MULTIPLY
				a3 = 255
				a4 = 0
				invoke comp.apply_node
				t0 = abi0.REGI_ERR_INVAL
				if r0 ~= t0 then
					fail = 53
				end
			end
			if fail == 0 then
				// 19c. VIGNETTE with negative p0=-50 is an exact no-op (no unsigned wraparound!)
				a0 = buf1
				a1 = 200
				movi @a2, 4096
				invoke mem.set
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.NodeKind.VIGNETTE
				movi @a3, -50
				a4 = 0
				invoke comp.apply_node
				t0 = mem8[buf1 + 0]
				if r0 ~= abi0.REGI_OK then
					fail = 54
				elseif t0 ~= 200 then
					fail = 55
				end
			end
			if fail == 0 then
				// 19d. BLUR with negative p0=-5 is an exact no-op (no unsigned wraparound to radius 16!)
				a0 = buf1
				movi @a1, 4096
				invoke mem.zero
				a0 = 16
				a0 <<= 5
				a0 += 16
				a0 <<= 2
				movi @t0, 0xFFFFFFFF
				mem32[buf1 + a0] = t0:32
				addr_stack @a0, frame.img1
				a1 = 0
				a2 = comp.NodeKind.BLUR
				movi @a3, -5
				a4 = 0
				invoke comp.apply_node
				if r0 ~= abi0.REGI_OK then
					fail = 56
				else
					a0 = 16
					a0 <<= 5
					a0 += 16
					a0 <<= 2
					t0 = mem8[buf1 + a0]
					a0 += 4
					t1 = mem8[buf1 + a0]
					if t0 ~= 255 then
						fail = 57
					elseif t1 ~= 0 then
						fail = 57
					end
				end
			end

			if fail == 0 then
				a0 = 1
				addr @a1, s_pass
				addr @a2, s_pass_end
				a2 -= a1
				invoke linux.write_all
				r0 = 0
			else
				r0 = fail
			end
		end
		ret
	end

emit mem.text
emit smem.text
emit spix.text
emit fb.text
emit m3d.text
emit linux.text
emit vm.text
emit fm.text
emit comp.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_compositor (17 real ops incl exposure/gamma/saturation/mix_add/mix_mul/sharpen + REGI_ERR_UNSUP on 18..87)\n"
s_pass_end:

emit spix.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_buf1: reserve u8[4096], align=64
g_buf2: reserve u8[4096], align=64
mem_end:
end
