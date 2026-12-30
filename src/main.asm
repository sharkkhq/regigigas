// src/main.asm — Regigigas Standalone Dual-Arch 3-Segment W^X ELF64 Binary
// Targets: sysv_x64 & aapcs64 (100% pure Sapphire assembly & Hydro, zero libc, strict RX + RO + RW ELF64)
// Subcommands:
//   regigigas --version
//   regigigas spec
//   regigigas eval "<script>" [--out file.png|file.obj|file.stl|file.glb]
//   regigigas mcp

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/abi/linux.asm" as sys
import "std/mem.hydro" as mem
import "std/mem_simd.hydro" as smem
import "std/str.hydro" as strings
import "std/algo.hydro" as algo
import "std/io.asm" as io
import "std/alloc/slab.asm" as slab
import "std/ds/seqlock.hydro" as seqlock
import "std/ds/spsc.hydro" as spsc
import "std/ds/bytebuf.asm" as bb
import "std/math/f16.hydro" as f16
import "std/math/math3d_f64.hydro" as m3d
import "std/fmt.hydro" as fmt
import "std/fmt_float.hydro" as ff
import "std/parse.hydro" as prs
import "std/json.hydro" as js
import "std/enc/codec.hydro" as codec
import "std/compress/deflate.hydro" as def
import "std/compress/lz4.hydro" as lz4
import "std/compress/zstd.hydro" as zstd
import "std/compress/corphish.hydro" as corphish
import "std/video/gif_anim.hydro" as gif_anim
import "std/video/y4m.hydro" as y4m
import "std/image/jpeg_core.hydro" as gjpeg
import "std/bifrost/bifrost.asm" as bf
import "std/bifrost/drivers/cpu.asm" as cpu_drv
import "std/font/font5x7.hydro" as f57
import "std/parse/riff.hydro" as riff
import "std/parse/tiff_ifd.hydro" as itif
import "std/image/pixel.hydro" as ipx
import "std/image/vp8.hydro" as ivp8
import "std/image/png.hydro" as ipng
import "std/image/jpeg.hydro" as ijpeg
import "std/image/webp.hydro" as iwebp
import "std/image/bmp.hydro" as ibmp
import "std/image/tga.hydro" as itga
import "std/image/qoi.hydro" as iqoi
import "std/crypto/blake3.hydro" as blake3
import "std/hash/crc32c.hydro" as crc32c
import "std/storage/wal.asm" as wal
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/os/fs.asm" as os_fs
import "std/os/proc.asm" as proc
import "std/os/epoll_linux.asm" as epl
import "std/os/thread_linux.asm" as thr
import "std/os/wayland.asm" as wayland
import "std/os/x11.asm" as x11c
import "std/os/linux_window.asm" as lwin
import "std/net/http.hydro" as http
import "std/net/dns.hydro" as dns
import "std/net/ws.hydro" as ws
import "std/os/net.asm" as net
import "std/cli.hydro" as cli

import "l2_core/f64_ops.asm" as fm
import "l2_core/store.asm" as store
import "l2_core/eval_graph.asm" as eg
import "l2_core/edit_mesh.asm" as em
import "std/math/f64_bits.hydro" as fb
import "std/math/noise.hydro" as noise
import "l2_core/modeling_ops.hydro" as cad_ops
import "l2_core/csg_fast.hydro" as csg_fast
import "l2_core/csg.asm" as csg
import "l2_core/brick_tree.asm" as bt
import "l3_domain/tape_verify.asm" as tv
import "l3_domain/sdf/field.asm" as sdf
import "l3_domain/sdf/mesh_sdf.asm" as msdf
import "l3_domain/sdf/grid_sdf.asm" as gsdf
import "l3_domain/sdf/to_mesh.asm" as tm
import "std/math/ops.hydro" as mops
import "l3_domain/remesh.asm" as rm
import "l3_domain/sculpt/sculpt.asm" as sc
import "l3_domain/uv/uv.asm" as uv
import "l3_domain/rig/armature.asm" as rig
import "l3_domain/rig/constraints.asm" as con
import "l3_domain/anim/animation.asm" as anim
import "l3_domain/sdf/warp_cage.asm" as wc
import "l3_domain/physics/rigid_sdf.asm" as phys
import "l3_domain/physics/soft_cloth.asm" as cloth
import "l3_domain/physics/fluid_vol.asm" as fvol
import "l3_domain/drawing/drawing.asm" as drw
import "l3_domain/sequencer/sequencer.asm" as seq
import "l3_domain/tracking/tracking.asm" as trk
import "l3_domain/graph.asm" as ng
import "l3_domain/modifiers.asm" as mods
import "l4_render/studio.asm" as studio
import "l4_render/bifrost_studio.asm" as bstudio
import "l4_render/core/render_core.asm" as rc
import "l4_render/compositor/compositor.asm" as comp
import "l4_render/path_trace/scene_bvh.asm" as bvh
import "std/scene/env_sky.hydro" as env_sky
import "l4_render/path_trace/pt_fast.hydro" as pt_fast
import "l4_render/path_trace/pt_shading.hydro" as pt_sh
import "l4_render/path_trace/integrator.asm" as pt
import "l5_lang/eval.asm" as ev
import "l5_lang/topics_data.asm" as tdata
import "l5_lang/topics.asm" as topics
import "l6_io/io_util.asm" as iou
import "l6_io/export.asm" as exp
import "l6_io/codec_vox.asm" as vox
import "l6_io/codec_extra.asm" as extio
import "l6_io/codec_step.asm" as step
import "l6_io/import_mesh.asm" as imesh
import "l6_io/codec/blend.asm" as blnd
import "l6_io/codec/usd_scene.asm" as usdc
import "l6_io/codec/image_io.asm" as imgio
import "l6_io/png_downscale.hydro" as pngds
import "l6_io/anim_export.hydro" as animx
import "l6_io/glb_scene.hydro" as glbs
import "std/scene/model.hydro" as model_core
import "std/scene/model_mat.hydro" as model_mat
import "std/scene/model_text.hydro" as model_text
import "std/image/texture.hydro" as tex_core
import "std/image/texture_mip.hydro" as tex_mip
import "std/image/texture_codec.hydro" as tex_codec
import "std/storage/pack.hydro" as pack_core
import "l6_io/codec_model.hydro" as cmod
import "l6_io/codec_texture.hydro" as ctex
import "l6_io/codec_dds.hydro" as cdds
import "l6_io/codec_pack.hydro" as cpack
import "l6_io/asset_cli.hydro" as acli
import "l6_io/asset_inspect.hydro" as ainsp
import "l7_runtime/mcp_args.hydro" as margs
import "l6_io/import_glb.asm" as iglb
import "l6_io/anim_glb.asm" as aglb
import "l7_runtime/wal_intent.asm" as wiw
import "l7_runtime/preview/events.asm" as pev
import "l7_runtime/preview/browser.asm" as brw
import "l7_runtime/preview/window.asm" as nwin
import "l7_runtime/mcp.asm" as mcp
import "l7_runtime/project.hydro" as proj
import "l7_runtime/project_cli.hydro" as pcli

// Pin ThreadCtx pointer across both architectures (reserves abi.s5)
pin rt @ sysv_x64:r15, aapcs64:x28

// ---- 3-Segment Strict W^X ELF64 Header (288 B: Ehdr + RX + RO + RW + NX-Stack) ----
ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

// ---- Contracts ----
contract _load_cli_script
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 512
	stack_net 0
end

contract _collect_out_flags
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract _cli_spec
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 4864
	stack_net 0
end

contract run_main
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, rt, flags
	stack_max 18432
	stack_net 0
end

// ---- Entrypoint ----
align 16
emit elf_exe.start_main(entry_fn=run_main)

// ---- CLI Helper: Load script from "-" (stdin), existing file path, or inline string ----
// _load_cli_script(arg0=arg_cstr, arg1=*u64 out_len, arg2=*u64 out_map_sz) -> ret0=buf_ptr (0 on OOM)
align 4
_load_cli_script:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(fd_v: i64, buf_p: u64, map_sz: u64, off_v: u64, is_dir: u64), align 16
			let arg_s @ abi.s0, out_len_p @ abi.s1, out_map_p @ abi.s2, cap @ abi.s3, fd @ abi.s4
			arg_s = a0
			out_len_p = a1
			out_map_p = a2
			t0 = 0
			mem64[out_len_p] = t0
			mem64[out_map_p] = t0
			mem64[stack + frame.is_dir] = t0

			// 1. Check exact "-" -> read from stdin (fd=0)
			a0 = arg_s
			addr @a1, s_dash
			invoke strings.eq
			if r0 ~= 0 then
				movi @cap, 1048576              // 1 MiB stdin script buffer
				a0 = cap
				invoke vm.alloc_rw
				if r0 == 0 then
					r0 = 0
				else
					mem64[stack + frame.buf_p] = r0
					mem64[stack + frame.map_sz] = cap
					t0 = 0
					mem64[stack + frame.off_v] = t0
					while t0 <u cap do
						a0 = 0
						a1 = mem64[stack + frame.buf_p]
						a1 += t0
						a2 = cap
						a2 -= t0
						invoke linux.read
						if r0 >s 0 then
							t0 = mem64[stack + frame.off_v]
							t0 += r0
							mem64[stack + frame.off_v] = t0
						elseif r0 == 0 then
							break
						else
							t1 = -sys.EINTR
							if r0 ~= t1 then
								break
							end
							t0 = mem64[stack + frame.off_v]
						end
					end
					t0 = mem64[stack + frame.off_v]
					mem64[out_len_p] = t0
					t0 = mem64[stack + frame.map_sz]
					mem64[out_map_p] = t0
					r0 = mem64[stack + frame.buf_p]
				end
			else
				// 2. Try opening arg_s as a readable file; if it fails (or is a directory), treat as inline script
				a0 = sys.AT_FDCWD
				a1 = arg_s
				movi @a2, sys.O_RDONLY | sys.O_CLOEXEC
				a3 = 0
				invoke linux.openat
				if r0 <s 0 then
					a0 = arg_s
					invoke strings.len
					mem64[out_len_p] = r0
					t0 = 0
					mem64[out_map_p] = t0
					r0 = arg_s
				else
					fd = r0
					mem64[stack + frame.fd_v] = fd

					// Determine buffer size via SEEK_END (fallback to 1 MiB for pipes/FIFOs)
					a0 = fd
					a1 = 0
					a2 = sys.SEEK_END
					invoke os_fs.seek
					if r0 >=s 0 then
						cap = r0
						a0 = fd
						a1 = 0
						a2 = sys.SEEK_SET
						invoke os_fs.seek
						movi @t0, 4096
						if cap <u t0 then
							cap = t0
						else
							cap += 4095
							movi @t0, 0xFFFFFFFFFFFFF000
							cap &= t0
						end
						movi @t0, 67108864              // 64 MiB safety ceiling
						if cap >u t0 then
							cap = t0
						end
					else
						movi @cap, 1048576
					end

					a0 = cap
					invoke vm.alloc_rw
					if r0 == 0 then
						a0 = fd
						invoke linux.close
						r0 = 0
					else
						mem64[stack + frame.buf_p] = r0
						mem64[stack + frame.map_sz] = cap
						t0 = 0
						mem64[stack + frame.off_v] = t0
						while t0 <u cap do
							a0 = fd
							a1 = mem64[stack + frame.buf_p]
							a1 += t0
							a2 = cap
							a2 -= t0
							invoke linux.read
							if r0 >s 0 then
								t0 = mem64[stack + frame.off_v]
								t0 += r0
								mem64[stack + frame.off_v] = t0
							elseif r0 == 0 then
								break
							else
								t1 = -sys.EINTR
								if r0 == t1 then
									t0 = mem64[stack + frame.off_v]
								else
									t1 = -sys.EISDIR
									if r0 == t1 then
										t1 = 1
										mem64[stack + frame.is_dir] = t1
									end
									break
								end
							end
						end
						a0 = fd
						invoke linux.close

						t0 = mem64[stack + frame.is_dir]
						if t0 ~= 0 then
							// Path was a directory (e.g. "."); free buffer and fall back to inline string
							a0 = mem64[stack + frame.buf_p]
							a1 = mem64[stack + frame.map_sz]
							invoke vm.free
							a0 = arg_s
							invoke strings.len
							mem64[out_len_p] = r0
							t0 = 0
							mem64[out_map_p] = t0
							r0 = arg_s
						else
							t0 = mem64[stack + frame.off_v]
							mem64[out_len_p] = t0
							t0 = mem64[stack + frame.map_sz]
							mem64[out_map_p] = t0
							r0 = mem64[stack + frame.buf_p]
						end
					end
				end
			end
		end
		ret
	end

// ---- CLI Helper: Collect ALL repeatable --out <path> and --out=<path> arguments ----
// _collect_out_flags(arg0=argc, arg1=argv, arg2=*u64 out_ptrs, arg3=max_out) -> ret0=count
align 4
_collect_out_flags:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(idx: u64, cur_s: u64), align 16
			let argc @ abi.s0, argv @ abi.s1, out_arr @ abi.s2, max_o @ abi.s3, cnt @ abi.s4
			argc = a0
			argv = a1
			out_arr = a2
			max_o = a3
			cnt = 0

			t0 = 2
			mem64[stack + frame.idx] = t0
			while t0 <u argc do
				t1 = t0
				t1 <<= 3
				a0 = mem64[argv + t1]
				if a0 == 0 then
					break
				end
				mem64[stack + frame.cur_s] = a0
				addr @a1, s_end_opts
				invoke strings.eq
				if r0 ~= 0 then
					break
				end

				a0 = mem64[stack + frame.cur_s]
				addr @a1, s_flag_out
				invoke strings.eq
				if r0 ~= 0 then
					t0 = mem64[stack + frame.idx]
					t0 += 1
					if t0 <u argc then
						if cnt <u max_o then
							t1 = t0
							t1 <<= 3
							a0 = mem64[argv + t1]
							t1 = cnt
							t1 <<= 3
							mem64[out_arr + t1] = a0
							cnt += 1
						end
						t0 += 1
					end
					mem64[stack + frame.idx] = t0
				else
					a0 = mem64[stack + frame.cur_s]
					invoke strings.len
					if r0 >u 6 then
						a0 = mem64[stack + frame.cur_s]
						addr @a1, s_flag_out_eq
						a2 = 6
						invoke mem.eq
						if r0 ~= 0 then
							if cnt <u max_o then
								a0 = mem64[stack + frame.cur_s]
								a0 += 6
								t1 = cnt
								t1 <<= 3
								mem64[out_arr + t1] = a0
								cnt += 1
							end
						end
					end
					t0 = mem64[stack + frame.idx]
					t0 += 1
					mem64[stack + frame.idx] = t0
				end
				t0 = mem64[stack + frame.idx]
			end
			r0 = cnt
		end
		ret
	end

// ---- CLI Helper: `regigigas spec [--gbnf | --topic <t> [--page <p>]]` ----
// _cli_spec(arg0=argc, arg1=argv) -> ret0=exit_code
align 4
_cli_spec:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(page_p: u64, page_l: u64, nl: u8[8], rc: u64), align 16
			let argc @ abi.s0, argv @ abi.s1, topic_p @ abi.s2, topic_l @ abi.s3, tbuf @ abi.s4
			argc = a0
			argv = a1

			a0 = argc
			a1 = argv
			addr @a2, s_flag_gbnf
			invoke cli.has_flag
			if r0 ~= 0 then
				a0 = 1
				addr @a1, s_gbnf_grammar
				addr @a2, s_gbnf_grammar_end
				a2 -= a1
				invoke linux.write_all
				r0 = 0
			else
				a0 = argc
				a1 = argv
				addr @a2, s_flag_topic
				invoke cli.find_flag
				if r0 == 0 then
					a0 = 1
					addr @a1, s_cold_spec
					addr @a2, s_cold_spec_end
					a2 -= a1
					invoke linux.write_all
					r0 = 0
				else
					topic_p = r0
					a0 = topic_p
					invoke strings.len
					topic_l = r0

					t0 = 0
					mem64[stack + frame.page_p] = t0
					mem64[stack + frame.page_l] = t0
					a0 = argc
					a1 = argv
					addr @a2, s_flag_page
					invoke cli.find_flag
					if r0 ~= 0 then
						mem64[stack + frame.page_p] = r0
						a0 := r0
						invoke strings.len
						mem64[stack + frame.page_l] = r0
					end

					movi @a0, 4096
					invoke vm.alloc_rw
					if r0 == 0 then
						a0 = 2
						addr @a1, s_err_init
						addr @a2, s_err_init_end
						a2 -= a1
						invoke linux.write_all
						r0 = 1
					else
						tbuf = r0
						a0 = topic_p
						a1 = topic_l
						a2 = mem64[stack + frame.page_p]
						a3 = mem64[stack + frame.page_l]
						a4 = tbuf
						movi @a5, 4096
						invoke topics.lookup
						if r0 ~= 0 then
							a2 := r1
							a1 = r0
							a0 = 1
							invoke linux.write_all
							t0 = 10
							mem8[stack + frame.nl] = t0
							a0 = 1
							addr_stack @a1, frame.nl
							a2 = 1
							invoke linux.write_all
							t0 = 0
							mem64[stack + frame.rc] = t0
						else
							a0 = 2
							addr @a1, s_err_spec_topic
							addr @a2, s_err_spec_topic_end
							a2 -= a1
							invoke linux.write_all
							t0 = 1
							mem64[stack + frame.rc] = t0
						end
						a0 = tbuf
						movi @a1, 4096
						invoke vm.free
						r0 = mem64[stack + frame.rc]
					end
				end
			end
		end
		ret
	end

// ---- Main Dispatcher ----
align 4
run_main:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(out_ptrs: u64[64], out_cnt: u64, src_map_sz: u64, http_on: u64, http_port: u64, tok_p: u64, tok_l: u64, envp_v: u64, win_on: u64, keep_open: u64, log_p: u64), align 16
			let argc @ abi.s0, argv @ abi.s1, srcp @ abi.s2, srcl @ abi.s3
			argc = a0
			argv = a1
			mem64[stack + frame.envp_v] = a2

			// Pin ThreadCtx in rt (r15 / x28) and detect runtime page_size via AT_PAGESZ
			addr @t0, thread_context
			rt = t0
			a0 = mem64[stack + frame.envp_v]
			a1 = sys.AT_PAGESZ
			invoke os_fs.auxv_get
			if r1 == 0 then
				r0 = 4096
			elseif r0 == 0 then
				r0 = 4096
			end
			mem64[rt + abi0.ThreadContext.page_size] = r0

			if argc <u 2 then
				a0 = 1
				addr @a1, s_usage
				addr @a2, s_usage_end
				a2 -= a1
				invoke linux.write_all
				r0 = 0
			else
				// Check --help / -h first (stdout, exit 0)
				a0 = argc
				a1 = argv
				addr @a2, s_flag_help
				invoke cli.has_flag
				if r0 == 0 then
					a0 = argc
					a1 = argv
					addr @a2, s_flag_h
					invoke cli.has_flag
				end
				if r0 ~= 0 then
					a0 = 1
					addr @a1, s_usage
					addr @a2, s_usage_end
					a2 -= a1
					invoke linux.write_all
					r0 = 0
				else
					a0 = argc
					a1 = argv
					addr @a2, s_flag_version
					invoke cli.has_flag
					if r0 ~= 0 then
						a0 = 1
						addr @a1, s_version
						addr @a2, s_version_end
						a2 -= a1
						invoke linux.write_all
						r0 = 0
					else
						a0 = mem64[argv + 8]
						addr @a1, s_cmd_spec
						invoke strings.eq
						if r0 ~= 0 then
							a0 = argc
							a1 = argv
							invoke _cli_spec
						else
							a0 = mem64[argv + 8]
							addr @a1, s_cmd_mcp
							invoke strings.eq
							if r0 ~= 0 then
								addr @a0, mcp_server
								a1 = mem64[rt + abi0.ThreadContext.page_size]
								invoke mcp.init
								if r0 ~= 0 then
									a0 = 2
									addr @a1, s_err_init
									addr @a2, s_err_init_end
									a2 -= a1
									invoke linux.write_all
									r0 = 1
								else
									// Optional --log <path>, --preview, --preview-http <port>, --preview-token <tok>, --keep-open
									t0 = 0
									mem64[stack + frame.http_on] = t0
									mem64[stack + frame.win_on] = t0
									mem64[stack + frame.http_port] = t0
									mem64[stack + frame.tok_p] = t0
									mem64[stack + frame.tok_l] = t0
									mem64[stack + frame.keep_open] = t0
									mem64[stack + frame.log_p] = t0

									a0 = argc
									a1 = argv
									addr @a2, s_flag_log
									invoke cli.find_flag
									if r0 ~= 0 then
										mem64[stack + frame.log_p] = r0
										a0 := r0
										invoke strings.len
										a2 = r0
										addr @a0, mcp_server
										a1 = mem64[stack + frame.log_p]
										invoke mcp.set_log_path
										if r0 ~= 0 then
											a0 = 2
											addr @a1, s_err_log_open
											addr @a2, s_err_log_open_end
											a2 -= a1
											invoke linux.write_all
											addr @a0, mcp_server
											invoke mcp.destroy
											r0 = 1
											t0 = 1
											mem64[stack + frame.log_p] = t0
										else
											t0 = 0
											mem64[stack + frame.log_p] = t0
										end
									end

									t0 = mem64[stack + frame.log_p]
									if t0 ~= 0 then
										r0 = 1
									else
										a0 = argc
										a1 = argv
										addr @a2, s_flag_keep_open
										invoke cli.has_flag
										if r0 ~= 0 then
											t0 = 1
											mem64[stack + frame.keep_open] = t0
										end

										a0 = argc
										a1 = argv
										addr @a2, s_flag_preview_win
										invoke cli.has_flag
										if r0 ~= 0 then
											a0 = argc
											a1 = argv
											addr @a2, s_flag_preset
											invoke cli.find_flag
											if r0 ~= 0 then
												srcp = r0
												a0 = srcp
												invoke strings.len
												a1 = srcp
												a1 += r0
												a0 = srcp
												invoke prs.scan_u32
												if r0 ~= 0 then
													addr @a0, native_preview
													a1 := r1
													invoke nwin.set_init_preset
												end
											end
											addr @a0, native_preview
											addr @a1, mcp_server
											addr @a2, mcp_server
											a2 += mcp.McpServer.bus
											a3 = mem64[stack + frame.envp_v]
											invoke nwin.start
											if r0 == 0 then
												t0 = 1
												mem64[stack + frame.win_on] = t0
											else
												a0 = 2
												addr @a1, s_err_preview_win
												addr @a2, s_err_preview_win_end
												a2 -= a1
												invoke linux.write_all
											end
										end

										a0 = argc
										a1 = argv
										addr @a2, s_flag_preview_http
										invoke cli.find_flag
										if r0 ~= 0 then
											srcp = r0
											a0 = srcp
											invoke strings.len
											a1 = srcp
											a1 += r0
											a0 = srcp
											invoke prs.scan_u32
											if r0 ~= 0 then
												mem64[stack + frame.http_port] = r1
											end
											a0 = argc
											a1 = argv
											addr @a2, s_flag_preview_tok
											invoke cli.find_flag
											if r0 ~= 0 then
												mem64[stack + frame.tok_p] = r0
												a0 := r0
												invoke strings.len
												mem64[stack + frame.tok_l] = r0
											end
											addr @a0, browser_preview
											addr @a1, mcp_server
											addr @a2, mcp_server
											a2 += mcp.McpServer.bus
											a3 = mem64[stack + frame.http_port]
											a4 = mem64[stack + frame.tok_p]
											a5 = mem64[stack + frame.tok_l]
											invoke brw.start
											if r0 == 0 then
												t0 = 1
												mem64[stack + frame.http_on] = t0
											else
												a0 = 2
												addr @a1, s_err_preview_http
												addr @a2, s_err_preview_http_end
												a2 -= a1
												invoke linux.write_all
											end
										end

										addr @a0, mcp_server
										invoke mcp.run_stdio

										// If --keep-open was set, keep the live preview alive until closed / interrupted!
										t0 = mem64[stack + frame.keep_open]
										if t0 ~= 0 then
											t0 = mem64[stack + frame.win_on]
											if t0 ~= 0 then
												addr @a0, native_preview
												invoke nwin.wait_close
											else
												t0 = mem64[stack + frame.http_on]
												if t0 ~= 0 then
													addr @a0, browser_preview
													a0 += brw.BrowserPreview.ctid
													invoke thr.join
												end
											end
										end

										// Strict shutdown ordering: join ALL preview threads & release ALL leases BEFORE store_destroy!
										t0 = mem64[stack + frame.win_on]
										if t0 ~= 0 then
											addr @a0, native_preview
											invoke nwin.stop
										end
										t0 = mem64[stack + frame.http_on]
										if t0 ~= 0 then
											addr @a0, browser_preview
											invoke brw.stop
										end
										addr @a0, mcp_server
										invoke mcp.destroy
										r0 = 0
									end
								end
							else
								a0 = mem64[argv + 8]
								addr @a1, s_cmd_eval
								invoke strings.eq
								if r0 ~= 0 then
									if argc <u 3 then
										a0 = 2
										addr @a1, s_usage
										addr @a2, s_usage_end
										a2 -= a1
										invoke linux.write_all
										r0 = 1
									else
										// Load script from "-" (stdin), file path, or inline script string
										a0 = mem64[argv + 16]
										addr_stack @a1, frame.tok_l
										addr_stack @a2, frame.src_map_sz
										invoke _load_cli_script
										if r0 == 0 then
											a0 = 2
											addr @a1, s_err_init
											addr @a2, s_err_init_end
											a2 -= a1
											invoke linux.write_all
											r0 = 1
										else
											srcp = r0
											srcl = mem64[stack + frame.tok_l]

											// Collect ALL repeatable --out <path> flags
											a0 = argc
											a1 = argv
											addr_stack @a2, frame.out_ptrs
											a3 = 64
											invoke _collect_out_flags
											mem64[stack + frame.out_cnt] = r0

											addr @a0, mcp_server
											a1 = mem64[rt + abi0.ThreadContext.page_size]
											invoke mcp.init
											if r0 ~= 0 then
												a0 = 2
												addr @a1, s_err_init
												addr @a2, s_err_init_end
												a2 -= a1
												invoke linux.write_all
												t0 = mem64[stack + frame.src_map_sz]
												if t0 ~= 0 then
													a0 = srcp
													a1 = t0
													invoke vm.free
												end
												r0 = 1
											else
												// Optional --preview / --preview-http <port> / --preview-token <tok> / --keep-open on CLI eval!
												t0 = 0
												mem64[stack + frame.win_on] = t0
												mem64[stack + frame.http_on] = t0
												mem64[stack + frame.http_port] = t0
												mem64[stack + frame.tok_p] = t0
												mem64[stack + frame.tok_l] = t0
												mem64[stack + frame.keep_open] = t0

												a0 = argc
												a1 = argv
												addr @a2, s_flag_keep_open
												invoke cli.has_flag
												if r0 ~= 0 then
													t0 = 1
													mem64[stack + frame.keep_open] = t0
												end

												a0 = argc
												a1 = argv
												addr @a2, s_flag_preview_win
												invoke cli.has_flag
												if r0 ~= 0 then
													addr @a0, native_preview
													addr @a1, mcp_server
													addr @a2, mcp_server
													a2 += mcp.McpServer.bus
													a3 = mem64[stack + frame.envp_v]
													invoke nwin.start
													if r0 == 0 then
														t0 = 1
														mem64[stack + frame.win_on] = t0
													else
														a0 = 2
														addr @a1, s_err_preview_win
														addr @a2, s_err_preview_win_end
														a2 -= a1
														invoke linux.write_all
													end
												end

												a0 = argc
												a1 = argv
												addr @a2, s_flag_preview_http
												invoke cli.find_flag
												if r0 ~= 0 then
													a0 := r0
													mem64[stack + frame.tok_p] = r0
													invoke strings.len
													a1 = mem64[stack + frame.tok_p]
													a1 += r0
													a0 = mem64[stack + frame.tok_p]
													invoke prs.scan_u32
													if r0 ~= 0 then
														mem64[stack + frame.http_port] = r1
													end
													t0 = 0
													mem64[stack + frame.tok_p] = t0
													a0 = argc
													a1 = argv
													addr @a2, s_flag_preview_tok
													invoke cli.find_flag
													if r0 ~= 0 then
														mem64[stack + frame.tok_p] = r0
														a0 := r0
														invoke strings.len
														mem64[stack + frame.tok_l] = r0
													end
													addr @a0, browser_preview
													addr @a1, mcp_server
													addr @a2, mcp_server
													a2 += mcp.McpServer.bus
													a3 = mem64[stack + frame.http_port]
													a4 = mem64[stack + frame.tok_p]
													a5 = mem64[stack + frame.tok_l]
													invoke brw.start
													if r0 == 0 then
														t0 = 1
														mem64[stack + frame.http_on] = t0
													else
														a0 = 2
														addr @a1, s_err_preview_http
														addr @a2, s_err_preview_http_end
														a2 -= a1
														invoke linux.write_all
													end
												end

												addr @a0, mcp_server
												a1 = srcp
												a2 = srcl
												addr_stack @a3, frame.out_ptrs
												a4 = mem64[stack + frame.out_cnt]
												invoke mcp.cli_eval_multi
												srcl = r0

												t0 = mem64[stack + frame.win_on]
												if t0 ~= 0 then
													addr @a0, native_preview
													invoke nwin.wait_close
													addr @a0, native_preview
													invoke nwin.stop
												end
												t0 = mem64[stack + frame.http_on]
												if t0 ~= 0 then
													t0 = mem64[stack + frame.keep_open]
													if t0 ~= 0 then
														t0 = mem64[stack + frame.win_on]
														if t0 == 0 then
															addr @a0, browser_preview
															a0 += brw.BrowserPreview.ctid
															invoke thr.join
														end
													end
													addr @a0, browser_preview
													invoke brw.stop
												end

												addr @a0, mcp_server
												invoke mcp.destroy
												t0 = mem64[stack + frame.src_map_sz]
												if t0 ~= 0 then
													a0 = srcp
													a1 = t0
													invoke vm.free
												end
												r0 = srcl
											end
										end
									end
								else
									a0 = mem64[argv + 8]
									addr @a1, s_cmd_lint
									invoke strings.eq
									if r0 ~= 0 then
										if argc <u 3 then
											a0 = 2
											addr @a1, s_usage
											addr @a2, s_usage_end
											a2 -= a1
											invoke linux.write_all
											r0 = 1
										else
											a0 = mem64[argv + 16]
											addr_stack @a1, frame.tok_l
											addr_stack @a2, frame.src_map_sz
											invoke _load_cli_script
											if r0 == 0 then
												a0 = 2
												addr @a1, s_err_init
												addr @a2, s_err_init_end
												a2 -= a1
												invoke linux.write_all
												r0 = 1
											else
												srcp = r0
												srcl = mem64[stack + frame.tok_l]
												addr @a0, mcp_server
												a1 = mem64[rt + abi0.ThreadContext.page_size]
												invoke mcp.init
												if r0 ~= 0 then
													a0 = 2
													addr @a1, s_err_init
													addr @a2, s_err_init_end
													a2 -= a1
													invoke linux.write_all
													srcl = 1
												else
													addr @a0, mcp_server
													a1 = srcp
													a2 = srcl
													invoke mcp.cli_lint
													srcl = r0
													addr @a0, mcp_server
													invoke mcp.destroy
												end
												t0 = mem64[stack + frame.src_map_sz]
												if t0 ~= 0 then
													a0 = srcp
													a1 = t0
													invoke vm.free
												end
												r0 = srcl
											end
										end
									else
										a0 = mem64[argv + 8]
										addr @a1, s_cmd_texture
										invoke strings.eq
										// LEGACY_FORMAT_SHIM_START
										if r0 == 0 then
											a0 = mem64[argv + 8]
											addr @a1, s_cmd_tex
											invoke strings.eq
										end
										// LEGACY_FORMAT_SHIM_END
										if r0 ~= 0 then
											a0 = argc
											a1 = argv
											invoke acli.cli_run_texture
											if r0 ~= 0 then
												r0 = 1
											end
										else
											a0 = mem64[argv + 8]
											addr @a1, s_cmd_texture_batch
											invoke strings.eq
											// LEGACY_FORMAT_SHIM_START
											if r0 == 0 then
												a0 = mem64[argv + 8]
												addr @a1, s_cmd_tex_batch
												invoke strings.eq
											end
											// LEGACY_FORMAT_SHIM_END
											if r0 ~= 0 then
												a0 = argc
												a1 = argv
												invoke acli.cli_run_texture_batch
												if r0 ~= 0 then
													r0 = 1
												end
											else
												a0 = mem64[argv + 8]
												addr @a1, s_cmd_pack
												invoke strings.eq
												if r0 ~= 0 then
													a0 = argc
													a1 = argv
													invoke acli.cli_run_pack
													if r0 ~= 0 then
														r0 = 1
													end
												else
													a0 = mem64[argv + 8]
													addr @a1, s_cmd_compress
													invoke strings.eq
													if r0 ~= 0 then
														a0 = argc
														a1 = argv
														invoke acli.cli_run_compress
														if r0 ~= 0 then
															r0 = 1
														end
													else
														a0 = mem64[argv + 8]
														addr @a1, s_cmd_decompress
														invoke strings.eq
														if r0 ~= 0 then
															a0 = argc
															a1 = argv
															invoke acli.cli_run_decompress
															if r0 ~= 0 then
																r0 = 1
															end
														else
															a0 = mem64[argv + 8]
															addr @a1, s_cmd_project
															invoke strings.eq
															if r0 ~= 0 then
																a0 = argc
																a1 = argv
																a2 = mem64[rt + abi0.ThreadContext.page_size]
																invoke pcli.cli_run_project
																if r0 ~= 0 then
																	r0 = 1
																end
															else
																a0 = mem64[argv + 8]
																addr @a1, s_cmd_inspect
																invoke strings.eq
																if r0 ~= 0 then
																	a0 = argc
																	a1 = argv
																	invoke ainsp.cli_run_inspect
																else
																	a0 = mem64[argv + 8]
																	addr @a1, s_cmd_convert
																	invoke strings.eq
																	if r0 ~= 0 then
																		a0 = argc
																		a1 = argv
																		invoke ainsp.cli_run_convert
																	else
																		a0 = 2
																		addr @a1, s_usage
																		addr @a2, s_usage_end
																		a2 -= a1
																		invoke linux.write_all
																		r0 = 1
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
				end
			end
		end
		ret
	end

// ---- Emit All RX Code Regions ----
emit mem.text
emit smem.text
emit strings.text
emit algo.text
emit io.text
emit slab.text
emit slab.linux
emit seqlock.text
emit spsc.text
emit bb.text
emit bb.text_fmt
emit bb.vm
emit f16.text
emit m3d.text
emit fmt.text
emit ff.text
emit prs.text
emit prs.text_fp
emit js.text
emit js.text_fp
emit codec.text
emit def.text
emit lz4.text
emit zstd.text
emit_once crc32c.text
emit corphish.text
emit gif_anim.text
emit y4m.text
emit gjpeg.text
emit f57.text
emit riff.text
emit itif.text
emit ipx.text
emit ivp8.text
emit ipng.text
emit ijpeg.text
emit iwebp.text
emit ibmp.text
emit itga.text
emit iqoi.text
emit blake3.text
emit wal.text
emit linux.text
emit linux.ipc
emit linux.net
emit vm.text
emit os_fs.text
emit proc.text
emit epl.text
emit_once thr.ext_text
emit wayland.text
emit x11c.text
emit lwin.text
emit http.text
emit dns.text
emit ws.text
emit net.text
emit cli.text
emit fm.text
emit store.text
emit eg.text
emit em.text
emit fb.text
emit noise.text
emit cad_ops.text
emit csg_fast.text
emit csg.text
emit bt.text
emit tv.text
emit sdf.text
emit msdf.text
emit mops.text
emit gsdf.text
emit tm.text
emit rm.text
emit sc.text
emit uv.text
emit rig.text
emit con.text
emit anim.text
emit wc.text
emit phys.text
emit cloth.text
emit fvol.text
emit drw.text
emit seq.text
emit trk.text
emit ng.text
emit mods.text
emit studio.text
emit bf.core_only
emit cpu_drv.core
emit bstudio.text
emit rc.text
emit comp.text
emit bvh.text
emit env_sky.text
emit pt_fast.text
emit pt_sh.text
emit pt.text
emit ev.text
emit topics.text
emit iou.text_f64
emit iou.text_fs
emit iou.text_glb
emit exp.text
emit vox.text
emit extio.text
emit step.text
emit imesh.text
emit blnd.text
emit usdc.text
emit imgio.text
emit pngds.text
emit animx.text
emit glbs.text
emit model_core.text
emit model_mat.text
emit model_text.text
emit tex_core.text
emit tex_mip.text
emit_once tex_codec.text
emit pack_core.text
emit cmod.text
emit ctex.text
emit cdds.text
emit cpack.text
emit acli.text
emit ainsp.text
emit margs.text
emit iglb.text
emit aglb.text
emit wiw.text
emit pev.text
emit brw.text
emit nwin.text
emit mcp.text
emit proj.text
emit pcli.text

align 0x1000
rx_end:

// ---- Strict Page-Isolated Read-Only Segment (PF_R only!) ----
ro_start:
s_flag_help:         byte "--help", 0
s_flag_h:            byte "-h", 0
s_flag_version:      byte "--version", 0
s_flag_out:          byte "--out", 0
s_flag_out_eq:       byte "--out="
s_flag_topic:        byte "--topic", 0
s_flag_page:         byte "--page", 0
s_flag_gbnf:         byte "--gbnf", 0
s_flag_log:          byte "--log", 0
s_flag_preview_win:  byte "--preview", 0
s_flag_preview_http: byte "--preview-http", 0
s_flag_preview_tok:  byte "--preview-token", 0
s_flag_keep_open:    byte "--keep-open", 0
s_flag_preset:       byte "--preset", 0
s_dash:              byte "-", 0
s_end_opts:          byte "--", 0
s_cmd_spec:          byte "spec", 0
s_cmd_inspect:       byte "inspect", 0
s_cmd_convert:       byte "convert", 0
s_cmd_mcp:           byte "mcp", 0
s_cmd_eval:          byte "eval", 0
s_cmd_lint:          byte "lint", 0
s_cmd_texture:       byte "texture", 0
s_cmd_texture_batch: byte "texture-batch", 0
// LEGACY_FORMAT_SHIM_START
s_cmd_tex:           byte "tex", 0
s_cmd_tex_batch:     byte "tex-batch", 0
// LEGACY_FORMAT_SHIM_END
s_cmd_pack:          byte "pack", 0
s_cmd_compress:      byte "compress", 0
s_cmd_decompress:    byte "decompress", 0
s_cmd_project:       byte "project", 0

s_version:
	byte "regigigas 1.0.0 (pure Sapphire assembly & Hydro, 3-segment W^X ELF64)\n"
s_version_end:

s_usage:
	byte "Usage: regigigas [--help | -h | --version | spec [--gbnf | --topic <t> [--page <p>]] | eval <script|file|-> [--out path]... [--preview] [--preview-http <port>] [--keep-open] | lint <script|file|-> | inspect <path> [--json] | convert <in> <out> [--loss-report] [--json] | texture <img.{dds,png,jpg,webp,qoi,bmp,tga}> --out <out.texture> [--fmt auto|rgba8|bc1|bc3|bc4|bc5|bc7|astc4x4] [--cs auto|srgb|linear] [--mip auto|albedo|linear|normal|alpha] [--comp none|lz4|zstd|corphish] | texture-batch <jobs.tsv> | pack <manifest.toml> --out <out.pack> [--comp none|lz4|zstd|corphish] [--shared-pack <shared.pack>]... [--portable] | compress <in> --out <out.crph> [--tier aquajet|watergun|vicegrip|crabhammer|endeavor] [--facade auto|none|shuffle4|bcn8|bcn16] | decompress <in.crph> --out <out> | mcp [--log <path>] [--preview] [--keep-open] [--preview-http <port>] [--preview-token <tok>]]\n"
s_usage_end:

s_err_init:
	byte "error: failed to initialize regigigas runtime\n"
s_err_init_end:

s_err_spec_topic:
	byte "error: unknown topic or page (try: regigigas spec --topic root)\n"
s_err_spec_topic_end:

s_err_log_open:
	byte "error: failed to open --log file\n"
s_err_log_open_end:

s_err_preview_win:
	byte "error: failed to start native preview window\n"
s_err_preview_win_end:

s_err_preview_http:
	byte "error: failed to start browser HTTP preview server\n"
s_err_preview_http_end:

s_cold_spec:
	byte "Regigigas script: units mm; let w=20mm; _tmp=box(w,10mm,5mm); Pad=_tmp|move((0mm,0mm,2mm)); ?observe(); Named args use key:value. let persists; _ names are local. Primitives: box,cyl,cone,sphere,plane; place: move,rot,scale,on,align; finish: mat,mesh_intent. Queries: ?observe(),?lint(),?clearance(a,b). Inspect topic root for syntax and capabilities.\n"
s_cold_spec_end:

s_gbnf_grammar:
	byte "root ::= ws stmt (ws \";\" ws stmt)* ws \";\"? ws\n"
	byte "stmt ::= units-stmt | let-stmt | def-stmt | del-stmt | query-stmt | scene-stmt | assign-stmt\n"
	byte "units-stmt ::= \"units\" ws1 (\"um\" | \"mm\" | \"cm\" | \"m\" | \"in\" | \"ft\")\n"
	byte "let-stmt ::= \"let\" ws1 ident ws \"=\" ws expr\n"
	byte "def-stmt ::= \"def\" ws1 ident \"(\" ws param-list? ws \")\" ws \"=\" ws (mesh-pipe | expr)\n"
	byte "del-stmt ::= \"del\" \"(\" ws ident ws \")\"\n"
	byte "query-stmt ::= \"?\" query-call\n"
	byte "query-call ::= \"observe\" \"(\" ws \")\" | \"lint\" \"(\" ws \")\" | \"clearance\" \"(\" ws ident ws \",\" ws ident ws \")\" | \"section\" \"(\" ws ident ws \",\" ws expr ws \")\" | \"features\" \"(\" ws ident ws \")\"\n"
	byte "scene-stmt ::= (\"camera\" | \"light\" | \"comp\" | \"seq.strip\" | \"rig.bone\" | \"rig.key\" | \"rig.constrain\") \"(\" ws arg-list ws \")\"\n"
	byte "assign-stmt ::= ident ws \"=\" ws mesh-pipe\n"
	byte "mesh-pipe ::= mesh-src (ws \"|\" ws mesh-op)*\n"
	byte "mesh-src ::= \"load\" \"(\" ws string ws \")\" | prim-name \"(\" ws arg-list? ws \")\" | ident \"(\" ws arg-list? ws \")\" | ident\n"
	byte "prim-name ::= \"box\" | \"cyl\" | \"cone\" | \"sphere\" | \"plane\" | \"pipe\" | \"gear\" | \"revolve\" | \"extrude2d\" | \"loft\" | \"qef_box\" | \"torus\" | \"ellipsoid\" | \"helix\" | \"sdf_blend\" | \"sdf.box\" | \"sdf.sphere\" | \"sdf.cyl\" | \"sdf.cone\" | \"sdf.capsule\" | \"sdf.torus\" | \"sdf.ellipsoid\" | \"sdf.helix\" | \"sdf.blend\" | \"drawing.ribbon\" | \"drawing.loop\" | \"drawing.fill\" | \"stroke_ribbon\" | \"stroke_loop\" | \"stroke_fill\" | \"stroke_pts\" | \"cloth_drape\" | \"fluid_sim\"\n"
	byte "mesh-op ::= bool-op | sdf-bool-op | mat-op | intent-op | std-op\n"
	byte "bool-op ::= (\"cut\" | \"union\" | \"intersect\") \"(\" ws mesh-pipe (ws \",\" ws \"at\" ws \":\" ws vec3-list)? ws \")\"\n"
	byte "sdf-bool-op ::= (\"sdf_union\" | \"sdf_cut\") \"(\" ws mesh-pipe (ws \",\" ws expr)? ws \")\"\n"
	byte "mat-op ::= \"mat\" \"(\" ws mat-arg (ws \",\" ws mat-arg)* ws \")\"\n"
	byte "mat-arg ::= mat-preset | string | (\"color\" | \"metallic\" | \"roughness\" | \"alpha\") ws \":\" ws (vec3 | expr | mat-preset | string)\n"
	byte "mat-preset ::= \"clay\" | \"terracotta\" | \"steel\" | \"brass\" | \"copper\" | \"gold\" | \"chrome\" | \"titanium\" | \"slate\" | \"oak\" | \"wood\" | \"plastic\" | \"rubber\" | \"ceramic\" | \"red\" | \"green\" | \"blue\" | \"white\" | \"black\" | \"gray\" | \"aluminum\" | \"aluminium\"\n"
	byte "intent-op ::= \"mesh_intent\" \"(\" ws (\"solid\" | \"surface\" | \"general\") ws \")\"\n"
	byte "std-op ::= (\"mod.\")? (\"move\" | \"rot\" | \"scale\" | \"on\" | \"align\" | \"bevel\" | \"shell\" | \"mirror\" | \"array\" | \"subsurf\" | \"twist\" | \"taper\" | \"wave\" | \"stretch\" | \"bend\" | \"swirl\" | \"sdf_onion\" | \"remesh\" | \"decimate\" | \"sculpt\" | \"smooth\" | \"flatten\" | \"pinch\" | \"uv_unwrap\" | \"bend_ik\" | \"skin_twist\" | \"texture\" | \"tex\" | \"anim\" | \"play\" | \"attach\" | \"cloth_drape\" | \"geo_field\" | \"scatter\" | \"draw_fx\" | \"rigid_sim\" | \"rig.pose\") \"(\" ws arg-list? ws \")\"\n"
	byte "param-list ::= ident (ws \",\" ws ident)*\n"
	byte "arg-list ::= arg (ws \",\" ws arg)*\n"
	byte "arg ::= (ident ws \":\" ws)? (vec3 | vec2 | pts2d | vec3-list | string | expr | ident)\n"
	byte "vec2 ::= \"(\" ws expr ws \",\" ws expr ws \")\"\n"
	byte "vec3 ::= \"(\" ws expr ws \",\" ws expr ws \",\" ws expr ws \")\"\n"
	byte "pts2d ::= \"[\" ws vec2 (ws \",\" ws vec2)* ws \"]\"\n"
	byte "vec3-list ::= \"[\" ws vec3 ws \"for\" ws1 ident ws1 \"in\" ws1 \"range\" \"(\" ws expr (ws \",\" ws expr)? ws \")\" ws \"]\" | \"[\" ws vec3 (ws \",\" ws vec3)* ws \"]\"\n"
	byte "expr ::= term (ws [+-] ws term)*\n"
	byte "term ::= unary (ws [*/%] ws unary)*\n"
	byte "unary ::= (\"-\" ws)? primary\n"
	byte "primary ::= number | \"pi\" | math-fn \"(\" ws expr (ws \",\" ws expr)* ws \")\" | ident \"(\" ws (expr (ws \",\" ws expr)*)? ws \")\" | ident | \"(\" ws expr ws \")\"\n"
	byte "math-fn ::= \"sqrt\" | \"sin\" | \"cos\" | \"tan\" | \"atan2\" | \"abs\" | \"floor\" | \"ceil\" | \"round\" | \"min\" | \"max\" | \"clamp\" | \"pow\"\n"
	byte "number ::= \"-\"? [0-9]+ (\".\" [0-9]+)? (\"um\" | \"mm\" | \"cm\" | \"m\" | \"in\" | \"ft\" | \"deg\" | \"rad\")?\n"
	byte "ident ::= [A-Za-z_] [A-Za-z0-9_]*\n"
	byte "string ::= \"\\\"\" [^\"\\\\\\n]* \"\\\"\"\n"
	byte "ws ::= [ \\t\\r\\n]*\n"
	byte "ws1 ::= [ \\t\\r\\n]+\n"
s_gbnf_grammar_end:

emit codec.rodata
emit def.rodata
emit_once crc32c.rodata
emit corphish.rodata
emit gif_anim.rodata
emit y4m.rodata
emit bstudio.rodata
emit ws.rodata
emit ev.rodata
emit con.rodata
emit fvol.rodata
emit seq.rodata
emit tdata.rodata
emit iou.rodata
emit exp.rodata
emit extio.rodata
emit step.rodata
emit blnd.rodata
emit usdc.rodata
emit imgio.rodata
emit glbs.rodata
emit model_text.rodata
emit cmod.rodata
emit acli.rodata
emit ainsp.rodata
emit margs.rodata
emit iglb.rodata
emit aglb.rodata
emit wiw.rodata
emit brw.rodata
emit nwin.rodata
emit mcp.rodata
emit proj.rodata
emit pcli.rodata

align 0x1000
ro_end:

// ---- Strict Page-Isolated RW BSS Segment (PF_R | PF_W, NX) ----
rw_start:
region bss, address=rw_start
thread_context: reserve abi0.ThreadContext, align=64
mcp_server:        reserve mcp.McpServer, align=64
browser_preview:    reserve brw.BrowserPreview, align=64
native_preview:       reserve nwin.NativePreview, align=64
mem_end:
end
