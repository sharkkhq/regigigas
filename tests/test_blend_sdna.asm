// tests/test_blend_sdna.asm — Dual-Arch Verification of Native Blender 5.4.0 Alpha (.blend 504.13)
//                             (v1 17B "BLENDER17-01v0504" + LargeBHead8 + GLOB/SC/embedded-master-Collection/OB/ME/MA/
//                              AttributeStorage/DATA/DNA1/ENDB + ID-scoped old_ptr + round-trip WT/PBR + strict header + P0 bounds)

org 0x400000

import "l0_abi/core.asm" as abi0
import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/str.hydro" as strings
import "std/ds/bytebuf.asm" as bb
import "std/math/f64_bits.hydro" as fb
import "std/math/math3d_f64.hydro" as m3d
import "std/crypto/blake3.hydro" as blake3
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "l6_io/codec/blend.asm" as blnd

T_F64_TOL_1E6 = 0x3EB0C6F7A0B5ED8D          // 1e-6

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

contract _has_substr
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract _f64_near_1e6
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

contract _check_mesh_rt
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// _has_substr(arg0=hay, arg1=hay_len, arg2=needle, arg3=needle_len) -> ret0=1|0
align 4
_has_substr:
	do
		let r0 @ abi.ret0, r1 @ abi.ret1
		frame save abi.lr, align 16
			invoke strings.find_substr
			r0 = r1
		end
		ret
	end

// _f64_near_1e6(arg0=a, arg1=b) -> ret0=1 if |a - b| < 1e-6 else 0
align 4
_f64_near_1e6:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		frame save abi.lr, align 16
			invoke fm.sub
			a0 := r0
			invoke fm.abs
			a0 := r0
			movi @a1, T_F64_TOL_1E6
			invoke fm.cmp_lt
		end
		ret
	end

// _check_mesh_rt(arg0=*EditMesh src, arg1=*EditMesh dst) -> ret0=0 ok else err code
align 4
_check_mesh_rt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(inv: u8[96], vc: u64, vi: u64), align 16
			let src @ abi.s0, dst @ abi.s1, rc @ abi.s2
			src = a0
			dst = a1
			rc = 0

			// 1. Exact vert_count, tri_count, mat_rgba, mat_mr
			t0 = mem32[src + abi0.EditMesh.vert_count]
			t1 = mem32[dst + abi0.EditMesh.vert_count]
			if t0 ~= t1 then
				rc = 101
			else
				mem64[stack + frame.vc] = t0
				t0 = mem32[src + abi0.EditMesh.tri_count]
				t1 = mem32[dst + abi0.EditMesh.tri_count]
				if t0 ~= t1 then
					rc = 102
				else
					t0 = mem32[src + abi0.EditMesh.mat_rgba]
					t1 = mem32[dst + abi0.EditMesh.mat_rgba]
					if t0 ~= t1 then
						rc = 103
					else
						t0 = mem32[src + abi0.EditMesh.mat_mr]
						t1 = mem32[dst + abi0.EditMesh.mat_mr]
						if t0 ~= t1 then
							rc = 104
						end
					end
				end
			end

			// 2. Every vertex (x, y, z) within < 1e-6 (f32 vec3f round-trip)
			if rc == 0 then
				t0 = 0
				mem64[stack + frame.vi] = t0
				t1 = mem64[stack + frame.vc]
				while t0 <u t1 do
					t0 <<= 3
					a0 = mem64[src + abi0.EditMesh.verts_x]
					a0 = mem64[a0 + t0]
					a1 = mem64[dst + abi0.EditMesh.verts_x]
					a1 = mem64[a1 + t0]
					invoke _f64_near_1e6
					if r0 == 0 then
						rc = 105
						break
					end

					t0 = mem64[stack + frame.vi]
					t0 <<= 3
					a0 = mem64[src + abi0.EditMesh.verts_y]
					a0 = mem64[a0 + t0]
					a1 = mem64[dst + abi0.EditMesh.verts_y]
					a1 = mem64[a1 + t0]
					invoke _f64_near_1e6
					if r0 == 0 then
						rc = 106
						break
					end

					t0 = mem64[stack + frame.vi]
					t0 <<= 3
					a0 = mem64[src + abi0.EditMesh.verts_z]
					a0 = mem64[a0 + t0]
					a1 = mem64[dst + abi0.EditMesh.verts_z]
					a1 = mem64[a1 + t0]
					invoke _f64_near_1e6
					if r0 == 0 then
						rc = 107
						break
					end

					t0 = mem64[stack + frame.vi]
					t0 += 1
					mem64[stack + frame.vi] = t0
					t1 = mem64[stack + frame.vc]
				end
			end

			// 3. Watertight, NM=0, B=0 invariants
			if rc == 0 then
				a0 = dst
				addr_stack @a1, frame.inv
				invoke em.compute_invariants
				addr_stack @a0, frame.inv
				t0 = mem32[a0 + abi0.MeshInvariants.watertight]
				if t0 ~= 1 then
					rc = 108
				else
					t0 = mem32[a0 + abi0.MeshInvariants.nm_edges]
					if t0 ~= 0 then
						rc = 109
					else
						t0 = mem32[a0 + abi0.MeshInvariants.b_edges]
						if t0 ~= 0 then
							rc = 110
						end
					end
				end
			end

			r0 = rc
		end
		ret
	end

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(outb: u8[32], mptrs: u64[2], hinfo: u8[32], blen: u64, off: u64, c_glob: u64, c_sc: u64, c_gr: u64, c_ob: u64, c_me: u64, c_ma: u64, c_data: u64, c_dna1: u64, c_endb: u64, c_attr: u64, c_aarr: u64, dna_p: u64, dna_l: u64, sc_old: u64, gr_old: u64, fg_sc: u64, sc_gr: u64, prev_sc: u64, emb_ok: u64, cob0_ob: u64, cob1_ob: u64, ob0_old: u64, ob1_old: u64, ob0_data: u64, me0_old: u64, me0_off: u64, me1_off: u64, errc: u64), align 16
			let m0 @ abi.s0, m1 @ abi.s1, buf @ abi.s2, pp @ abi.s3
			addr @m0, g_src0
			addr @m1, g_src1
			addr @buf, g_buf
			t0 = 0
			mem64[stack + frame.errc] = t0
			mem64[stack + frame.c_glob] = t0
			mem64[stack + frame.c_sc] = t0
			mem64[stack + frame.c_gr] = t0
			mem64[stack + frame.c_ob] = t0
			mem64[stack + frame.c_me] = t0
			mem64[stack + frame.c_ma] = t0
			mem64[stack + frame.c_data] = t0
			mem64[stack + frame.c_dna1] = t0
			mem64[stack + frame.c_endb] = t0
			mem64[stack + frame.c_attr] = t0
			mem64[stack + frame.c_aarr] = t0
			mem64[stack + frame.dna_p] = t0
			mem64[stack + frame.dna_l] = t0
			mem64[stack + frame.sc_old] = t0
			mem64[stack + frame.gr_old] = t0
			mem64[stack + frame.fg_sc] = t0
			mem64[stack + frame.sc_gr] = t0
			mem64[stack + frame.prev_sc] = t0
			mem64[stack + frame.emb_ok] = t0
			mem64[stack + frame.cob0_ob] = t0
			mem64[stack + frame.cob1_ob] = t0
			mem64[stack + frame.ob0_old] = t0
			mem64[stack + frame.ob1_old] = t0
			mem64[stack + frame.ob0_data] = t0
			mem64[stack + frame.me0_old] = t0
			mem64[stack + frame.me0_off] = t0
			mem64[stack + frame.me1_off] = t0

			// Build 2 meshes: 2x2x2 box (custom PBR material) + cylinder (default studio material)
			a0 = m0
			movi @a1, 0x4000000000000000
			movi @a2, 0x4000000000000000
			movi @a3, 0x4000000000000000
			invoke em.make_box
			movi @t0, 0xE03377CC            // sRGB R=204, G=119, B=51, A=224
			mem32[m0 + abi0.EditMesh.mat_rgba] = t0:32
			movi @t0, 0x4000C000            // metallic=0.75 (0xC000), roughness=0.25 (0x4000)
			mem32[m0 + abi0.EditMesh.mat_mr] = t0:32

			a0 = m1
			movi @a1, 0x3FE0000000000000
			movi @a2, 0x4000000000000000
			a3 = 12
			invoke em.make_cylinder

			addr_stack @t0, frame.mptrs
			mem64[t0 + 0] = m0
			mem64[t0 + 8] = m1

			// 1. Write native Blender 5.4.0 (.blend 504.13)
			addr_stack @a0, frame.outb
			a1 = buf
			movi @a2, 65536
			invoke bb.init

			addr_stack @a0, frame.mptrs
			a1 = 2
			addr_stack @a2, frame.outb
			invoke blnd.write_meshes
			if r0 ~= 0 then
				t0 = 1
				mem64[stack + frame.errc] = t0
			end

			// 2. Verify exact 17-byte v1 header "BLENDER17-01v0504"
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				addr_stack @a0, frame.outb
				invoke bb.len
				mem64[stack + frame.blen] = r0
				if r0 <u 128 then
					t0 = 2
					mem64[stack + frame.errc] = t0
				else
					a0 = buf
					addr @a1, s_v1_hdr
					a2 = 17
					invoke mem.eq
					if r0 == 0 then
						t0 = 3
						mem64[stack + frame.errc] = t0
					end
				end
			end

			// 3. Walk ALL LargeBHead8 blocks and verify GLOB, SC, embedded master Collection DATA, OB, ME, MA, AttributeStorage DATA, DNA1, ENDB & old_ptr linkage
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = 17
				mem64[stack + frame.off] = t0
				t1 = mem64[stack + frame.blen]
				while t0 <u t1 do
					pp = buf
					pp += t0
					a0 = mem32[pp + blnd.LargeBHead8.code]
					a1 = mem64[pp + blnd.LargeBHead8.old_ptr]
					a2 = mem64[pp + blnd.LargeBHead8.len]
					a3 = pp
					a3 += blnd.LargeBHead8.SIZE
					a4 = mem32[pp + blnd.LargeBHead8.sdna_nr]

					movi @t1, blnd.BLEND_CODE_GLOB
					if a0 == t1 then
						t0 = 0
						mem64[stack + frame.prev_sc] = t0
						t0 = mem64[stack + frame.c_glob]
						t0 += 1
						mem64[stack + frame.c_glob] = t0
						t0 = mem16[a3 + blnd.BlendFileGlobal.subversion]
						if t0 ~= 13 then
							t0 = 20
							mem64[stack + frame.errc] = t0
							break
						end
						t0 = mem64[a3 + blnd.BlendFileGlobal.curscene]
						mem64[stack + frame.fg_sc] = t0
					else
						movi @t1, blnd.BLEND_CODE_SC
						if a0 == t1 then
							t0 = 1
							mem64[stack + frame.prev_sc] = t0
							t0 = mem64[stack + frame.c_sc]
							t0 += 1
							mem64[stack + frame.c_sc] = t0
							mem64[stack + frame.sc_old] = a1
							t0 = mem64[a3 + blnd.BlendScene.master_collection]
							mem64[stack + frame.sc_gr] = t0
						else
							movi @t1, blnd.BLEND_CODE_GR
							if a0 == t1 then
								t0 = 0
								mem64[stack + frame.prev_sc] = t0
								t0 = mem64[stack + frame.c_gr]
								t0 += 1
								mem64[stack + frame.c_gr] = t0
							else
								movi @t1, blnd.BLEND_CODE_OB
								if a0 == t1 then
									t0 = 0
									mem64[stack + frame.prev_sc] = t0
									t0 = mem64[stack + frame.c_ob]
									if t0 == 0 then
										mem64[stack + frame.ob0_old] = a1
										t1 = mem64[a3 + blnd.BlendObject.data]
										mem64[stack + frame.ob0_data] = t1
									elseif t0 == 1 then
										mem64[stack + frame.ob1_old] = a1
									end
									t0 += 1
									mem64[stack + frame.c_ob] = t0
								else
									movi @t1, blnd.BLEND_CODE_ME
									if a0 == t1 then
										t0 = 0
										mem64[stack + frame.prev_sc] = t0
										t0 = mem64[stack + frame.c_me]
										if t0 == 0 then
											mem64[stack + frame.me0_old] = a1
											t1 = mem64[stack + frame.off]
											t1 += blnd.LargeBHead8.SIZE
											mem64[stack + frame.me0_off] = t1
											// Verify box totedge == 18 & attribute_storage.dna_attributes_num == 4
											t1 = mem32[a3 + blnd.BlendMesh.totedge]
											if t1 ~= 18 then
												t0 = 33
												mem64[stack + frame.errc] = t0
												break
											end
											t1 = mem32[a3 + blnd.BlendMesh.attribute_storage + blnd.BlendAttributeStorage.dna_attributes_num]
											if t1 ~= 4 then
												t0 = 34
												mem64[stack + frame.errc] = t0
												break
											end
										elseif t0 == 1 then
											t1 = mem64[stack + frame.off]
											t1 += blnd.LargeBHead8.SIZE
											mem64[stack + frame.me1_off] = t1
										end
										t0 += 1
										mem64[stack + frame.c_me] = t0
									else
										movi @t1, blnd.BLEND_CODE_MA
										if a0 == t1 then
											t0 = 0
											mem64[stack + frame.prev_sc] = t0
											t0 = mem64[stack + frame.c_ma]
											t0 += 1
											mem64[stack + frame.c_ma] = t0
										else
											movi @t1, blnd.BLEND_CODE_DATA
											if a0 == t1 then
												t0 = mem64[stack + frame.c_data]
												t0 += 1
												mem64[stack + frame.c_data] = t0

												// Check embedded master_collection immediately after SC
												t0 = mem64[stack + frame.prev_sc]
												if t0 == 1 then
													t0 = 0
													mem64[stack + frame.prev_sc] = t0
													if a4 == blnd.SdnaIndex.COLLECTION then
														mem64[stack + frame.gr_old] = a1
														t0 = mem16[a3 + blnd.BlendID.flag]
														movi @t1, blnd.ID_FLAG_EMBEDDED_DATA
														t0 &= t1
														if t0 ~= 0 then
															t0 = mem8[a3 + blnd.BlendCollection.flag]
															t0 &= blnd.COLLECTION_IS_MASTER
															if t0 ~= 0 then
																t0 = mem64[a3 + blnd.BlendCollection.owner_id]
																t1 = mem64[stack + frame.sc_old]
																if t0 == t1 then
																	t0 = 1
																	mem64[stack + frame.emb_ok] = t0
																end
															end
														end
													end
												end

												if a4 == blnd.SdnaIndex.COLLECTION_OBJECT then
													t0 = mem64[stack + frame.cob0_ob]
													if t0 == 0 then
														t1 = mem64[a3 + blnd.BlendCollectionObject.ob]
														mem64[stack + frame.cob0_ob] = t1
													else
														t1 = mem64[a3 + blnd.BlendCollectionObject.ob]
														mem64[stack + frame.cob1_ob] = t1
													end
												elseif a4 == blnd.SdnaIndex.ATTRIBUTE then
													t0 = mem64[stack + frame.c_attr]
													t0 += 1
													mem64[stack + frame.c_attr] = t0
												elseif a4 == blnd.SdnaIndex.ATTRIBUTE_ARRAY then
													t0 = mem64[stack + frame.c_aarr]
													t0 += 1
													mem64[stack + frame.c_aarr] = t0
												end
											else
												t0 = 0
												mem64[stack + frame.prev_sc] = t0
												movi @t1, blnd.BLEND_CODE_DNA1
												if a0 == t1 then
													t0 = mem64[stack + frame.c_dna1]
													t0 += 1
													mem64[stack + frame.c_dna1] = t0
													mem64[stack + frame.dna_p] = a3
													mem64[stack + frame.dna_l] = a2
												else
													movi @t1, blnd.BLEND_CODE_ENDB
													if a0 == t1 then
														t0 = mem64[stack + frame.c_endb]
														t0 += 1
														mem64[stack + frame.c_endb] = t0
														t0 = mem64[stack + frame.off]
														t0 += blnd.LargeBHead8.SIZE
														t0 += a2
														mem64[stack + frame.off] = t0
														break
													end
												end
											end
										end
									end
								end
							end
						end
					end

					t0 = mem64[stack + frame.off]
					t0 += blnd.LargeBHead8.SIZE
					t0 += a2
					mem64[stack + frame.off] = t0
					t1 = mem64[stack + frame.blen]
				end
			end

			// Verify block counts & pointer linkage: GLOB->SC->embedded-master-Collection(DATA)->CollectionObject->OB->ME
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.c_glob]
				if t0 ~= 1 then
					t0 = 21
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.c_sc]
				if t0 ~= 1 then
					t0 = 22
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				// Embedded master_collection MUST be DATA (not top-level GR) with ID_FLAG_EMBEDDED_DATA!
				t0 = mem64[stack + frame.c_gr]
				if t0 ~= 0 then
					t0 = 23
					mem64[stack + frame.errc] = t0
				else
					t0 = mem64[stack + frame.emb_ok]
					if t0 ~= 1 then
						t0 = 23
						mem64[stack + frame.errc] = t0
					end
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.c_ob]
				if t0 ~= 2 then
					t0 = 24
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.c_me]
				if t0 ~= 2 then
					t0 = 25
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.c_ma]
				if t0 ~= 2 then
					t0 = 26
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.c_data]
				if t0 <u 20 then
					t0 = 27
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.c_attr]
				if t0 ~= 2 then
					t0 = 35
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.c_aarr]
				if t0 ~= 8 then
					t0 = 36
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.c_dna1]
				if t0 ~= 1 then
					t0 = 28
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.c_endb]
				if t0 ~= 1 then
					t0 = 29
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.fg_sc]
				t1 = mem64[stack + frame.sc_old]
				if t0 == 0 then
					t0 = 30
					mem64[stack + frame.errc] = t0
				elseif t0 ~= t1 then
					t0 = 30
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.sc_gr]
				t1 = mem64[stack + frame.gr_old]
				if t0 == 0 then
					t0 = 31
					mem64[stack + frame.errc] = t0
				elseif t0 ~= t1 then
					t0 = 31
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.cob0_ob]
				t1 = mem64[stack + frame.ob0_old]
				if t0 ~= t1 then
					t0 = 37
					mem64[stack + frame.errc] = t0
				else
					t0 = mem64[stack + frame.cob1_ob]
					t1 = mem64[stack + frame.ob1_old]
					if t0 ~= t1 then
						t0 = 38
						mem64[stack + frame.errc] = t0
					end
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				t0 = mem64[stack + frame.ob0_data]
				t1 = mem64[stack + frame.me0_old]
				if t0 == 0 then
					t0 = 32
					mem64[stack + frame.errc] = t0
				elseif t0 ~= t1 then
					t0 = 32
					mem64[stack + frame.errc] = t0
				end
			end

			// 4. Verify DNA1 contains real Blender 5.4 struct names (including AttributeStorage/Attribute/AttributeArray)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_fileglobal
				a3 = 11
				invoke _has_substr
				if r0 == 0 then
					t0 = 40
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_id
				a3 = 3
				invoke _has_substr
				if r0 == 0 then
					t0 = 41
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_scene
				a3 = 6
				invoke _has_substr
				if r0 == 0 then
					t0 = 42
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_collection
				a3 = 11
				invoke _has_substr
				if r0 == 0 then
					t0 = 43
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_object
				a3 = 7
				invoke _has_substr
				if r0 == 0 then
					t0 = 44
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_mesh
				a3 = 5
				invoke _has_substr
				if r0 == 0 then
					t0 = 45
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_material
				a3 = 9
				invoke _has_substr
				if r0 == 0 then
					t0 = 46
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_cd
				a3 = 11
				invoke _has_substr
				if r0 == 0 then
					t0 = 47
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_cdl
				a3 = 16
				invoke _has_substr
				if r0 == 0 then
					t0 = 48
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_attr_storage
				a3 = 17
				invoke _has_substr
				if r0 == 0 then
					t0 = 49
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_attr
				a3 = 10
				invoke _has_substr
				if r0 == 0 then
					t0 = 54
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = mem64[stack + frame.dna_p]
				a1 = mem64[stack + frame.dna_l]
				addr @a2, s_dna_attr_arr
				a3 = 15
				invoke _has_substr
				if r0 == 0 then
					t0 = 55
					mem64[stack + frame.errc] = t0
				end
			end

			// 5. Round-trip read back into g_dst[2] & verify header + exact geometry/PBR/WT invariants
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = buf
				a1 = mem64[stack + frame.blen]
				addr @a2, g_dst
				a3 = 2
				addr_stack @a4, frame.hinfo
				invoke blnd.read_meshes
				if r0 ~= 2 then
					t0 = 50
					mem64[stack + frame.errc] = t0
				else
					addr_stack @a0, frame.hinfo
					t0 = mem32[a0 + blnd.BlendHeaderInfo.format_ver]
					if t0 ~= 1 then
						t0 = 51
						mem64[stack + frame.errc] = t0
					else
						t0 = mem32[a0 + blnd.BlendHeaderInfo.file_version]
						if t0 ~= 504 then
							t0 = 52
							mem64[stack + frame.errc] = t0
						else
							t0 = mem32[a0 + blnd.BlendHeaderInfo.sdna_structs]
							if t0 ~= blnd.SDNA_STRUCT_COUNT then
								t0 = 53
								mem64[stack + frame.errc] = t0
							end
						end
					end
				end
			end

			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = m0
				addr @a1, g_dst
				invoke _check_mesh_rt
				if r0 ~= 0 then
					mem64[stack + frame.errc] = r0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = m1
				addr @a1, g_dst
				a1 += abi0.EditMesh.SIZE
				invoke _check_mesh_rt
				if r0 ~= 0 then
					r0 += 20
					mem64[stack + frame.errc] = r0
				end
			end

			addr @a0, g_dst
			invoke em.free
			addr @a0, g_dst
			a0 += abi0.EditMesh.SIZE
			invoke em.free

			// 5b. Pure Blender 5.4.0 AttributeStorage-ONLY readback (zero out ME0/ME1 vdata & ldata!)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				pp = buf
				t0 = mem64[stack + frame.me0_off]
				pp += t0
				a0 = pp
				a0 += blnd.BlendMesh.vdata
				a1 = 48                             // zero both vdata (24 B) and ldata (24 B)
				invoke mem.zero

				pp = buf
				t0 = mem64[stack + frame.me1_off]
				pp += t0
				a0 = pp
				a0 += blnd.BlendMesh.vdata
				a1 = 48
				invoke mem.zero

				a0 = buf
				a1 = mem64[stack + frame.blen]
				addr @a2, g_dst
				a3 = 2
				a4 = 0
				invoke blnd.read_meshes
				if r0 ~= 2 then
					t0 = 56
					mem64[stack + frame.errc] = t0
				else
					a0 = m0
					addr @a1, g_dst
					invoke _check_mesh_rt
					if r0 ~= 0 then
						t0 = 57
						mem64[stack + frame.errc] = t0
					else
						a0 = m1
						addr @a1, g_dst
						a1 += abi0.EditMesh.SIZE
						invoke _check_mesh_rt
						if r0 ~= 0 then
							t0 = 58
							mem64[stack + frame.errc] = t0
						end
					end
					addr @a0, g_dst
					invoke em.free
					addr @a0, g_dst
					a0 += abi0.EditMesh.SIZE
					invoke em.free
				end
			end

			// Free source meshes
			a0 = m0
			invoke em.free
			a0 = m1
			invoke em.free

			// 6. Verify legacy v0 12-byte header parsing ("BLENDER-v305")
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				addr @a0, s_v0_hdr
				a1 = 12
				addr_stack @a2, frame.hinfo
				invoke blnd.parse_header
				if r0 ~= 0 then
					t0 = 60
					mem64[stack + frame.errc] = t0
				else
					addr_stack @a0, frame.hinfo
					t0 = mem32[a0 + blnd.BlendHeaderInfo.file_version]
					if t0 ~= 305 then
						t0 = 61
						mem64[stack + frame.errc] = t0
					end
				end
			end

			// 7. Verify max_meshes=1 on 2-mesh .blend does not corrupt mesh 0
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = buf
				a1 = mem64[stack + frame.blen]
				addr @a2, g_dst
				a3 = 1
				a4 = 0
				invoke blnd.read_meshes
				if r0 ~= 1 then
					t0 = 62
					mem64[stack + frame.errc] = t0
				else
					addr @a0, g_dst
					t0 = mem32[a0 + abi0.EditMesh.vert_count]
					if t0 ~= 8 then
						t0 = 63
						mem64[stack + frame.errc] = t0
					end
					addr @a0, g_dst
					invoke em.free
				end
			end

			// 8. P0 regression: crafted blen = 0xFFFFFFFFFFFFFFE0 (64-bit wraparound) must fail cleanly
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = buf
				a1 = 128
				invoke mem.zero
				a0 = buf
				addr @a1, s_v1_hdr
				a2 = 17
				invoke mem.copy
				movi @t0, blnd.BLEND_CODE_GLOB
				mem32[buf + 17] = t0:32
				movi @t0, 0xFFFFFFFFFFFFFFE0
				mem64[buf + 33] = t0                // LargeBHead8.len at 17 + 16
				a0 = buf
				a1 = 64
				addr @a2, g_dst
				a3 = 2
				a4 = 0
				invoke blnd.read_meshes
				if r0 >=s 0 then
					t0 = 70
					mem64[stack + frame.errc] = t0
				end
			end

			// 9. P0 regression: truncated ME block (blen = 8 < BlendMesh.SIZE) must fail cleanly
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = buf
				a1 = 128
				invoke mem.zero
				a0 = buf
				addr @a1, s_v1_hdr
				a2 = 17
				invoke mem.copy
				movi @t0, blnd.BLEND_CODE_ME
				mem32[buf + 17] = t0:32
				t0 = 8
				mem64[buf + 33] = t0
				t0 = 1
				mem64[buf + 41] = t0
				// ENDB at 17 + 32 + 8 = 57 -> ends at 89
				movi @t0, blnd.BLEND_CODE_ENDB
				mem32[buf + 57] = t0:32
				a0 = buf
				a1 = 89
				addr @a2, g_dst
				a3 = 2
				a4 = 0
				invoke blnd.read_meshes
				if r0 >=s 0 then
					t0 = 71
					mem64[stack + frame.errc] = t0
				end
			end

			// 10. P0 regression: valid ME + CustomDataLayer("position") + truncated vec3f (bnr=10, blen=12)
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = buf
				movi @a1, 1024
				invoke mem.zero
				a0 = buf
				addr @a1, s_v1_hdr
				a2 = 17
				invoke mem.copy
				// ME at +17, len=400 -> payload at +49, next block at 49+400=449
				pp = buf
				pp += 17
				movi @t0, blnd.BLEND_CODE_ME
				mem32[pp + blnd.LargeBHead8.code] = t0:32
				movi @t0, blnd.BlendMesh.SIZE
				mem64[pp + blnd.LargeBHead8.len] = t0
				t0 = 1
				mem64[pp + blnd.LargeBHead8.nr] = t0
				pp += blnd.LargeBHead8.SIZE         // +49: ME payload
				t0 = 10
				mem32[pp + blnd.BlendMesh.totvert] = t0:32
				movi @t0, 0x1000
				mem64[pp + blnd.BlendMesh.vdata + blnd.BlendCustomData.layers] = t0
				t0 = 1
				mem32[pp + blnd.BlendMesh.vdata + blnd.BlendCustomData.totlayer] = t0:32
				// DATA(CustomDataLayer) at +449, old=0x1000, len=104 -> payload at +481, next at +585
				movi @t0, blnd.BlendMesh.SIZE
				pp += t0
				movi @t0, blnd.BLEND_CODE_DATA
				mem32[pp + blnd.LargeBHead8.code] = t0:32
				movi @t0, 0x1000
				mem64[pp + blnd.LargeBHead8.old_ptr] = t0
				t0 = blnd.BlendCustomDataLayer.SIZE
				mem64[pp + blnd.LargeBHead8.len] = t0
				t0 = 1
				mem64[pp + blnd.LargeBHead8.nr] = t0
				pp += blnd.LargeBHead8.SIZE         // +481: CustomDataLayer payload
				t0 = blnd.CD_PROP_FLOAT3
				mem32[pp + blnd.BlendCustomDataLayer.type] = t0:32
				a0 = pp
				a0 += blnd.BlendCustomDataLayer.name
				addr @a1, s_pos_name
				a2 = 9
				invoke mem.copy
				movi @t0, 0x2000
				mem64[pp + blnd.BlendCustomDataLayer.data] = t0
				// DATA(vec3f) at +585, old=0x2000, len=12, nr=10 (needs 120B!) -> ends at 629
				pp += blnd.BlendCustomDataLayer.SIZE
				movi @t0, blnd.BLEND_CODE_DATA
				mem32[pp + blnd.LargeBHead8.code] = t0:32
				movi @t0, 0x2000
				mem64[pp + blnd.LargeBHead8.old_ptr] = t0
				t0 = 12
				mem64[pp + blnd.LargeBHead8.len] = t0
				t0 = 10
				mem64[pp + blnd.LargeBHead8.nr] = t0
				// ENDB at +629 -> ends at 661
				pp += 44
				movi @t0, blnd.BLEND_CODE_ENDB
				mem32[pp + blnd.LargeBHead8.code] = t0:32
				a0 = buf
				movi @a1, 661
				addr @a2, g_dst
				a3 = 2
				a4 = 0
				invoke blnd.read_meshes
				if r0 >=s 0 then
					t0 = 72
					mem64[stack + frame.errc] = t0
				end
			end

			// 11. Dynamic bound regression: adversarial 50M totvert claim in 661B buffer rejected without OOM
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				pp = buf
				pp += 49
				movi @t0, 50000000
				mem32[pp + blnd.BlendMesh.totvert] = t0:32
				a0 = buf
				movi @a1, 661
				addr @a2, g_dst
				a3 = 2
				a4 = 0
				invoke blnd.read_meshes
				if r0 >=s 0 then
					t0 = 73
					mem64[stack + frame.errc] = t0
				end
			end

			// 12. Hardening regression: out-of-bounds corner vertex index (i2=999 with totvert=1) rejected
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				// Patch buf from test 10: totvert=1, totpoly=1, totloop=3, vec3f nr=1, add corner_vert + face_offset
				pp = buf
				pp += 49
				t0 = 1
				mem32[pp + blnd.BlendMesh.totvert] = t0:32
				mem32[pp + blnd.BlendMesh.totpoly] = t0:32
				t0 = 3
				mem32[pp + blnd.BlendMesh.totloop] = t0:32
				movi @t0, 0x3000
				mem64[pp + blnd.BlendMesh.ldata + blnd.BlendCustomData.layers] = t0
				t0 = 1
				mem32[pp + blnd.BlendMesh.ldata + blnd.BlendCustomData.totlayer] = t0:32
				movi @t0, 0x5000
				mem64[pp + blnd.BlendMesh.poly_offset_indices] = t0
				pp = buf
				movi @t0, 585
				pp += t0
				t0 = 1
				mem64[pp + blnd.LargeBHead8.nr] = t0 // vec3f nr = 1 (valid!)

				// DATA(CustomDataLayer ".corner_vert") at +629, old=0x3000, len=104 -> payload at +661, next at +765
				pp += 44                            // +629
				a0 = pp
				movi @a1, 300
				invoke mem.zero
				movi @t0, blnd.BLEND_CODE_DATA
				mem32[pp + blnd.LargeBHead8.code] = t0:32
				movi @t0, 0x3000
				mem64[pp + blnd.LargeBHead8.old_ptr] = t0
				t0 = blnd.BlendCustomDataLayer.SIZE
				mem64[pp + blnd.LargeBHead8.len] = t0
				t0 = 1
				mem64[pp + blnd.LargeBHead8.nr] = t0
				pp += blnd.LargeBHead8.SIZE         // +661
				t0 = blnd.CD_PROP_INT32
				mem32[pp + blnd.BlendCustomDataLayer.type] = t0:32
				a0 = pp
				a0 += blnd.BlendCustomDataLayer.name
				addr @a1, s_cv_name
				a2 = 13
				invoke mem.copy
				movi @t0, 0x4000
				mem64[pp + blnd.BlendCustomDataLayer.data] = t0

				// DATA(MIntProperty[3]) at +765, old=0x4000, len=12, nr=3 -> payload at +797, next at +809
				pp += blnd.BlendCustomDataLayer.SIZE // +765
				movi @t0, blnd.BLEND_CODE_DATA
				mem32[pp + blnd.LargeBHead8.code] = t0:32
				movi @t0, 0x4000
				mem64[pp + blnd.LargeBHead8.old_ptr] = t0
				t0 = 12
				mem64[pp + blnd.LargeBHead8.len] = t0
				t0 = 3
				mem64[pp + blnd.LargeBHead8.nr] = t0
				pp += blnd.LargeBHead8.SIZE         // +797
				movi @t0, 999
				mem32[pp + 8] = t0:32               // i2 = 999 >= totvert(1)!

				// DATA(face_offset_indices) at +809, old=0x5000, len=8, nr=1 -> payload at +841, next at +849
				pp += 12                            // +809
				movi @t0, blnd.BLEND_CODE_DATA
				mem32[pp + blnd.LargeBHead8.code] = t0:32
				movi @t0, 0x5000
				mem64[pp + blnd.LargeBHead8.old_ptr] = t0
				t0 = 8
				mem64[pp + blnd.LargeBHead8.len] = t0
				t0 = 1
				mem64[pp + blnd.LargeBHead8.nr] = t0
				pp += blnd.LargeBHead8.SIZE         // +841
				t0 = 3
				mem32[pp + 4] = t0:32               // [0, 3]

				// ENDB at +849 -> ends at 881
				pp += 8                             // +849
				movi @t0, blnd.BLEND_CODE_ENDB
				mem32[pp + blnd.LargeBHead8.code] = t0:32

				a0 = buf
				movi @a1, 881
				addr @a2, g_dst
				a3 = 2
				a4 = 0
				invoke blnd.read_meshes
				if r0 >=s 0 then
					t0 = 74
					mem64[stack + frame.errc] = t0
				end
			end

			// 13. Strict parse_header validation: reject malformed v0/v1 headers
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				addr @a0, s_bad_hdr_x
				a1 = 17
				addr_stack @a2, frame.hinfo
				invoke blnd.parse_header
				t1 = abi0.REGI_ERR_INVAL
				if r0 ~= t1 then
					t0 = 75
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				addr @a0, s_bad_v0_end
				a1 = 12
				addr_stack @a2, frame.hinfo
				invoke blnd.parse_header
				t1 = abi0.REGI_ERR_INVAL
				if r0 ~= t1 then
					t0 = 76
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				addr @a0, s_bad_v0_dig
				a1 = 12
				addr_stack @a2, frame.hinfo
				invoke blnd.parse_header
				t1 = abi0.REGI_ERR_INVAL
				if r0 ~= t1 then
					t0 = 77
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				addr @a0, s_bad_v1_fmt
				a1 = 17
				addr_stack @a2, frame.hinfo
				invoke blnd.parse_header
				t1 = abi0.REGI_ERR_INVAL
				if r0 ~= t1 then
					t0 = 78
					mem64[stack + frame.errc] = t0
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				addr @a0, s_bad_v1_dig
				a1 = 17
				addr_stack @a2, frame.hinfo
				invoke blnd.parse_header
				t1 = abi0.REGI_ERR_INVAL
				if r0 ~= t1 then
					t0 = 79
					mem64[stack + frame.errc] = t0
				end
			end

			// 14. Big-endian ('V') headers parsed with little_end==0 and rejected by read_meshes with REGI_ERR_UNSUP
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = buf
				a1 = 128
				invoke mem.zero
				a0 = buf
				addr @a1, s_be_v1_hdr
				a2 = 17
				invoke mem.copy
				movi @t0, blnd.BLEND_CODE_ENDB
				mem32[buf + 17] = t0:32
				a0 = buf
				a1 = 49
				addr_stack @a2, frame.hinfo
				invoke blnd.parse_header
				if r0 ~= 0 then
					t0 = 80
					mem64[stack + frame.errc] = t0
				else
					addr_stack @a0, frame.hinfo
					t0 = mem32[a0 + blnd.BlendHeaderInfo.little_end]
					if t0 ~= 0 then
						t0 = 81
						mem64[stack + frame.errc] = t0
					else
						a0 = buf
						a1 = 49
						addr @a2, g_dst
						a3 = 2
						a4 = 0
						invoke blnd.read_meshes
						t1 = abi0.REGI_ERR_UNSUP
						if r0 ~= t1 then
							t0 = 82
							mem64[stack + frame.errc] = t0
						end
					end
				end
			end
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = buf
				a1 = 128
				invoke mem.zero
				a0 = buf
				addr @a1, s_be_v0_hdr
				a2 = 12
				invoke mem.copy
				movi @t0, blnd.BLEND_CODE_ENDB
				mem32[buf + 12] = t0:32
				a0 = buf
				a1 = 36
				addr @a2, g_dst
				a3 = 2
				a4 = 0
				invoke blnd.read_meshes
				t1 = abi0.REGI_ERR_UNSUP
				if r0 ~= t1 then
					t0 = 83
					mem64[stack + frame.errc] = t0
				end
			end

			// 15. ID-scoped DATA old_ptr isolation: 2 ME blocks reusing IDENTICAL DATA old_ptrs (0x1000..0x1700)
			//     Mesh 0 has v0.x = 1.0f, Mesh 1 has v0.x = 9.0f -> MUST read independently without cross-contamination!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = buf
				movi @a1, 4096
				invoke mem.zero
				a0 = buf
				addr @a1, s_v1_hdr
				a2 = 17
				invoke mem.copy

				pp = buf
				pp += 17
				// Emit 2 identical-old_ptr AttributeStorage-only meshes (k=0 -> x=1.0f, k=1 -> x=9.0f)
				t0 = 0
				mem64[stack + frame.c_me] = t0
				while t0 <u 2 do
					// ME block
					movi @t1, blnd.BLEND_CODE_ME
					mem32[pp + blnd.LargeBHead8.code] = t1:32
					movi @t1, 0x20000
					t1 += t0
					mem64[pp + blnd.LargeBHead8.old_ptr] = t1
					movi @t1, blnd.BlendMesh.SIZE
					mem64[pp + blnd.LargeBHead8.len] = t1
					t1 = 1
					mem64[pp + blnd.LargeBHead8.nr] = t1
					pp += blnd.LargeBHead8.SIZE
					t1 = 3
					mem32[pp + blnd.BlendMesh.totvert] = t1:32
					mem32[pp + blnd.BlendMesh.totloop] = t1:32
					t1 = 1
					mem32[pp + blnd.BlendMesh.totpoly] = t1:32
					movi @t1, 0x1700
					mem64[pp + blnd.BlendMesh.poly_offset_indices] = t1
					movi @t1, 0x1000
					mem64[pp + blnd.BlendMesh.attribute_storage + blnd.BlendAttributeStorage.dna_attributes] = t1
					t1 = 2
					mem32[pp + blnd.BlendMesh.attribute_storage + blnd.BlendAttributeStorage.dna_attributes_num] = t1:32
					movi @t1, blnd.BlendMesh.SIZE
					pp += t1

					// DATA: Attribute[2] (old_ptr=0x1000, reused by BOTH meshes!)
					movi @t1, blnd.BLEND_CODE_DATA
					mem32[pp + blnd.LargeBHead8.code] = t1:32
					movi @t1, 0x1000
					mem64[pp + blnd.LargeBHead8.old_ptr] = t1
					t1 = 48
					mem64[pp + blnd.LargeBHead8.len] = t1
					t1 = 2
					mem64[pp + blnd.LargeBHead8.nr] = t1
					pp += blnd.LargeBHead8.SIZE
					// Attr[0]: "position"
					movi @t1, 0x1100
					mem64[pp + blnd.BlendAttribute.name] = t1
					t1 = blnd.ATTR_TYPE_FLOAT3
					mem16[pp + blnd.BlendAttribute.data_type] = t1
					t1 = blnd.ATTR_DOMAIN_POINT
					mem8[pp + blnd.BlendAttribute.domain] = t1
					t1 = blnd.ATTR_STORAGE_ARRAY
					mem8[pp + blnd.BlendAttribute.storage_type] = t1
					movi @t1, 0x1200
					mem64[pp + blnd.BlendAttribute.data] = t1
					pp += blnd.BlendAttribute.SIZE
					// Attr[1]: ".corner_vert"
					movi @t1, 0x1400
					mem64[pp + blnd.BlendAttribute.name] = t1
					t1 = blnd.ATTR_TYPE_INT32
					mem16[pp + blnd.BlendAttribute.data_type] = t1
					t1 = blnd.ATTR_DOMAIN_CORNER
					mem8[pp + blnd.BlendAttribute.domain] = t1
					t1 = blnd.ATTR_STORAGE_ARRAY
					mem8[pp + blnd.BlendAttribute.storage_type] = t1
					movi @t1, 0x1500
					mem64[pp + blnd.BlendAttribute.data] = t1
					pp += blnd.BlendAttribute.SIZE

					// DATA: "position\0" (old_ptr=0x1100)
					movi @t1, blnd.BLEND_CODE_DATA
					mem32[pp + blnd.LargeBHead8.code] = t1:32
					movi @t1, 0x1100
					mem64[pp + blnd.LargeBHead8.old_ptr] = t1
					t1 = 9
					mem64[pp + blnd.LargeBHead8.len] = t1
					t1 = 1
					mem64[pp + blnd.LargeBHead8.nr] = t1
					pp += blnd.LargeBHead8.SIZE
					a0 = pp
					addr @a1, s_pos_name
					a2 = 9
					invoke mem.copy
					pp += 9

					// DATA: AttributeArray for position (old_ptr=0x1200 -> 0x1300, size=3)
					movi @t1, blnd.BLEND_CODE_DATA
					mem32[pp + blnd.LargeBHead8.code] = t1:32
					movi @t1, 0x1200
					mem64[pp + blnd.LargeBHead8.old_ptr] = t1
					t1 = blnd.BlendAttributeArray.SIZE
					mem64[pp + blnd.LargeBHead8.len] = t1
					t1 = 1
					mem64[pp + blnd.LargeBHead8.nr] = t1
					pp += blnd.LargeBHead8.SIZE
					movi @t1, 0x1300
					mem64[pp + blnd.BlendAttributeArray.data] = t1
					t1 = 3
					mem64[pp + blnd.BlendAttributeArray.size] = t1
					pp += blnd.BlendAttributeArray.SIZE

					// DATA: float3[3] raw positions (old_ptr=0x1300, nr=1, len=36)
					movi @t1, blnd.BLEND_CODE_DATA
					mem32[pp + blnd.LargeBHead8.code] = t1:32
					movi @t1, 0x1300
					mem64[pp + blnd.LargeBHead8.old_ptr] = t1
					t1 = 36
					mem64[pp + blnd.LargeBHead8.len] = t1
					t1 = 1
					mem64[pp + blnd.LargeBHead8.nr] = t1
					pp += blnd.LargeBHead8.SIZE
					t0 = mem64[stack + frame.c_me]
					if t0 == 0 then
						movi @t1, 0x3F800000        // 1.0f
					else
						movi @t1, 0x41100000        // 9.0f
					end
					mem32[pp + 0] = t1:32
					pp += 36

					// DATA: ".corner_vert\0" (old_ptr=0x1400)
					movi @t1, blnd.BLEND_CODE_DATA
					mem32[pp + blnd.LargeBHead8.code] = t1:32
					movi @t1, 0x1400
					mem64[pp + blnd.LargeBHead8.old_ptr] = t1
					t1 = 13
					mem64[pp + blnd.LargeBHead8.len] = t1
					t1 = 1
					mem64[pp + blnd.LargeBHead8.nr] = t1
					pp += blnd.LargeBHead8.SIZE
					a0 = pp
					addr @a1, s_cv_name
					a2 = 13
					invoke mem.copy
					pp += 13

					// DATA: AttributeArray for .corner_vert (old_ptr=0x1500 -> 0x1600, size=3)
					movi @t1, blnd.BLEND_CODE_DATA
					mem32[pp + blnd.LargeBHead8.code] = t1:32
					movi @t1, 0x1500
					mem64[pp + blnd.LargeBHead8.old_ptr] = t1
					t1 = blnd.BlendAttributeArray.SIZE
					mem64[pp + blnd.LargeBHead8.len] = t1
					t1 = 1
					mem64[pp + blnd.LargeBHead8.nr] = t1
					pp += blnd.LargeBHead8.SIZE
					movi @t1, 0x1600
					mem64[pp + blnd.BlendAttributeArray.data] = t1
					t1 = 3
					mem64[pp + blnd.BlendAttributeArray.size] = t1
					pp += blnd.BlendAttributeArray.SIZE

					// DATA: int32[3] corner_vert (old_ptr=0x1600, nr=1, len=12: [0,1,2])
					movi @t1, blnd.BLEND_CODE_DATA
					mem32[pp + blnd.LargeBHead8.code] = t1:32
					movi @t1, 0x1600
					mem64[pp + blnd.LargeBHead8.old_ptr] = t1
					t1 = 12
					mem64[pp + blnd.LargeBHead8.len] = t1
					t1 = 1
					mem64[pp + blnd.LargeBHead8.nr] = t1
					pp += blnd.LargeBHead8.SIZE
					t1 = 0
					mem32[pp + 0] = t1:32
					t1 = 1
					mem32[pp + 4] = t1:32
					t1 = 2
					mem32[pp + 8] = t1:32
					pp += 12

					// DATA: int32[2] poly_offset_indices (old_ptr=0x1700, nr=1, len=8: [0,3])
					movi @t1, blnd.BLEND_CODE_DATA
					mem32[pp + blnd.LargeBHead8.code] = t1:32
					movi @t1, 0x1700
					mem64[pp + blnd.LargeBHead8.old_ptr] = t1
					t1 = 8
					mem64[pp + blnd.LargeBHead8.len] = t1
					t1 = 1
					mem64[pp + blnd.LargeBHead8.nr] = t1
					pp += blnd.LargeBHead8.SIZE
					t1 = 0
					mem32[pp + 0] = t1:32
					t1 = 3
					mem32[pp + 4] = t1:32
					pp += 8

					t0 = mem64[stack + frame.c_me]
					t0 += 1
					mem64[stack + frame.c_me] = t0
				end

				// ENDB
				movi @t1, blnd.BLEND_CODE_ENDB
				mem32[pp + blnd.LargeBHead8.code] = t1:32
				pp += blnd.LargeBHead8.SIZE

				a0 = buf
				a1 = pp
				a1 -= buf
				addr @a2, g_dst
				a3 = 2
				a4 = 0
				invoke blnd.read_meshes
				if r0 ~= 2 then
					t0 = 84
					mem64[stack + frame.errc] = t0
				else
					// Verify g_dst[0].verts_x[0] == 1.0 (0x3FF0000000000000) and g_dst[1].verts_x[0] == 9.0 (0x4022000000000000)
					addr @a0, g_dst
					a1 = mem64[a0 + abi0.EditMesh.verts_x]
					t0 = mem64[a1 + 0]
					movi @t1, 0x3FF0000000000000
					if t0 ~= t1 then
						t0 = 85
						mem64[stack + frame.errc] = t0
					else
						addr @a0, g_dst
						a0 += abi0.EditMesh.SIZE
						a1 = mem64[a0 + abi0.EditMesh.verts_x]
						t0 = mem64[a1 + 0]
						movi @t1, 0x4022000000000000
						if t0 ~= t1 then
							t0 = 86
							mem64[stack + frame.errc] = t0
						end
					end
					addr @a0, g_dst
					invoke em.free
					addr @a0, g_dst
					a0 += abi0.EditMesh.SIZE
					invoke em.free
				end
			end

			// 16. Structural DNA1 STRC walk: decoy "STRC\x99\x00\x00\x00" inside NAME must NOT fool sdna_structs!
			t0 = mem64[stack + frame.errc]
			if t0 == 0 then
				a0 = buf
				a1 = 256
				invoke mem.zero
				a0 = buf
				addr @a1, s_v1_hdr
				a2 = 17
				invoke mem.copy
				pp = buf
				pp += 17
				movi @t0, blnd.BLEND_CODE_DNA1
				mem32[pp + blnd.LargeBHead8.code] = t0:32
				addr @t0, s_decoy_dna1
				addr @t1, s_decoy_dna1_end
				t1 -= t0
				mem64[pp + blnd.LargeBHead8.len] = t1
				t0 = 1
				mem64[pp + blnd.LargeBHead8.nr] = t0
				pp += blnd.LargeBHead8.SIZE
				a0 = pp
				addr @a1, s_decoy_dna1
				a2 = t1
				invoke mem.copy
				addr @t0, s_decoy_dna1
				addr @t1, s_decoy_dna1_end
				t1 -= t0
				pp += t1
				movi @t0, blnd.BLEND_CODE_ENDB
				mem32[pp + blnd.LargeBHead8.code] = t0:32
				pp += blnd.LargeBHead8.SIZE

				a0 = buf
				a1 = pp
				a1 -= buf
				addr @a2, g_dst
				a3 = 2
				addr_stack @a4, frame.hinfo
				invoke blnd.read_meshes
				if r0 ~= 0 then
					t0 = 87
					mem64[stack + frame.errc] = t0
				else
					addr_stack @a0, frame.hinfo
					t0 = mem32[a0 + blnd.BlendHeaderInfo.sdna_structs]
					if t0 ~= 1 then
						t0 = 88
						mem64[stack + frame.errc] = t0
					end
				end
			end

			t0 = mem64[stack + frame.errc]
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
emit strings.text
emit bb.text
emit fb.text
emit m3d.text
emit blake3.text
emit linux.text
emit vm.text
emit fm.text
emit em.text
emit blnd.text

align 0x1000
rx_end:

ro_start:
s_v0_hdr:           byte "BLENDER-v305"
s_v1_hdr:           byte "BLENDER17-01v0504"
s_be_v1_hdr:        byte "BLENDER17-01V0504"
s_be_v0_hdr:        byte "BLENDER-V305"
s_bad_hdr_x:        byte "BLENDERXXXXXXXXXX"
s_bad_v0_end:       byte "BLENDER-X305"
s_bad_v0_dig:       byte "BLENDER-v30X"
s_bad_v1_fmt:       byte "BLENDER17-02v0504"
s_bad_v1_dig:       byte "BLENDER17-01v050X"
s_pos_name:         byte "position", 0
s_cv_name:          byte ".corner_vert", 0
s_dna_fileglobal:   byte "FileGlobal", 0
s_dna_id:           byte "ID", 0
s_dna_scene:        byte "Scene", 0
s_dna_collection:   byte "Collection", 0
s_dna_object:       byte "Object", 0
s_dna_mesh:         byte "Mesh", 0
s_dna_material:     byte "Material", 0
s_dna_cd:           byte "CustomData", 0
s_dna_cdl:          byte "CustomDataLayer", 0
s_dna_attr_storage: byte "AttributeStorage", 0
s_dna_attr:         byte "Attribute", 0
s_dna_attr_arr:     byte "AttributeArray", 0
// Synthetic DNA1 with decoy "STRC\x99" inside NAME strings; real STRC count = 1
s_decoy_dna1:
	byte "SDNA"
	byte "NAME"
	dword 2
	byte "STRC", 0x99, 0, 0, 0              // 2 strings: "STRC\x99\0" (6B) + "\0" (1B) + 1 pad = 8B!
	byte "TYPE"
	dword 2
	byte "char", 0                          // 5B
	byte "Link", 0                          // 5B -> 10B + 2 pad = 12B
	byte 0, 0
	byte "TLEN"
	word 1, 0                               // 4B
	byte "STRC"
	dword 1
	word 1, 0
s_decoy_dna1_end:
s_pass:             byte "PASS: test_blend_sdna (.blend 504.13 AttributeStorage + embedded master_collection + strict header/BE reject + ID-scoped DATA + structural DNA1 + 18 SDNA structs + round-trip WT/PBR + P0 bounds)\n"
s_pass_end:

emit blnd.rodata

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_src0: reserve abi0.EditMesh, align=64
g_src1: reserve abi0.EditMesh, align=64
g_dst:  reserve u8[256], align=64
g_buf:  reserve u8[65536], align=64
mem_end:
end
