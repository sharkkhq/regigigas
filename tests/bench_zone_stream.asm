// tests/bench_zone_stream.asm — Native Zero-Libc EQ2 Isle of Refuge World-Scale Benchmark
// Dual-Arch 3-Segment Strict W^X ELF64 (sysv_x64 & aapcs64), zero libc, contract-proven.
//
// Subcommands (each runs in its own fresh process for exact /proc/self/status VmHWM):
//   bench_zone_stream pack <manifest_path> <out.spk>
//   bench_zone_stream bench-glb <manifest_path>
//   bench_zone_stream bench-spk <isle_of_refuge.spk>
//   bench_zone_stream check-semantic <oakleaf.png> <oakleafb.png> [human_female_bump.png]

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/str.hydro" as strings
import "std/os/linux.asm" as linux
import "std/os/fs.asm" as os_fs
import "std/os/vm.asm" as vm
import "std/os/time.asm" as time
import "std/parse.hydro" as prs
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/ds/bytebuf.asm" as bb
import "std/json.hydro" as js
import "std/compress/deflate.hydro" as def
import "std/compress/lz4.hydro" as lz4
import "std/compress/zstd.hydro" as zstd
import "std/compress/corphish.hydro" as corphish
import "std/image/png.hydro" as png
import "std/crypto/blake3.hydro" as blake3
import "std/hash/crc32c.hydro" as crc32c
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l6_io/io_util.asm" as iou
import "l6_io/import_glb.asm" as iglb
import "std/scene/mex.hydro" as mex_core
import "std/scene/mex_mat.hydro" as mex_mat
import "std/scene/mex_text.hydro" as mex_text
import "std/scene/mex_filter.hydro" as mex_filter
import "std/image/tex.hydro" as tex_core
import "std/image/tex_mip.hydro" as tex_mip
import "std/image/tex_codec.hydro" as tex_codec
import "std/storage/spk.hydro" as spk_core
import "l6_io/codec_mex.hydro" as cmex
import "l6_io/codec_tex.hydro" as ctex
import "bench_zone_core.hydro" as bcore

pin rt @ sysv_x64:r15, aapcs64:x28

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract _run_pack
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

contract _run_bench_glb
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

contract run_main
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, rt, flags
	stack_max 4608
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_main)

// _run_pack(arg0=manifest_path, arg1=out_spk_path) -> ret0=0 ok | err
align 4
_run_pack:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(glb_len: u64, glb_cap: u64, glb_buf: u64, rc: i64), align 16
			let outp @ abi.s0, idx @ abi.s1, rcnt @ abi.s2, meshp @ abi.s3
			outp = a1
			t0 = 0
			mem64[stack + frame.rc] = t0

			// pack_ctx_init(&g_pack_ctx, manifest_path)
			a1 = a0
			addr @a0, g_pack_ctx
			invoke bcore.pack_ctx_init
			if r0 ~= 0 then
				mem64[stack + frame.rc] = r0
			else
				addr @a0, g_pack_ctx
				invoke bcore.pack_room_count
				rcnt = r0
				idx = 0
				addr @meshp, g_mesh
				while idx <u rcnt do
					// Load room .glb file
					addr @a0, g_pack_ctx
					a1 = idx
					addr_stack @a2, frame.glb_len
					addr_stack @a3, frame.glb_cap
					invoke bcore.pack_load_room_glb
					if r0 == 0 then
						t0 = 10
						mem64[stack + frame.rc] = t0
						break
					end
					mem64[stack + frame.glb_buf] = r0

					// Zero EditMesh and import GLB
					a0 = meshp
					a1 = abi0.EditMesh.SIZE
					invoke mem.zero
					a0 = mem64[stack + frame.glb_buf]
					a1 = mem64[stack + frame.glb_len]
					a2 = meshp
					invoke iglb.import_mesh
					if r0 ~= 0 then
						t0 = 11
						mem64[stack + frame.rc] = t0
						a0 = mem64[stack + frame.glb_buf]
						a1 = mem64[stack + frame.glb_cap]
						invoke vm.free
						break
					end

					// Export MEX1 + validate + measure mex_filter (frees glb_buf inside)
					addr @a0, g_pack_ctx
					a1 = idx
					a2 = meshp
					a3 = mem64[stack + frame.glb_buf]
					a4 = mem64[stack + frame.glb_len]
					a5 = mem64[stack + frame.glb_cap]
					invoke bcore.pack_add_room_mesh
					t0 = r0
					mem64[stack + frame.rc] = t0

					// Free EditMesh immediately to keep peak RSS low
					a0 = meshp
					invoke em.free

					t0 = mem64[stack + frame.rc]
					if t0 ~= 0 then
						break
					end
					idx += 1
				end

				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					addr @a0, g_pack_ctx
					a1 = outp
					invoke bcore.pack_finish
					mem64[stack + frame.rc] = r0
				end
			end
			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// _run_bench_glb(arg0=manifest_path) -> ret0=0 ok | err
align 4
_run_bench_glb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(glb_len: u64, glb_cap: u64, glb_buf: u64, rc: i64), align 16
			let idx @ abi.s0, rcnt @ abi.s1, meshp @ abi.s2
			t0 = 0
			mem64[stack + frame.rc] = t0

			a1 = a0
			addr @a0, g_glb_ctx
			invoke bcore.glb_ctx_init
			if r0 ~= 0 then
				mem64[stack + frame.rc] = r0
			else
				addr @a0, g_glb_ctx
				invoke bcore.glb_room_count
				rcnt = r0
				idx = 0
				addr @meshp, g_mesh
				while idx <u rcnt do
					addr @a0, g_glb_ctx
					a1 = idx
					addr_stack @a2, frame.glb_len
					addr_stack @a3, frame.glb_cap
					invoke bcore.glb_room_load
					if r0 == 0 then
						t0 = 20
						mem64[stack + frame.rc] = t0
						break
					end
					mem64[stack + frame.glb_buf] = r0

					a0 = meshp
					a1 = abi0.EditMesh.SIZE
					invoke mem.zero
					a0 = mem64[stack + frame.glb_buf]
					a1 = mem64[stack + frame.glb_len]
					a2 = meshp
					invoke iglb.import_mesh
					if r0 ~= 0 then
						t0 = 21
						mem64[stack + frame.rc] = t0
						a0 = mem64[stack + frame.glb_buf]
						a1 = mem64[stack + frame.glb_cap]
						invoke vm.free
						break
					end

					addr @a0, g_glb_ctx
					a1 = idx
					a2 = meshp
					a3 = mem64[stack + frame.glb_buf]
					a4 = mem64[stack + frame.glb_len]
					a5 = mem64[stack + frame.glb_cap]
					invoke bcore.glb_room_after_import
					mem64[stack + frame.rc] = r0

					a0 = meshp
					invoke em.free

					t0 = mem64[stack + frame.rc]
					if t0 ~= 0 then
						break
					end
					idx += 1
				end

				t0 = mem64[stack + frame.rc]
				if t0 == 0 then
					addr @a0, g_glb_ctx
					invoke bcore.glb_finish
					mem64[stack + frame.rc] = r0
				end
			end
			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// run_main(arg0=argc, arg1=argv, arg2=envp) -> ret0=exit_code
align 4
run_main:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let argc @ abi.s0, argv @ abi.s1, cmd @ abi.s2
			argc = a0
			argv = a1

			addr @rt, g_thread_ctx
			a0 = rt
			a1 = abi0.ThreadContext.SIZE
			invoke mem.zero

			if argc <u 2 then
				a0 = 2
				addr @a1, s_usage
				addr @a2, s_usage_end
				a2 -= a1
				invoke linux.write_all
				r0 = 1
			else
				cmd = mem64[argv + 8]

				// 1. "pack <manifest> <out.spk>"
				a0 = cmd
				addr @a1, s_cmd_pack
				invoke strings.eq
				if r0 ~= 0 then
					if argc <u 4 then
						a0 = 2
						addr @a1, s_usage
						addr @a2, s_usage_end
						a2 -= a1
						invoke linux.write_all
						r0 = 1
					else
						a0 = mem64[argv + 16]
						a1 = mem64[argv + 24]
						invoke _run_pack
					end
				else
					// 2. "bench-glb <manifest>"
					a0 = cmd
					addr @a1, s_cmd_glb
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
							invoke _run_bench_glb
						end
					else
						// 3. "bench-spk <out.spk>"
						a0 = cmd
						addr @a1, s_cmd_spk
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
								invoke bcore.cmd_bench_spk
							end
						else
							// 4. "check-semantic <oakleaf.png> <oakleafb.png> [human_female_bump.png]"
							a0 = cmd
							addr @a1, s_cmd_sem
							invoke strings.eq
							if r0 ~= 0 then
								if argc <u 4 then
									a0 = 2
									addr @a1, s_usage
									addr @a2, s_usage_end
									a2 -= a1
									invoke linux.write_all
									r0 = 1
								else
									a0 = mem64[argv + 16]
									a1 = mem64[argv + 24]
									if argc >=u 5 then
										a2 = mem64[argv + 32]
									else
										a2 = 0
									end
									invoke bcore.cmd_check_semantic
								end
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
		ret
	end

emit mem.text
emit strings.text
emit prs.text
emit prs.text_fp
emit linux.text
emit vm.text
emit os_fs.text
emit time.text
emit fb.text
emit m3d.text
emit bb.text
emit js.text
emit js.text_fp
emit def.text
emit lz4.text
emit zstd.text
emit png.text
emit blake3.text
emit crc32c.text
emit fm.text
emit em.text
emit iou.text_glb
emit iou.text_fs
emit iglb.text
emit mex_core.text
emit mex_mat.text
emit mex_text.text
emit mex_filter.text
emit tex_core.text
emit_once corphish.text
emit tex_mip.text
emit tex_codec.text
emit spk_core.text
emit cmex.text
emit ctex.text
emit bcore.text

align 0x1000
rx_end:

ro_start:
s_cmd_pack: byte "pack", 0
s_cmd_glb:  byte "bench-glb", 0
s_cmd_spk:  byte "bench-spk", 0
s_cmd_sem:  byte "check-semantic", 0
s_usage:    byte "Usage: bench_zone_stream pack <manifest> <out.spk> | bench-glb <manifest> | bench-spk <file.spk> | check-semantic <oakleaf.png> <oakleafb.png> [bump2.png]\n"
s_usage_end:

emit crc32c.rodata
emit def.rodata
emit corphish.rodata
// png has no rodata region in std/image/png.asm
emit iou.rodata
emit iglb.rodata
emit mex_text.rodata
emit cmex.rodata
emit bcore.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_thread_ctx: reserve abi0.ThreadContext, align=64
g_mesh:       reserve abi0.EditMesh, align=16
g_pack_ctx:   reserve bcore.PackCtx, align=16
g_glb_ctx:    reserve bcore.GlbBenchCtx, align=16
mem_end:
end
