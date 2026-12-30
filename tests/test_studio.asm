// tests/test_studio.asm — Dual-Arch Verification of Zero-GPU CPU Studio Rasterizer (512x512 Four-View PNG)

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/mem_simd.hydro" as smem
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/os/fs.asm" as os_fs
import "std/math/ops.hydro" as mops
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/crypto/blake3.hydro" as blake3
import "std/compress/deflate.hydro" as def
import "std/image/png.hydro" as png
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l3_domain/sdf/grid_sdf.asm" as gsdf
import "l4_render/studio.asm" as studio

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4608
	stack_net 0
end

contract test_workspaces
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

contract test_wave3b
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2560
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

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
			invoke em.make_box
			if r0 ~= 0 then
				r0 = 1
			else
				a0 = mb
				movi @a1, fm.F64_ONE
				movi @a2, fm.F64_TWO
				a3 = 24
				invoke em.make_cylinder
				if r0 ~= 0 then
					r0 = 2
				else
					// Give cylinder a terracotta accent RGBA8 (R=220, G=120, B=90, A=255 -> 0xFF5A78DC LE)
					movi @t0, 0xFF5A78DC
					mem32[mb + abi0.EditMesh.mat_rgba] = t0:32

					a0 = mb
					a1 = ma
					invoke em.place_on

					mem64[arr] = ma
					mem64[arr + 8] = mb

					// 2. Init 512x512 StudioFb
					a0 = fb
					a1 = 512
					a2 = 512
					invoke studio.fb_init
					if r0 ~= 0 then
						r0 = 3
					else
						// 3. Render 512x512 Four-View PNG!
						a0 = fb
						a1 = arr
						a2 = 2
						invoke studio.render_quad_png
						if r1 ~= 0 then
							r0 = 4
						else
							mem64[stack + frame.png_len] = r0
							// Verify valid PNG signature (first 4 bytes: 89 50 4E 47 -> 0x474E5089 LE)
							a0 = mem64[fb + studio.Framebuffer.png_out]
							t0 = mem32[a0]
							movi @t1, 0x474E5089
							if t0 ~= t1 then
								r0 = 5
							else
								// Verify center pixel of ALL 4 quadrants (128,128), (384,128), (128,384), (384,384) is NOT background!
								a0 = mem64[fb + studio.Framebuffer.rgba]
								movi @t1, studio.BG_RGBA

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
												a1 = mem64[fb + studio.Framebuffer.png_out]
												a2 = mem64[stack + frame.png_len]
												invoke os_fs.write_file_all

												// 4. Exercise Wave 3B upgrades (quad labels, sharp edges, cavity SSAO, BACK/LEFT, translucent alpha, tight 2D framing)
												a0 = fb
												a1 = arr
												a2 = 2
												invoke test_wave3b
												if r0 ~= 0 then
													mem64[stack + frame.png_len] = r0
												else
													// 5. Exercise viewport-scoped clear/edge-pass & all per-quadrant workspaces!
													a0 = fb
													a1 = arr
													a2 = 2
													invoke test_workspaces
													mem64[stack + frame.png_len] = r0
												end

												a0 = fb
												invoke studio.fb_destroy
												a0 = mb
												invoke em.free
												a0 = ma
												invoke em.free

												r0 = mem64[stack + frame.png_len]
												if r0 == 0 then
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
		end
		ret
	end

// test_workspaces(arg0=*StudioFb fb, arg1=**EditMesh arr, arg2=cnt) -> ret0=0 (pass) or 10..29 (fail code)
align 4
test_workspaces:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(vp: u8[16], cam: u8[112], inv: u8[96], desc: u8[80], cfg: u8[48], found: u64, px: u64, py: u64), align 16
			let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, i @ abi.s3
			fb = a0
			arr = a1
			cnt = a2

			// Setup shared camera for 256x256 pane tests
			a0 = arr
			a1 = cnt
			addr_stack @a2, frame.inv
			invoke studio._studio_compute_scene_aabb

			addr_stack @a0, frame.cam
			addr_stack @a1, frame.inv
			a2 = 256
			a3 = studio.ViewPreset.ISO
			invoke studio.cam_setup

			// ---- Test A: studio_clear_vp isolates strictly to [0..255] x [0..255] ----
			a0 = fb
			invoke studio.clear

			addr_stack @a1, frame.vp
			t0 = 0
			mem32[a1 + studio.StudioVp.x] = t0:32
			mem32[a1 + studio.StudioVp.y] = t0:32
			t0 = 256
			mem32[a1 + studio.StudioVp.w] = t0:32
			mem32[a1 + studio.StudioVp.h] = t0:32
			a0 = fb
			movi @a2, 0xFF112233
			invoke studio.clear_viewport

			// Inside Q0 (10,10) must be 0xFF112233 and zbuf == 0xFFFFFFFF
			a0 = mem64[fb + studio.Framebuffer.rgba]
			movi @t0, (10 * 512 + 10) * 4
			t1 = mem32[a0 + t0]
			movi @a2, 0xFF112233
			if t1 ~= a2 then
				r0 = 10
			else
				a0 = mem64[fb + studio.Framebuffer.zbuf]
				t1 = mem32[a0 + t0]
				movi @a2, 0xFFFFFFFF
				if t1 ~= a2 then
					r0 = 11
				else
					// Outside Q0 (300,10) must still be STUDIO_BG_RGBA!
					a0 = mem64[fb + studio.Framebuffer.rgba]
					movi @t0, (10 * 512 + 300) * 4
					t1 = mem32[a0 + t0]
					movi @a2, studio.BG_RGBA
					if t1 ~= a2 then
						r0 = 12
					else
						// ---- Test B: studio_edge_pass_vp darkens inside vp and never touches seam or outside ----
						// Put a synthetic bright pixel + near depth at (255, 20) (right edge of vp) and far depth at (256, 20) (outside vp),
						// AND a depth jump strictly inside vp at (20, 20) vs (21, 20).
						a0 = mem64[fb + studio.Framebuffer.rgba]
						a1 = mem64[fb + studio.Framebuffer.zbuf]
						movi @t0, (20 * 512 + 20) * 4
						movi @t1, 0xFF808080
						mem32[a0 + t0] = t1:32
						t1 = 1000
						mem32[a1 + t0] = t1:32
						// Seam pixel at x=255 (vp.x+vp.w-1) must NOT be darkened by x=256!
						movi @t0, (20 * 512 + 255) * 4
						movi @t1, 0xFF808080
						mem32[a0 + t0] = t1:32
						t1 = 1000
						mem32[a1 + t0] = t1:32

						a0 = fb
						addr_stack @a1, frame.vp
						invoke studio.edge_pass_viewport

						a0 = mem64[fb + studio.Framebuffer.rgba]
						movi @t0, (20 * 512 + 20) * 4
						t1 = mem32[a0 + t0]
						movi @a2, 0xFF404040
						if t1 ~= a2 then
							r0 = 13
						else
							movi @t0, (20 * 512 + 255) * 4
							t1 = mem32[a0 + t0]
							movi @a2, 0xFF808080
							if t1 ~= a2 then
								r0 = 14
							else
								// ---- Test C: STUDIO_WS_WIREFRAME in Q0 draws cyan wireframe pixels ----
								addr_stack @a0, frame.desc
								mem64[a0 + studio.StudioPaneDesc.fb] = fb
								addr_stack @t0, frame.vp
								mem64[a0 + studio.StudioPaneDesc.vp] = t0
								addr_stack @t0, frame.cam
								mem64[a0 + studio.StudioPaneDesc.cam] = t0
								mem64[a0 + studio.StudioPaneDesc.arr] = arr
								mem64[a0 + studio.StudioPaneDesc.cnt] = cnt
								t0 = 0
								mem64[a0 + studio.StudioPaneDesc.sdf_g] = t0
								mem64[a0 + studio.StudioPaneDesc.param0] = t0
								mem64[a0 + studio.StudioPaneDesc.param1] = t0
								mem32[a0 + studio.StudioPaneDesc.diff_mask] = t0:32
								mem32[a0 + studio.StudioPaneDesc.tint_rgba] = t0:32
								t0 = studio.Workspace.WIREFRAME
								mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
								invoke studio.render_pane_workspace

								// Scan Q0 for STUDIO_WIRE_RGBA pixels
								t0 = 0
								mem64[stack + frame.found] = t0
								mem64[stack + frame.py] = t0
								while t0 <u 256 do
									a1 = 0
									while a1 <u 256 do
										t1 = t0
										t1 <<= 9
										t1 += a1
										t1 <<= 2
										a0 = mem64[fb + studio.Framebuffer.rgba]
										a2 = mem32[a0 + t1]
										movi @a3, studio.WIRE_RGBA
										if a2 == a3 then
											a3 = mem64[stack + frame.found]
											a3 += 1
											mem64[stack + frame.found] = a3
										end
										a1 += 1
									end
									t0 += 1
								end
								t0 = mem64[stack + frame.found]
								if t0 <u 20 then
									r0 = 15
								else
									// ---- Test D: STUDIO_WS_NORMALS_AOV in Q1 (256..511, 0..255) ----
									addr_stack @a1, frame.vp
									t0 = 256
									mem32[a1 + studio.StudioVp.x] = t0:32
									t0 = 0
									mem32[a1 + studio.StudioVp.y] = t0:32
									a0 = fb
									a2 = 0
									invoke studio.clear_viewport

									addr_stack @a0, frame.desc
									t0 = studio.Workspace.NORMALS_AOV
									mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
									invoke studio.render_pane_workspace

									a0 = mem64[fb + studio.Framebuffer.rgba]
									movi @t0, (128 * 512 + 384) * 4
									t1 = mem32[a0 + t0]
									movi @a2, studio.BG_RGBA
									if t1 == a2 then
										r0 = 16
									else
										// ---- Test E: STUDIO_WS_UV_ATLAS in Q2 (0..255, 256..511) ----
										addr_stack @a1, frame.vp
										t0 = 0
										mem32[a1 + studio.StudioVp.x] = t0:32
										t0 = 256
										mem32[a1 + studio.StudioVp.y] = t0:32
										addr_stack @a0, frame.desc
										t0 = studio.Workspace.UV_ATLAS
										mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
										invoke studio.render_pane_workspace

										// Scan Q2 for UV wire pixels (STUDIO_WIRE_RGBA)
										t0 = 0
										mem64[stack + frame.found] = t0
										t0 = 256
										while t0 <u 512 do
											a1 = 0
											while a1 <u 256 do
												t1 = t0
												t1 <<= 9
												t1 += a1
												t1 <<= 2
												a0 = mem64[fb + studio.Framebuffer.rgba]
												a2 = mem32[a0 + t1]
												movi @a3, studio.WIRE_RGBA
												if a2 == a3 then
													a3 = mem64[stack + frame.found]
													a3 += 1
													mem64[stack + frame.found] = a3
												end
												a1 += 1
											end
											t0 += 1
										end
										t0 = mem64[stack + frame.found]
										if t0 <u 20 then
											r0 = 17
										else
											// ---- Test F: STUDIO_WS_NODE_GRAPH in Q3 (256..511, 256..511) ----
											addr_stack @a1, frame.vp
											t0 = 256
											mem32[a1 + studio.StudioVp.x] = t0:32
											mem32[a1 + studio.StudioVp.y] = t0:32
											addr_stack @a0, frame.desc
											t0 = studio.Workspace.NODE_GRAPH
											mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
											invoke studio.render_pane_workspace

											// Root Scene node is centered at (384, 448) with STUDIO_HDR_BG_RGBA
											a0 = mem64[fb + studio.Framebuffer.rgba]
											movi @t0, (448 * 512 + 384) * 4
											t1 = mem32[a0 + t0]
											movi @a2, studio.HDR_BG_RGBA
											if t1 ~= a2 then
												r0 = 18
											else
												// ---- Test G: STUDIO_WS_TIMELINE in Q3 ----
												addr_stack @a0, frame.desc
												t0 = 500
												mem64[a0 + studio.StudioPaneDesc.param0] = t0
												t0 = 1000
												mem64[a0 + studio.StudioPaneDesc.param1] = t0
												t0 = studio.Workspace.TIMELINE
												mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
												invoke studio.render_pane_workspace

												// Playhead at 50% of track: tx=270, tw=228 -> px=384, ty=384
												a0 = mem64[fb + studio.Framebuffer.rgba]
												movi @t0, (384 * 512 + 384) * 4
												t1 = mem32[a0 + t0]
												movi @a2, studio.ACCENT_RED
												if t1 ~= a2 then
													r0 = 19
												else
													// ---- Test H: STUDIO_WS_DIAGNOSTICS in Q3 ----
													addr_stack @a0, frame.desc
													t0 = 12
													mem64[a0 + studio.StudioPaneDesc.param0] = t0
													t0 = 0
													mem64[a0 + studio.StudioPaneDesc.param1] = t0
													t0 = studio.Workspace.DIAGNOSTICS
													mem32[a0 + studio.StudioPaneDesc.ws_kind] = t0:32
													invoke studio.render_pane_workspace

													// Header bar at (260, 260) must be STUDIO_HDR_BG_RGBA
													a0 = mem64[fb + studio.Framebuffer.rgba]
													movi @t0, (260 * 512 + 260) * 4
													t1 = mem32[a0 + t0]
													movi @a2, studio.HDR_BG_RGBA
													if t1 ~= a2 then
														r0 = 20
													else
														// ---- Test I: Parallel QuadJob with 4 distinct workspaces + focus border ----
														addr @a0, g_qcams
														invoke studio.quad_cams_init

														addr @a0, g_qjob
														a1 = studio.QuadJob.SIZE
														invoke mem.zero
														addr @a0, g_qjob
														mem64[a0 + studio.QuadJob.fb] = fb
														mem64[a0 + studio.QuadJob.arr] = arr
														mem64[a0 + studio.QuadJob.mcnt] = cnt
														addr @t0, g_qcams
														mem64[a0 + studio.QuadJob.qcams] = t0

														addr_stack @a1, frame.cfg
														t0 = studio.Workspace.STUDIO_CLAY
														mem8[a1 + 0] = t0
														t0 = studio.Workspace.WIREFRAME
														mem8[a1 + 1] = t0
														t0 = studio.Workspace.NORMALS_AOV
														mem8[a1 + 2] = t0
														t0 = studio.Workspace.DIAGNOSTICS
														mem8[a1 + 3] = t0
														t0 = 0x0F
														mem8[a1 + studio.QuadWsConfig.dirty_mask] = t0
														t0 = 1
														mem8[a1 + studio.QuadWsConfig.focus_q] = t0
														t0 = 0xFF
														mem8[a1 + studio.QuadWsConfig.solo_q] = t0
														t0 = 0
														mem32[a1 + studio.QuadWsConfig.split_x_q16] = t0:32
														mem32[a1 + studio.QuadWsConfig.split_y_q16] = t0:32
														mem64[a1 + studio.QuadWsConfig.rev_arr4] = t0
														mem64[a1 + studio.QuadWsConfig.rev_cnt4] = t0
														invoke studio.quad_set_workspaces

														addr @a0, g_qjob
														invoke studio.quad_prepare

														i = 0
														while i <u 8 do
															addr @a0, g_qjob
															a1 = i
															invoke studio.quad_run_slice
															i += 1
														end

														addr @a0, g_qjob
														invoke studio.quad_finish

														// Focus border on Q1 top-left corner (256, 0) must be STUDIO_FOCUS_RGBA!
														a0 = mem64[fb + studio.Framebuffer.rgba]
														movi @t0, 256 * 4
														t1 = mem32[a0 + t0]
														movi @a2, studio.FOCUS_RGBA
														if t1 ~= a2 then
															r0 = 21
														else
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
				end
			end
		end
		ret
	end

// test_wave3b(arg0=*StudioFb fb, arg1=**EditMesh arr, arg2=cnt) -> ret0=0 (pass) or 30..49 (fail code)
// Expects fb to contain the freshly rendered 512x512 4-view quad PNG on entry!
align 4
test_wave3b:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vp: u8[16], tmp_arr: u8[16], q: u64, x0: u64, y0: u64, cnt_px: u64, xmin: u64, xmax: u64, err: u64), align 16
			let fb @ abi.s0, arr @ abi.s1, cnt @ abi.s2, py @ abi.s3, px @ abi.s4
			fb = a0
			arr = a1
			cnt = a2

			t0 = 0
			mem64[stack + frame.err] = t0

			// ---- Test J1: Crisp quadrant labels (ISO, FRONT, RIGHT, TOP) present in all 4 top-left corners ----
			mem64[stack + frame.q] = t0
			while t0 <u 4 do
				a0 = 4
				t1 = t0
				t1 &= 1
				if t1 ~= 0 then
					a0 += 256
				end
				mem64[stack + frame.x0] = a0

				a0 = 4
				t1 = t0
				t1 &= 2
				if t1 ~= 0 then
					a0 += 256
				end
				mem64[stack + frame.y0] = a0

				t1 = 0
				mem64[stack + frame.cnt_px] = t1
				py = 0
				while py <u 11 do
					px = 0
					while px <u 36 do
						a0 = mem64[stack + frame.y0]
						a0 += py
						a0 <<= 9
						a1 = mem64[stack + frame.x0]
						a1 += px
						a0 += a1
						a0 <<= 2
						a1 = mem64[fb + studio.Framebuffer.rgba]
						a2 = mem32[a1 + a0]
						movi @a3, studio.LABEL_FG_RGBA
						if a2 == a3 then
							t1 = mem64[stack + frame.cnt_px]
							t1 += 1
							mem64[stack + frame.cnt_px] = t1
						end
						px += 1
					end
					py += 1
				end
				t1 = mem64[stack + frame.cnt_px]
				if t1 <u 20 then
					t1 = 30
					mem64[stack + frame.err] = t1
					t0 = 4
				else
					t0 = mem64[stack + frame.q]
					t0 += 1
					mem64[stack + frame.q] = t0
				end
			end

			// ---- Test J2: Sharp dihedral feature-edge pixels present in ISO quadrant ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				t1 = 0
				mem64[stack + frame.cnt_px] = t1
				py = 16
				while py <u 250 do
					px = 4
					while px <u 250 do
						a0 = py
						a0 <<= 9
						a0 += px
						a0 <<= 2
						a1 = mem64[fb + studio.Framebuffer.rgba]
						a2 = mem32[a1 + a0]
						movi @a3, studio.FEATURE_EDGE_RGBA
						if a2 == a3 then
							t1 = mem64[stack + frame.cnt_px]
							t1 += 1
							mem64[stack + frame.cnt_px] = t1
						end
						px += 1
					end
					py += 1
				end
				t1 = mem64[stack + frame.cnt_px]
				if t1 <u 50 then
					t1 = 31
					mem64[stack + frame.err] = t1
				end
			end

			// ---- Test K: Cavity SSAO-lite darkening inside concave hole + symmetric top-left silhouette ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				addr_stack @a1, frame.vp
				t0 = 0
				mem32[a1 + studio.StudioVp.x] = t0:32
				mem32[a1 + studio.StudioVp.y] = t0:32
				t0 = 256
				mem32[a1 + studio.StudioVp.w] = t0:32
				mem32[a1 + studio.StudioVp.h] = t0:32
				a0 = fb
				a2 = 0
				invoke studio.clear_viewport

				// K1: Concave hole at (80, 80) at depth 5,000,000 surrounded by 8 closer rim neighbors at 4,500,000
				py = 79
				while py <=u 81 do
					px = 79
					while px <=u 81 do
						a0 = py
						a0 <<= 9
						a0 += px
						a0 <<= 2
						a1 = mem64[fb + studio.Framebuffer.rgba]
						movi @a2, 0xFFC0C0C0
						mem32[a1 + a0] = a2:32
						a1 = mem64[fb + studio.Framebuffer.zbuf]
						movi @a2, 4500000
						mem32[a1 + a0] = a2:32
						px += 1
					end
					py += 1
				end
				a1 = mem64[fb + studio.Framebuffer.zbuf]
				movi @a0, (80 * 512 + 80) * 4
				movi @a2, 5000000
				mem32[a1 + a0] = a2:32

				// K2: Open flat patch at (120, 80) at uniform depth 5,000,000 (must stay 0xFFC0C0C0!)
				py = 79
				while py <=u 81 do
					px = 119
					while px <=u 121 do
						a0 = py
						a0 <<= 9
						a0 += px
						a0 <<= 2
						a1 = mem64[fb + studio.Framebuffer.rgba]
						movi @a2, 0xFFC0C0C0
						mem32[a1 + a0] = a2:32
						a1 = mem64[fb + studio.Framebuffer.zbuf]
						movi @a2, 5000000
						mem32[a1 + a0] = a2:32
						px += 1
					end
					py += 1
				end

				// K3: Top-left-only silhouette at (40, 40) (right/bottom/BR neighbors same depth, top/left are Z_FAR!)
				py = 40
				while py <=u 41 do
					px = 40
					while px <=u 41 do
						a0 = py
						a0 <<= 9
						a0 += px
						a0 <<= 2
						a1 = mem64[fb + studio.Framebuffer.rgba]
						movi @a2, 0xFF808080
						mem32[a1 + a0] = a2:32
						a1 = mem64[fb + studio.Framebuffer.zbuf]
						a2 = 1000
						mem32[a1 + a0] = a2:32
						px += 1
					end
					py += 1
				end

				a0 = fb
				addr_stack @a1, frame.vp
				invoke studio.edge_pass_viewport

				// Check K1: (80, 80) R channel darkened from 192 -> 126 ((192 * (256 - 88)) >> 8)
				a1 = mem64[fb + studio.Framebuffer.rgba]
				movi @a0, (80 * 512 + 80) * 4
				t0 = mem32[a1 + a0]
				t0 &= 0xFF
				if t0 >=u 160 then
					t1 = 32
					mem64[stack + frame.err] = t1
				elseif t0 <=u 100 then
					t1 = 33
					mem64[stack + frame.err] = t1
				end

				// Check K2: (120, 80) flat open pixel untouched (0xFFC0C0C0)
				t0 = mem64[stack + frame.err]
				if t0 == 0 then
					movi @a0, (80 * 512 + 120) * 4
					t0 = mem32[a1 + a0]
					movi @t1, 0xFFC0C0C0
					if t0 ~= t1 then
						t1 = 34
						mem64[stack + frame.err] = t1
					end
				end

				// Check K3: (40, 40) top-left silhouette darkened symmetrically to 0xFF404040
				t0 = mem64[stack + frame.err]
				if t0 == 0 then
					movi @a0, (40 * 512 + 40) * 4
					t0 = mem32[a1 + a0]
					movi @t1, 0xFF404040
					if t0 ~= t1 then
						t1 = 35
						mem64[stack + frame.err] = t1
					end
				end
			end

			// ---- Test L: ViewPreset.BACK and ViewPreset.LEFT render valid non-empty PNGs ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = fb
				a1 = arr
				a2 = cnt
				a3 = studio.ViewPreset.BACK
				invoke studio.render_single_png
				if r1 ~= 0 then
					t1 = 36
					mem64[stack + frame.err] = t1
				elseif r0 <u 100 then
					t1 = 37
					mem64[stack + frame.err] = t1
				else
					a0 = mem64[fb + studio.Framebuffer.png_out]
					t0 = mem32[a0]
					movi @t1, 0x474E5089
					if t0 ~= t1 then
						t1 = 38
						mem64[stack + frame.err] = t1
					else
						a0 = mem64[fb + studio.Framebuffer.rgba]
						movi @a1, (256 * 512 + 256) * 4
						t0 = mem32[a0 + a1]
						movi @t1, studio.BG_RGBA
						if t0 == t1 then
							t1 = 39
							mem64[stack + frame.err] = t1
						end
					end
				end
			end

			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = fb
				a1 = arr
				a2 = cnt
				a3 = studio.ViewPreset.LEFT
				invoke studio.render_single_png
				if r1 ~= 0 then
					t1 = 40
					mem64[stack + frame.err] = t1
				elseif r0 <u 100 then
					t1 = 41
					mem64[stack + frame.err] = t1
				else
					a0 = mem64[fb + studio.Framebuffer.png_out]
					t0 = mem32[a0]
					movi @t1, 0x474E5089
					if t0 ~= t1 then
						t1 = 42
						mem64[stack + frame.err] = t1
					else
						a0 = mem64[fb + studio.Framebuffer.rgba]
						movi @a1, (256 * 512 + 256) * 4
						t0 = mem32[a0 + a1]
						movi @t1, studio.BG_RGBA
						if t0 == t1 then
							t1 = 43
							mem64[stack + frame.err] = t1
						end
					end
				end
			end

			// ---- Test M: Translucent mesh (alpha=128) blends over opaque mesh behind it ----
			// Put translucent blue box FIRST in arr[0] and opaque red box SECOND in arr[1] to verify 2-pass ordering!
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				addr @a0, g_tmesh_a
				movi @a1, fm.F64_TWO
				movi @a2, fm.F64_TWO
				movi @a3, fm.F64_TWO
				invoke em.make_box
				if r0 ~= 0 then
					t1 = 44
					mem64[stack + frame.err] = t1
				else
					addr @a0, g_tmesh_b
					movi @a1, fm.F64_TWO
					movi @a2, fm.F64_TWO
					movi @a3, fm.F64_TWO
					invoke em.make_box
					if r0 ~= 0 then
						addr @a0, g_tmesh_a
						invoke em.free
						t1 = 45
						mem64[stack + frame.err] = t1
					else
						// Translucent blue front box at y = -2.0 (R=32, G=32, B=224, A=128 -> 0x80E02020)
						addr @a0, g_tmesh_a
						movi @t0, 0x80E02020
						mem32[a0 + abi0.EditMesh.mat_rgba] = t0:32
						a1 = 0
						movi @a2, 0xC000000000000000    // -2.0
						a3 = 0
						invoke em.move

						// Opaque red back box at y = +2.0 (R=224, G=32, B=32, A=255 -> 0xFF2020E0)
						addr @a0, g_tmesh_b
						movi @t0, 0xFF2020E0
						mem32[a0 + abi0.EditMesh.mat_rgba] = t0:32
						a1 = 0
						movi @a2, fm.F64_TWO            // +2.0
						a3 = 0
						invoke em.move

						addr_stack @a1, frame.tmp_arr
						addr @t0, g_tmesh_a
						mem64[a1 + 0] = t0
						addr @t0, g_tmesh_b
						mem64[a1 + 8] = t0

						a0 = fb
						a2 = 2
						a3 = studio.ViewPreset.FRONT
						invoke studio.render_single_png

						// Inspect center pixel (256, 256): both R and B must be strictly blended between fg and bg!
						a0 = mem64[fb + studio.Framebuffer.rgba]
						movi @a1, (256 * 512 + 256) * 4
						t0 = mem32[a0 + a1]
						a2 = t0
						a2 &= 0xFF                      // R
						a3 = t0
						a3 >>= 16
						a3 &= 0xFF                      // B

						if a2 <=u 35 then
							t1 = 46
							mem64[stack + frame.err] = t1
						elseif a2 >=u 190 then
							t1 = 46
							mem64[stack + frame.err] = t1
						elseif a3 <=u 40 then
							t1 = 47
							mem64[stack + frame.err] = t1
						elseif a3 >=u 200 then
							t1 = 47
							mem64[stack + frame.err] = t1
						end

						addr @a0, g_tmesh_b
						invoke em.free
						addr @a0, g_tmesh_a
						invoke em.free
					end
				end
			end

			// ---- Test N: Elongated bar box(10, 1, 1) fills > 70% of viewport width under tight 2D framing ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				addr @a0, g_tmesh_a
				movi @a1, 0x4024000000000000        // 10.0
				movi @a2, fm.F64_ONE
				movi @a3, fm.F64_ONE
				invoke em.make_box
				if r0 ~= 0 then
					t1 = 48
					mem64[stack + frame.err] = t1
				else
					addr_stack @a1, frame.tmp_arr
					addr @t0, g_tmesh_a
					mem64[a1 + 0] = t0

					// N1: FRONT view width > 70% (> 358 of 512 px)
					a0 = fb
					a2 = 1
					a3 = studio.ViewPreset.FRONT
					invoke studio.render_single_png

					t0 = 512
					mem64[stack + frame.xmin] = t0
					t0 = 0
					mem64[stack + frame.xmax] = t0
					py = 0
					while py <u 512 do
						px = 0
						while px <u 512 do
							a0 = py
							a0 <<= 9
							a0 += px
							a0 <<= 2
							a1 = mem64[fb + studio.Framebuffer.rgba]
							a2 = mem32[a1 + a0]
							movi @a3, studio.BG_RGBA
							if a2 ~= a3 then
								t0 = mem64[stack + frame.xmin]
								if px <u t0 then
									mem64[stack + frame.xmin] = px
								end
								t0 = mem64[stack + frame.xmax]
								if px >u t0 then
									mem64[stack + frame.xmax] = px
								end
							end
							px += 1
						end
						py += 1
					end

					t0 = mem64[stack + frame.xmax]
					t1 = mem64[stack + frame.xmin]
					if t0 <=u t1 then
						t1 = 49
						mem64[stack + frame.err] = t1
					else
						t0 -= t1
						t0 += 1
						if t0 <=u 358 then
							t1 = 49
							mem64[stack + frame.err] = t1
						end
					end

					// N2: ISO view width > 70% (> 358 of 512 px; old 3D sphere framing was only ~64%!)
					t0 = mem64[stack + frame.err]
					if t0 == 0 then
						a0 = fb
						addr_stack @a1, frame.tmp_arr
						a2 = 1
						a3 = studio.ViewPreset.ISO
						invoke studio.render_single_png

						t0 = 512
						mem64[stack + frame.xmin] = t0
						t0 = 0
						mem64[stack + frame.xmax] = t0
						py = 0
						while py <u 512 do
							px = 0
							while px <u 512 do
								a0 = py
								a0 <<= 9
								a0 += px
								a0 <<= 2
								a1 = mem64[fb + studio.Framebuffer.rgba]
								a2 = mem32[a1 + a0]
								movi @a3, studio.BG_RGBA
								if a2 ~= a3 then
									t0 = mem64[stack + frame.xmin]
									if px <u t0 then
										mem64[stack + frame.xmin] = px
									end
									t0 = mem64[stack + frame.xmax]
									if px >u t0 then
										mem64[stack + frame.xmax] = px
									end
								end
								px += 1
							end
							py += 1
						end

						t0 = mem64[stack + frame.xmax]
						t1 = mem64[stack + frame.xmin]
						if t0 <=u t1 then
							t1 = 50
							mem64[stack + frame.err] = t1
						else
							t0 -= t1
							t0 += 1
							if t0 <=u 358 then
								t1 = 50
								mem64[stack + frame.err] = t1
							end
						end
					end

					addr @a0, g_tmesh_a
					invoke em.free
				end
			end

			r0 = mem64[stack + frame.err]
		end
		ret
	end

emit mem.text
emit smem.text
emit linux.text
emit vm.text
emit os_fs.text
emit mops.text
emit fb.text
emit m3d.text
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
s_pass:     byte "PASS: test_studio (512x512 4-view PNG + quad labels + sharp dihedral edges + 8-nb silhouette/SSAO + BACK/LEFT + translucent alpha + tight 2D framing + workspaces + 8-worker QuadJob)\n"
s_pass_end:
	emit def.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_fb:       reserve studio.Framebuffer, align=8
g_box:      reserve abi0.EditMesh, align=8
g_cyl:      reserve abi0.EditMesh, align=8
g_tmesh_a:  reserve abi0.EditMesh, align=8
g_tmesh_b:  reserve abi0.EditMesh, align=8
g_mesh_arr: reserve u64[4], align=8
g_qcams:    reserve u8[256], align=8
g_qjob:     reserve studio.QuadJob, align=8
mem_end:
end
