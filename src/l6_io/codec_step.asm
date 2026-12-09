// src/l6_io/codec_step.asm — Layer 6: Native Dual-Arch ISO 10303-21 STEP AP214 Manifold Solid B-Rep Exporter
// Dependencies: src/l0_abi/core.asm, src/l2_core/f64_ops.asm, src/l6_io/io_util.asm,
//               std/mem.asm, std/os/vm.asm, std/ds/bytebuf.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64, pin-safe)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l6_io/io_util.asm" as iou
import "std/os/vm.asm" as vm
import "std/ds/bytebuf.asm" as bb

F64_STEP_255        = 0x406FE00000000000 // 255.0
F64_STEP_EPS        = 0x3D719799812DEA11 // 1e-12
F64_STEP_09         = 0x3FECCCCCCCCCCCCD // 0.9
STEP_HASH_K0        = 0x9E3779B97F4A7C15
STEP_HASH_K1        = 0xBF58476D1CE4E5B9
STEP_HASH_K2        = 0x94D049BB133111EB

// Per-part temporary vertex hash slot (8 bytes: orig_vi+1, canon_vi)
struct StepVertSlot, layout=c
	orig_plus1: u32                 // +0  0 = empty, else orig_vi + 1
	canon_vi:   u32                 // +4  canonical unique vertex index
end
assert StepVertSlot.SIZE == 8

// Per-part temporary undirected edge hash slot (16 bytes)
struct StepEdgeSlot, layout=c
	lo_plus1: u32                   // +0  0 = empty, else lo_vi + 1
	hi_vi:    u32                   // +4  hi_vi
	ec_id:    u32                   // +8  EDGE_CURVE entity id
	_pad0:    u32                   // +12
end
assert StepEdgeSlot.SIZE == 16

// ---- Contracts ----

contract export_step
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

contract _step_alloc_id
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _step_push_ref
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract _step_push_xyz
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 640
	stack_net 0
end

contract _step_next_pow2
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.t0, flags
	stack_max 0
	stack_net 0
end

contract _step_edge_lookup
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.arg2, abi.arg4, abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _step_emit_part
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1152
	stack_net 0
end

contract _step_emit_styles
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

region rodata

s_step_hdr:
	byte "ISO-10303-21;\n"
	byte "HEADER;\n"
	byte "FILE_DESCRIPTION(('Regigigas Manifold Solid B-Rep'),'2;1');\n"
	byte "FILE_NAME('regigigas.step','2026-12-09T00:00:00',('regigigas'),('regigigas'),'regigigas','regigigas','');\n"
	byte "FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));\n"
	byte "ENDSEC;\n"
	byte "DATA;\n"
	byte "#1=APPLICATION_CONTEXT('automotive design');\n"
	byte "#2=APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,#1);\n"
	byte "#3=PRODUCT_CONTEXT('',#1,'mechanical');\n"
	byte "#4=PRODUCT('regigigas_scene','regigigas_scene','',(#3));\n"
	byte "#5=PRODUCT_DEFINITION_FORMATION('','',#4);\n"
	byte "#6=PRODUCT_DEFINITION_CONTEXT('part definition',#1,'design');\n"
	byte "#7=PRODUCT_DEFINITION('design','',#5,#6);\n"
	byte "#8=PRODUCT_DEFINITION_SHAPE('','',#7);\n"
	byte "#9=(LENGTH_UNIT()NAMED_UNIT(*)SI_UNIT($,.METRE.));\n"
	byte "#10=(NAMED_UNIT(*)PLANE_ANGLE_UNIT()SI_UNIT($,.RADIAN.));\n"
	byte "#11=(NAMED_UNIT(*)SI_UNIT($,.STERADIAN.)SOLID_ANGLE_UNIT());\n"
	byte "#12=UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.0E-6),#9,'distance_accuracy_value','');\n"
	byte "#13=(GEOMETRIC_REPRESENTATION_CONTEXT(3)GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((#12))GLOBAL_UNIT_ASSIGNED_CONTEXT((#9,#10,#11))REPRESENTATION_CONTEXT('Context3D','3D Context'));\n"
s_step_hdr_end:

s_step_cp:      byte "=CARTESIAN_POINT('',"
s_step_cp_end:
s_step_vp:      byte "=VERTEX_POINT('',"
s_step_vp_end:
s_step_dir:     byte "=DIRECTION('',"
s_step_dir_end:
s_step_vec0:    byte "=VECTOR('',"
s_step_vec0_end:
s_step_vec1:    byte ",1.0);\n"
s_step_vec1_end:
s_step_line:    byte "=LINE('',"
s_step_line_end:
s_step_ec:      byte "=EDGE_CURVE('',"
s_step_ec_end:
s_step_ec_end0: byte ",.T.);\n"
s_step_ec_end0_end:
s_step_oe0:     byte "=ORIENTED_EDGE('',*,*,"
s_step_oe0_end:
s_step_oe_t:    byte ",.T.);\n"
s_step_oe_t_end:
s_step_oe_f:    byte ",.F.);\n"
s_step_oe_f_end:
s_step_el0:     byte "=EDGE_LOOP('',("
s_step_el0_end:
s_step_el1:     byte "));\n"
s_step_el1_end:
s_step_fob0:    byte "=FACE_OUTER_BOUND('',"
s_step_fob0_end:
s_step_ax0:     byte "=AXIS2_PLACEMENT_3D('',"
s_step_ax0_end:
s_step_pl0:     byte "=PLANE('',"
s_step_pl0_end:
s_step_af0:     byte "=ADVANCED_FACE('',("
s_step_af0_end:
s_step_af1:     byte "),"
s_step_af1_end:
s_step_cs0:     byte "=CLOSED_SHELL('',("
s_step_cs0_end:
s_step_msb0:    byte "=MANIFOLD_SOLID_BREP('part_"
s_step_msb0_end:
s_step_msb1:    byte "',"
s_step_msb1_end:
s_step_end_p:   byte ");\n"
s_step_end_p_end:

s_step_absr0:   byte "=ADVANCED_BREP_SHAPE_REPRESENTATION('regigigas_part',("
s_step_absr0_end:
s_step_absr1:   byte "),#13);\n"
s_step_absr1_end:
s_step_sdr0:    byte "=SHAPE_DEFINITION_REPRESENTATION(#8,"
s_step_sdr0_end:
s_step_sdr_g0:  byte "=SHAPE_DEFINITION_REPRESENTATION("
s_step_sdr_g0_end:
s_step_prpc0:   byte "=PRODUCT_RELATED_PRODUCT_CATEGORY('part','',("
s_step_prpc0_end:

// Multi-part assembly entities
s_step_orig:    byte "=CARTESIAN_POINT('',(0.0,0.0,0.0));\n"
s_step_orig_end:
s_step_dz:      byte "=DIRECTION('',(0.0,0.0,1.0));\n"
s_step_dz_end:
s_step_dx:      byte "=DIRECTION('',(1.0,0.0,0.0));\n"
s_step_dx_end:
s_step_wax:     byte "=AXIS2_PLACEMENT_3D('world',"
s_step_wax_end:
s_step_srep0:   byte "=SHAPE_REPRESENTATION('regigigas_scene',("
s_step_srep0_end:
s_step_prod0:   byte "=PRODUCT('part_"
s_step_prod0_end:
s_step_prod1:   byte "','part_"
s_step_prod1_end:
s_step_prod2:   byte "','',(#3));\n"
s_step_prod2_end:
s_step_pdf0:    byte "=PRODUCT_DEFINITION_FORMATION('','',"
s_step_pdf0_end:
s_step_pd0:     byte "=PRODUCT_DEFINITION('design','',"
s_step_pd0_end:
s_step_pd1:     byte ",#6);\n"
s_step_pd1_end:
s_step_pds0:    byte "=PRODUCT_DEFINITION_SHAPE('','',"
s_step_pds0_end:
s_step_pax0:    byte "=AXIS2_PLACEMENT_3D('part_"
s_step_pax0_end:
s_step_pabsr0:  byte "=ADVANCED_BREP_SHAPE_REPRESENTATION('part_"
s_step_pabsr0_end:
s_step_pabsr1:  byte "',("
s_step_pabsr1_end:
s_step_idt0:    byte "=ITEM_DEFINED_TRANSFORMATION('','',"
s_step_idt0_end:
s_step_srr0:    byte "=(REPRESENTATION_RELATIONSHIP('','',"
s_step_srr0_end:
s_step_srr1:    byte ")REPRESENTATION_RELATIONSHIP_WITH_TRANSFORMATION("
s_step_srr1_end:
s_step_srr2:    byte ")SHAPE_REPRESENTATION_RELATIONSHIP());\n"
s_step_srr2_end:
s_step_nauo0:   byte "=NEXT_ASSEMBLY_USAGE_OCCURRENCE('part_"
s_step_nauo0_end:
s_step_nauo1:   byte "','',#7,"
s_step_nauo1_end:
s_step_nauo2:   byte ",$);\n"
s_step_nauo2_end:
s_step_cdsr0:   byte "=CONTEXT_DEPENDENT_SHAPE_REPRESENTATION("
s_step_cdsr0_end:

// AP214 surface color styling
s_step_col0:    byte "=COLOUR_RGB('mat_"
s_step_col0_end:
s_step_fasc0:   byte "=FILL_AREA_STYLE_COLOUR('',"
s_step_fasc0_end:
s_step_fas0:    byte "=FILL_AREA_STYLE('',("
s_step_fas0_end:
s_step_ssfa0:   byte "=SURFACE_STYLE_FILL_AREA("
s_step_ssfa0_end:
s_step_sss0:    byte "=SURFACE_SIDE_STYLE('',("
s_step_sss0_end:
s_step_ssu0:    byte "=SURFACE_STYLE_USAGE(.BOTH.,"
s_step_ssu0_end:
s_step_psa0:    byte "=PRESENTATION_STYLE_ASSIGNMENT(("
s_step_psa0_end:
s_step_si0:     byte "=STYLED_ITEM('mat_"
s_step_si0_end:
s_step_si1:     byte "',("
s_step_si1_end:
s_step_mdgpr0:  byte "=MECHANICAL_DESIGN_GEOMETRIC_PRESENTATION_REPRESENTATION('',("
s_step_mdgpr0_end:

s_step_end:
	byte "ENDSEC;\n"
	byte "END-ISO-10303-21;\n"
s_step_end_end:

end

region text

// _step_alloc_id(arg0=*u64 next_id) -> ret0=id
align 4
_step_alloc_id:
	do
		let a0 @ abi.arg0, r0 @ abi.ret0, t0 @ abi.t0, t1 @ abi.t1
		t0 = mem64[a0]
		t1 = t0
		t1 += 1
		mem64[a0] = t1
		r0 := t0
		ret
	end

// _step_push_ref(arg0=*ByteBuf, arg1=id) -> emits "#<id>"
align 4
_step_push_ref:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		frame save abi.lr, abi.s0, abi.s1, align 16
			let outb @ abi.s0, idv @ abi.s1
			outb = a0
			idv = a1
			a0 = outb
			a1 = '#'
			invoke bb.push_u8
			a0 = outb
			a1 = idv
			invoke bb.push_u64_dec
		end
		ret
	end

// _step_push_xyz(arg0=*ByteBuf, arg1=x_f64, arg2=y_f64, arg3=z_f64) -> emits "(x,y,z)"
align 4
_step_push_xyz:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let outb @ abi.s0, vx @ abi.s1, vy @ abi.s2, vz @ abi.s3
			outb = a0
			vx = a1
			vy = a2
			vz = a3

			a0 = outb
			a1 = '('
			invoke bb.push_u8

			a0 = vx
			invoke fm.canon_zero
			a1 = r0
			a0 = outb
			invoke iou.push_f64_short

			a0 = outb
			a1 = ','
			invoke bb.push_u8

			a0 = vy
			invoke fm.canon_zero
			a1 = r0
			a0 = outb
			invoke iou.push_f64_short

			a0 = outb
			a1 = ','
			invoke bb.push_u8

			a0 = vz
			invoke fm.canon_zero
			a1 = r0
			a0 = outb
			invoke iou.push_f64_short

			a0 = outb
			a1 = ')'
			invoke bb.push_u8
		end
		ret
	end

// _step_next_pow2(arg0=n) -> ret0=power-of-two >= max(n, 16)
align 4
_step_next_pow2:
	do
		let a0 @ abi.arg0, r0 @ abi.ret0, t0 @ abi.t0
		t0 = 16
		while t0 <u a0 do
			t0 <<= 1
		end
		r0 := t0
		ret
	end

// _step_edge_lookup(arg0=*StepEdgeSlot tbl, arg1=mask, arg2=lo, arg3=hi) -> ret0=ec_id (0 if absent)
align 4
_step_edge_lookup:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		// Hash (lo, hi)
		t0 = a2
		movi @t1, STEP_HASH_K0
		t0 *= t1
		t1 = a3
		movi @a4, STEP_HASH_K1
		t1 *= a4
		t0 ^= t1
		t1 = t0
		t1 >>= 33
		t0 ^= t1
		t0 &= a1

		a4 = a2
		a4 += 1                         // lo_plus1
		a2 = 0
		repeat
			t1 = t0
			t1 <<= 4                    // * 16 bytes
			t1 += a0
			a2 = mem32[t1 + StepEdgeSlot.lo_plus1]
			if a2 == 0 then
				a2 = 0
				break
			end
			if a2 == a4 then
				a2 = mem32[t1 + StepEdgeSlot.hi_vi]
				if a2 == a3 then
					a2 = mem32[t1 + StepEdgeSlot.ec_id]
					break
				end
			end
			a2 = 0
			t0 += 1
			t0 &= a1
		until t0 ~= t0
		r0 := a2
		ret
	end

// _step_emit_part(arg0=*EditMesh mp, arg1=part_idx, arg2=*ByteBuf outb, arg3=*u64 next_id_p) -> ret0=msb_id (0 on error/empty)
align 4
_step_emit_part:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(part_idx: u64, slab_p: u64, slab_sz: u64, vc: u64, tc: u64, vht_p: u64, vht_mask: u64, vmap_p: u64, cp_p: u64, vp_p: u64, rep_p: u64, eht_p: u64, eht_mask: u64, af_p: u64, uniq_v: u64, af_cnt: u64, i: u64, k: u64, cv0: u64, cv1: u64, cv2: u64, lo_v: u64, hi_v: u64, sense: u64, oe0: u64, oe1: u64, oe2: u64, id_a: u64, id_b: u64, id_c: u64, id_d: u64, v_p0: u8[24], v_p1: u8[24], v_p2: u8[24], v_e1: u8[24], v_e2: u8[24], v_nrm: u8[24], v_ref: u8[24], msb_id: u64), align 16
			let mp @ abi.s0, outb @ abi.s1, nid @ abi.s2, cur @ abi.s3, tmp @ abi.s4
			mp = a0
			mem64[stack + frame.part_idx] = a1
			outb = a2
			nid = a3

			t0 = 0
			mem64[stack + frame.msb_id] = t0
			mem64[stack + frame.uniq_v] = t0
			mem64[stack + frame.af_cnt] = t0

			t0 = mem32[mp + abi0.EditMesh.vert_count]
			t1 = mem32[mp + abi0.EditMesh.tri_count]
			mem64[stack + frame.vc] = t0
			mem64[stack + frame.tc] = t1

			if t0 >u 0 then
				if t1 >u 0 then
					// Compute dynamic hash table & array sizes
					a0 = t0
					a0 <<= 1
					invoke _step_next_pow2
					cur = r0            // vht_cap
					t0 = r0
					t0 -= 1
					mem64[stack + frame.vht_mask] = t0

					a0 = mem64[stack + frame.tc]
					t1 = 6
					a0 *= t1
					invoke _step_next_pow2
					tmp = r0            // eht_cap
					t0 = r0
					t0 -= 1
					mem64[stack + frame.eht_mask] = t0

					// Single page-aligned scratch slab:
					// vht (vht_cap*8) + eht (eht_cap*16) + vmap (vc*4) + cp (vc*4) + vp (vc*4) + rep (vc*4) + af (tc*4)
					t0 = cur
					t0 <<= 3            // vht bytes
					t1 = tmp
					t1 <<= 4            // eht bytes
					t0 += t1
					t1 = mem64[stack + frame.vc]
					t1 <<= 4            // 4 * vc * 4
					t0 += t1
					t1 = mem64[stack + frame.tc]
					t1 <<= 2            // tc * 4
					t0 += t1
					t0 += 4095
					movi @t1, 0xFFFFFFFFFFFFF000
					t0 &= t1
					mem64[stack + frame.slab_sz] = t0

					a0 = t0
					invoke vm.alloc_rw
					if r0 ~= 0 then
						mem64[stack + frame.slab_p] = r0
						mem64[stack + frame.vht_p] = r0
						t0 = cur
						t0 <<= 3
						r0 += t0
						mem64[stack + frame.eht_p] = r0
						t0 = tmp
						t0 <<= 4
						r0 += t0
						mem64[stack + frame.vmap_p] = r0
						t0 = mem64[stack + frame.vc]
						t0 <<= 2
						r0 += t0
						mem64[stack + frame.cp_p] = r0
						r0 += t0
						mem64[stack + frame.vp_p] = r0
						r0 += t0
						mem64[stack + frame.rep_p] = r0
						r0 += t0
						mem64[stack + frame.af_p] = r0

						// ---- Pass 1: Deduplicate vertices & emit CARTESIAN_POINT + VERTEX_POINT ----
						t0 = 0
						mem64[stack + frame.i] = t0
						t1 = mem64[stack + frame.vc]
						while t0 <u t1 do
							t1 = t0
							t1 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							a0 = mem64[a0 + t1]
							invoke fm.canon_zero
							mem64[stack + frame.v_p0 + 0] = r0

							t1 = mem64[stack + frame.i]
							t1 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a0 = mem64[a0 + t1]
							invoke fm.canon_zero
							mem64[stack + frame.v_p0 + 8] = r0

							t1 = mem64[stack + frame.i]
							t1 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a0 = mem64[a0 + t1]
							invoke fm.canon_zero
							mem64[stack + frame.v_p0 + 16] = r0

							// Hash canonical (x, y, z) bits
							cur = mem64[stack + frame.v_p0 + 0]
							movi @t0, STEP_HASH_K0
							cur *= t0
							t0 = mem64[stack + frame.v_p0 + 8]
							movi @t1, STEP_HASH_K1
							t0 *= t1
							cur ^= t0
							t0 = mem64[stack + frame.v_p0 + 16]
							movi @t1, STEP_HASH_K2
							t0 *= t1
							cur ^= t0
							t0 = cur
							t0 >>= 33
							cur ^= t0
							t0 = mem64[stack + frame.vht_mask]
							cur &= t0

							// Linear probe vertex hash table
							repeat
								tmp = cur
								tmp <<= 3
								t1 = mem64[stack + frame.vht_p]
								tmp += t1
								t0 = mem32[tmp + StepVertSlot.orig_plus1]
								if t0 == 0 then
									// Insert new unique vertex
									t1 = mem64[stack + frame.uniq_v]
									t0 = mem64[stack + frame.i]
									t0 += 1
									mem32[tmp + StepVertSlot.orig_plus1] = t0:32
									mem32[tmp + StepVertSlot.canon_vi] = t1:32

									// Record vmap[i] = uniq_v, rep[uniq_v] = i
									a0 = mem64[stack + frame.i]
									a0 <<= 2
									a1 = mem64[stack + frame.vmap_p]
									mem32[a1 + a0] = t1:32

									a0 = t1
									a0 <<= 2
									a1 = mem64[stack + frame.rep_p]
									t0 = mem64[stack + frame.i]
									mem32[a1 + a0] = t0:32

									// Allocate cp_id, vp_id
									a0 = nid
									invoke _step_alloc_id
									mem64[stack + frame.id_a] = r0
									a0 = nid
									invoke _step_alloc_id
									mem64[stack + frame.id_b] = r0

									t1 = mem64[stack + frame.uniq_v]
									t1 <<= 2
									a0 = mem64[stack + frame.cp_p]
									a1 = mem64[stack + frame.id_a]
									mem32[a0 + t1] = a1:32
									a0 = mem64[stack + frame.vp_p]
									a1 = mem64[stack + frame.id_b]
									mem32[a0 + t1] = a1:32

									t0 = mem64[stack + frame.uniq_v]
									t0 += 1
									mem64[stack + frame.uniq_v] = t0

									// Emit #<cp_id>=CARTESIAN_POINT('',(x,y,z));\n
									a0 = outb
									a1 = mem64[stack + frame.id_a]
									invoke _step_push_ref
									a0 = outb
									addr @a1, s_step_cp
									addr @a2, s_step_cp_end
									a2 -= a1
									invoke bb.push_bytes
									a0 = outb
									a1 = mem64[stack + frame.v_p0 + 0]
									a2 = mem64[stack + frame.v_p0 + 8]
									a3 = mem64[stack + frame.v_p0 + 16]
									invoke _step_push_xyz
									a0 = outb
									addr @a1, s_step_end_p
									addr @a2, s_step_end_p_end
									a2 -= a1
									invoke bb.push_bytes

									// Emit #<vp_id>=VERTEX_POINT('',#<cp_id>);\n
									a0 = outb
									a1 = mem64[stack + frame.id_b]
									invoke _step_push_ref
									a0 = outb
									addr @a1, s_step_vp
									addr @a2, s_step_vp_end
									a2 -= a1
									invoke bb.push_bytes
									a0 = outb
									a1 = mem64[stack + frame.id_a]
									invoke _step_push_ref
									a0 = outb
									addr @a1, s_step_end_p
									addr @a2, s_step_end_p_end
									a2 -= a1
									invoke bb.push_bytes
									break
								end

								// Compare against stored vertex (orig = t0 - 1)
								t0 -= 1
								t0 <<= 3
								mem64[stack + frame.k] = t0
								a0 = mem64[mp + abi0.EditMesh.verts_x]
								a0 = mem64[a0 + t0]
								invoke fm.canon_zero
								t1 = mem64[stack + frame.v_p0 + 0]
								if r0 == t1 then
									t0 = mem64[stack + frame.k]
									a0 = mem64[mp + abi0.EditMesh.verts_y]
									a0 = mem64[a0 + t0]
									invoke fm.canon_zero
									t1 = mem64[stack + frame.v_p0 + 8]
									if r0 == t1 then
										t0 = mem64[stack + frame.k]
										a0 = mem64[mp + abi0.EditMesh.verts_z]
										a0 = mem64[a0 + t0]
										invoke fm.canon_zero
										t1 = mem64[stack + frame.v_p0 + 16]
										if r0 == t1 then
											// Existing canonical vertex match!
											t1 = mem32[tmp + StepVertSlot.canon_vi]
											a0 = mem64[stack + frame.i]
											a0 <<= 2
											a1 = mem64[stack + frame.vmap_p]
											mem32[a1 + a0] = t1:32
											break
										end
									end
								end

								cur += 1
								t0 = mem64[stack + frame.vht_mask]
								cur &= t0
							until cur ~= cur

							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
							t1 = mem64[stack + frame.vc]
						end

						// ---- Pass 2: Deduplicate undirected edges & emit DIRECTION + VECTOR + LINE + EDGE_CURVE ----
						t0 = 0
						mem64[stack + frame.i] = t0
						t1 = mem64[stack + frame.tc]
						while t0 <u t1 do
							t1 = t0
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							a1 = mem32[a0 + t1]
							a1 <<= 2
							a2 = mem64[stack + frame.vmap_p]
							a1 = mem32[a2 + a1]
							mem64[stack + frame.cv0] = a1

							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a1 = mem32[a0 + t1]
							a1 <<= 2
							a1 = mem32[a2 + a1]
							mem64[stack + frame.cv1] = a1

							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							a1 = mem32[a0 + t1]
							a1 <<= 2
							a1 = mem32[a2 + a1]
							mem64[stack + frame.cv2] = a1

							a0 = mem64[stack + frame.cv0]
							a1 = mem64[stack + frame.cv1]
							a2 = mem64[stack + frame.cv2]
							if a0 ~= a1 then
								if a1 ~= a2 then
									if a2 ~= a0 then
										t0 = 0
										mem64[stack + frame.k] = t0
										while t0 <u 3 do
											if t0 == 0 then
												a0 = mem64[stack + frame.cv0]
												a1 = mem64[stack + frame.cv1]
											elseif t0 == 1 then
												a0 = mem64[stack + frame.cv1]
												a1 = mem64[stack + frame.cv2]
											else
												a0 = mem64[stack + frame.cv2]
												a1 = mem64[stack + frame.cv0]
											end

											if a0 <u a1 then
												mem64[stack + frame.lo_v] = a0
												mem64[stack + frame.hi_v] = a1
											else
												mem64[stack + frame.lo_v] = a1
												mem64[stack + frame.hi_v] = a0
											end

											// Probe edge hash table
											cur = mem64[stack + frame.lo_v]
											movi @t0, STEP_HASH_K0
											cur *= t0
											t0 = mem64[stack + frame.hi_v]
											movi @t1, STEP_HASH_K1
											t0 *= t1
											cur ^= t0
											t0 = cur
											t0 >>= 33
											cur ^= t0
											t0 = mem64[stack + frame.eht_mask]
											cur &= t0

											repeat
												tmp = cur
												tmp <<= 4
												t1 = mem64[stack + frame.eht_p]
												tmp += t1
												t0 = mem32[tmp + StepEdgeSlot.lo_plus1]
												if t0 == 0 then
													// Compute normalized edge direction P[hi] - P[lo]
													a0 = mem64[stack + frame.lo_v]
													a0 <<= 2
													a1 = mem64[stack + frame.rep_p]
													a0 = mem32[a1 + a0]
													a0 <<= 3
													a2 = mem64[mp + abi0.EditMesh.verts_x]
													t0 = mem64[a2 + a0]
													mem64[stack + frame.v_p0 + 0] = t0
													a2 = mem64[mp + abi0.EditMesh.verts_y]
													t0 = mem64[a2 + a0]
													mem64[stack + frame.v_p0 + 8] = t0
													a2 = mem64[mp + abi0.EditMesh.verts_z]
													t0 = mem64[a2 + a0]
													mem64[stack + frame.v_p0 + 16] = t0

													a0 = mem64[stack + frame.hi_v]
													a0 <<= 2
													a0 = mem32[a1 + a0]
													a0 <<= 3
													a2 = mem64[mp + abi0.EditMesh.verts_x]
													t0 = mem64[a2 + a0]
													mem64[stack + frame.v_p1 + 0] = t0
													a2 = mem64[mp + abi0.EditMesh.verts_y]
													t0 = mem64[a2 + a0]
													mem64[stack + frame.v_p1 + 8] = t0
													a2 = mem64[mp + abi0.EditMesh.verts_z]
													t0 = mem64[a2 + a0]
													mem64[stack + frame.v_p1 + 16] = t0

													addr_stack @a0, frame.v_e1
													addr_stack @a1, frame.v_p1
													addr_stack @a2, frame.v_p0
													invoke fm.vec3_sub

													addr_stack @a0, frame.v_e1
													addr_stack @a1, frame.v_nrm
													invoke fm.vec3_norm
													a0 := r0
													movi @a1, F64_STEP_EPS
													invoke fm.cmp_gt
													if r0 ~= 0 then
														a0 = nid
														invoke _step_alloc_id
														mem64[stack + frame.id_a] = r0  // dir_id
														a0 = nid
														invoke _step_alloc_id
														mem64[stack + frame.id_b] = r0  // vec_id
														a0 = nid
														invoke _step_alloc_id
														mem64[stack + frame.id_c] = r0  // line_id
														a0 = nid
														invoke _step_alloc_id
														mem64[stack + frame.id_d] = r0  // ec_id

														t0 = mem64[stack + frame.lo_v]
														t0 += 1
														mem32[tmp + StepEdgeSlot.lo_plus1] = t0:32
														t0 = mem64[stack + frame.hi_v]
														mem32[tmp + StepEdgeSlot.hi_vi] = t0:32
														t0 = mem64[stack + frame.id_d]
														mem32[tmp + StepEdgeSlot.ec_id] = t0:32

														// DIRECTION
														a0 = outb
														a1 = mem64[stack + frame.id_a]
														invoke _step_push_ref
														a0 = outb
														addr @a1, s_step_dir
														addr @a2, s_step_dir_end
														a2 -= a1
														invoke bb.push_bytes
														a0 = outb
														a1 = mem64[stack + frame.v_nrm + 0]
														a2 = mem64[stack + frame.v_nrm + 8]
														a3 = mem64[stack + frame.v_nrm + 16]
														invoke _step_push_xyz
														a0 = outb
														addr @a1, s_step_end_p
														addr @a2, s_step_end_p_end
														a2 -= a1
														invoke bb.push_bytes

														// VECTOR
														a0 = outb
														a1 = mem64[stack + frame.id_b]
														invoke _step_push_ref
														a0 = outb
														addr @a1, s_step_vec0
														addr @a2, s_step_vec0_end
														a2 -= a1
														invoke bb.push_bytes
														a0 = outb
														a1 = mem64[stack + frame.id_a]
														invoke _step_push_ref
														a0 = outb
														addr @a1, s_step_vec1
														addr @a2, s_step_vec1_end
														a2 -= a1
														invoke bb.push_bytes

														// LINE
														a0 = outb
														a1 = mem64[stack + frame.id_c]
														invoke _step_push_ref
														a0 = outb
														addr @a1, s_step_line
														addr @a2, s_step_line_end
														a2 -= a1
														invoke bb.push_bytes
														t0 = mem64[stack + frame.lo_v]
														t0 <<= 2
														t1 = mem64[stack + frame.cp_p]
														a1 = mem32[t1 + t0]
														a0 = outb
														invoke _step_push_ref
														a0 = outb
														a1 = ','
														invoke bb.push_u8
														a0 = outb
														a1 = mem64[stack + frame.id_b]
														invoke _step_push_ref
														a0 = outb
														addr @a1, s_step_end_p
														addr @a2, s_step_end_p_end
														a2 -= a1
														invoke bb.push_bytes

														// EDGE_CURVE
														a0 = outb
														a1 = mem64[stack + frame.id_d]
														invoke _step_push_ref
														a0 = outb
														addr @a1, s_step_ec
														addr @a2, s_step_ec_end
														a2 -= a1
														invoke bb.push_bytes
														t0 = mem64[stack + frame.lo_v]
														t0 <<= 2
														t1 = mem64[stack + frame.vp_p]
														a1 = mem32[t1 + t0]
														a0 = outb
														invoke _step_push_ref
														a0 = outb
														a1 = ','
														invoke bb.push_u8
														t0 = mem64[stack + frame.hi_v]
														t0 <<= 2
														t1 = mem64[stack + frame.vp_p]
														a1 = mem32[t1 + t0]
														a0 = outb
														invoke _step_push_ref
														a0 = outb
														a1 = ','
														invoke bb.push_u8
														a0 = outb
														a1 = mem64[stack + frame.id_c]
														invoke _step_push_ref
														a0 = outb
														addr @a1, s_step_ec_end0
														addr @a2, s_step_ec_end0_end
														a2 -= a1
														invoke bb.push_bytes
													end
													break
												end

												t1 = mem64[stack + frame.lo_v]
												t1 += 1
												if t0 == t1 then
													t0 = mem32[tmp + StepEdgeSlot.hi_vi]
													t1 = mem64[stack + frame.hi_v]
													if t0 == t1 then
														break
													end
												end
												cur += 1
												t0 = mem64[stack + frame.eht_mask]
												cur &= t0
											until cur ~= cur

											t0 = mem64[stack + frame.k]
											t0 += 1
											mem64[stack + frame.k] = t0
										end
									end
								end
							end

							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
							t1 = mem64[stack + frame.tc]
						end

						// ---- Pass 3: Emit ORIENTED_EDGE, EDGE_LOOP, FACE_OUTER_BOUND, AXIS2_PLACEMENT_3D, PLANE, ADVANCED_FACE ----
						t0 = 0
						mem64[stack + frame.i] = t0
						t1 = mem64[stack + frame.tc]
						while t0 <u t1 do
							t1 = t0
							t1 <<= 2
							a2 = mem64[stack + frame.vmap_p]
							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							a1 = mem32[a0 + t1]
							a1 <<= 2
							a1 = mem32[a2 + a1]
							mem64[stack + frame.cv0] = a1

							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a1 = mem32[a0 + t1]
							a1 <<= 2
							a1 = mem32[a2 + a1]
							mem64[stack + frame.cv1] = a1

							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							a1 = mem32[a0 + t1]
							a1 <<= 2
							a1 = mem32[a2 + a1]
							mem64[stack + frame.cv2] = a1

							a0 = mem64[stack + frame.cv0]
							a1 = mem64[stack + frame.cv1]
							a2 = mem64[stack + frame.cv2]
							if a0 ~= a1 then
								if a1 ~= a2 then
									if a2 ~= a0 then
										// Load P0, P1, P2
										cur = mem64[stack + frame.rep_p]
										a0 <<= 2
										a0 = mem32[cur + a0]
										a0 <<= 3
										t0 = mem64[mp + abi0.EditMesh.verts_x]
										t1 = mem64[t0 + a0]
										mem64[stack + frame.v_p0 + 0] = t1
										t0 = mem64[mp + abi0.EditMesh.verts_y]
										t1 = mem64[t0 + a0]
										mem64[stack + frame.v_p0 + 8] = t1
										t0 = mem64[mp + abi0.EditMesh.verts_z]
										t1 = mem64[t0 + a0]
										mem64[stack + frame.v_p0 + 16] = t1

										a0 = mem64[stack + frame.cv1]
										a0 <<= 2
										a0 = mem32[cur + a0]
										a0 <<= 3
										t0 = mem64[mp + abi0.EditMesh.verts_x]
										t1 = mem64[t0 + a0]
										mem64[stack + frame.v_p1 + 0] = t1
										t0 = mem64[mp + abi0.EditMesh.verts_y]
										t1 = mem64[t0 + a0]
										mem64[stack + frame.v_p1 + 8] = t1
										t0 = mem64[mp + abi0.EditMesh.verts_z]
										t1 = mem64[t0 + a0]
										mem64[stack + frame.v_p1 + 16] = t1

										a0 = mem64[stack + frame.cv2]
										a0 <<= 2
										a0 = mem32[cur + a0]
										a0 <<= 3
										t0 = mem64[mp + abi0.EditMesh.verts_x]
										t1 = mem64[t0 + a0]
										mem64[stack + frame.v_p2 + 0] = t1
										t0 = mem64[mp + abi0.EditMesh.verts_y]
										t1 = mem64[t0 + a0]
										mem64[stack + frame.v_p2 + 8] = t1
										t0 = mem64[mp + abi0.EditMesh.verts_z]
										t1 = mem64[t0 + a0]
										mem64[stack + frame.v_p2 + 16] = t1

										// e1 = P1 - P0, e2 = P2 - P0, nrm = normalize(e1 x e2)
										addr_stack @a0, frame.v_e1
										addr_stack @a1, frame.v_p1
										addr_stack @a2, frame.v_p0
										invoke fm.vec3_sub

										addr_stack @a0, frame.v_e2
										addr_stack @a1, frame.v_p2
										addr_stack @a2, frame.v_p0
										invoke fm.vec3_sub

										addr_stack @a0, frame.v_e1
										addr_stack @a1, frame.v_e2
										addr_stack @a2, frame.v_p2
										invoke fm.vec3_cross

										addr_stack @a0, frame.v_p2
										addr_stack @a1, frame.v_nrm
										invoke fm.vec3_norm
										a0 := r0
										movi @a1, F64_STEP_EPS
										invoke fm.cmp_gt
										if r0 ~= 0 then
											// ref_dir = normalize(e1) (guaranteed orthogonal to e1 x e2!)
											addr_stack @a0, frame.v_e1
											addr_stack @a1, frame.v_ref
											invoke fm.vec3_norm

											// Emit 3 ORIENTED_EDGEs
											cur = 1
											t0 = 0
											mem64[stack + frame.k] = t0
											while t0 <u 3 do
												if t0 == 0 then
													a0 = mem64[stack + frame.cv0]
													a1 = mem64[stack + frame.cv1]
												elseif t0 == 1 then
													a0 = mem64[stack + frame.cv1]
													a1 = mem64[stack + frame.cv2]
												else
													a0 = mem64[stack + frame.cv2]
													a1 = mem64[stack + frame.cv0]
												end

												if a0 <u a1 then
													a2 = a0
													a3 = a1
													t1 = 1
												else
													a2 = a1
													a3 = a0
													t1 = 0
												end
												mem64[stack + frame.sense] = t1

												a0 = mem64[stack + frame.eht_p]
												a1 = mem64[stack + frame.eht_mask]
												invoke _step_edge_lookup
												if r0 == 0 then
													cur = 0
													break
												end
												mem64[stack + frame.id_b] = r0  // ec_id

												a0 = nid
												invoke _step_alloc_id
												mem64[stack + frame.id_a] = r0  // oe_id
												t0 = mem64[stack + frame.k]
												if t0 == 0 then
													mem64[stack + frame.oe0] = r0
												elseif t0 == 1 then
													mem64[stack + frame.oe1] = r0
												else
													mem64[stack + frame.oe2] = r0
												end

												a0 = outb
												a1 = mem64[stack + frame.id_a]
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_oe0
												addr @a2, s_step_oe0_end
												a2 -= a1
												invoke bb.push_bytes
												a0 = outb
												a1 = mem64[stack + frame.id_b]
												invoke _step_push_ref
												a0 = outb
												t1 = mem64[stack + frame.sense]
												if t1 ~= 0 then
													addr @a1, s_step_oe_t
													addr @a2, s_step_oe_t_end
												else
													addr @a1, s_step_oe_f
													addr @a2, s_step_oe_f_end
												end
												a2 -= a1
												invoke bb.push_bytes

												t0 = mem64[stack + frame.k]
												t0 += 1
												mem64[stack + frame.k] = t0
											end

											if cur ~= 0 then
												// EDGE_LOOP
												a0 = nid
												invoke _step_alloc_id
												mem64[stack + frame.id_a] = r0  // el_id
												a1 := r0
												a0 = outb
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_el0
												addr @a2, s_step_el0_end
												a2 -= a1
												invoke bb.push_bytes
												a0 = outb
												a1 = mem64[stack + frame.oe0]
												invoke _step_push_ref
												a0 = outb
												a1 = ','
												invoke bb.push_u8
												a0 = outb
												a1 = mem64[stack + frame.oe1]
												invoke _step_push_ref
												a0 = outb
												a1 = ','
												invoke bb.push_u8
												a0 = outb
												a1 = mem64[stack + frame.oe2]
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_el1
												addr @a2, s_step_el1_end
												a2 -= a1
												invoke bb.push_bytes

												// FACE_OUTER_BOUND
												a0 = nid
												invoke _step_alloc_id
												mem64[stack + frame.id_b] = r0  // fb_id
												a1 := r0
												a0 = outb
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_fob0
												addr @a2, s_step_fob0_end
												a2 -= a1
												invoke bb.push_bytes
												a0 = outb
												a1 = mem64[stack + frame.id_a]
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_oe_t
												addr @a2, s_step_oe_t_end
												a2 -= a1
												invoke bb.push_bytes

												// n_dir, r_dir
												a0 = nid
												invoke _step_alloc_id
												mem64[stack + frame.id_a] = r0  // n_dir
												a0 = nid
												invoke _step_alloc_id
												mem64[stack + frame.id_c] = r0  // r_dir

												a0 = outb
												a1 = mem64[stack + frame.id_a]
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_dir
												addr @a2, s_step_dir_end
												a2 -= a1
												invoke bb.push_bytes
												a0 = outb
												a1 = mem64[stack + frame.v_nrm + 0]
												a2 = mem64[stack + frame.v_nrm + 8]
												a3 = mem64[stack + frame.v_nrm + 16]
												invoke _step_push_xyz
												a0 = outb
												addr @a1, s_step_end_p
												addr @a2, s_step_end_p_end
												a2 -= a1
												invoke bb.push_bytes

												a0 = outb
												a1 = mem64[stack + frame.id_c]
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_dir
												addr @a2, s_step_dir_end
												a2 -= a1
												invoke bb.push_bytes
												a0 = outb
												a1 = mem64[stack + frame.v_ref + 0]
												a2 = mem64[stack + frame.v_ref + 8]
												a3 = mem64[stack + frame.v_ref + 16]
												invoke _step_push_xyz
												a0 = outb
												addr @a1, s_step_end_p
												addr @a2, s_step_end_p_end
												a2 -= a1
												invoke bb.push_bytes

												// AXIS2_PLACEMENT_3D
												a0 = nid
												invoke _step_alloc_id
												mem64[stack + frame.id_d] = r0  // ax_id
												a1 := r0
												a0 = outb
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_ax0
												addr @a2, s_step_ax0_end
												a2 -= a1
												invoke bb.push_bytes
												t0 = mem64[stack + frame.cv0]
												t0 <<= 2
												t1 = mem64[stack + frame.cp_p]
												a1 = mem32[t1 + t0]
												a0 = outb
												invoke _step_push_ref
												a0 = outb
												a1 = ','
												invoke bb.push_u8
												a0 = outb
												a1 = mem64[stack + frame.id_a]
												invoke _step_push_ref
												a0 = outb
												a1 = ','
												invoke bb.push_u8
												a0 = outb
												a1 = mem64[stack + frame.id_c]
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_end_p
												addr @a2, s_step_end_p_end
												a2 -= a1
												invoke bb.push_bytes

												// PLANE
												a0 = nid
												invoke _step_alloc_id
												mem64[stack + frame.id_a] = r0  // pl_id
												a1 := r0
												a0 = outb
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_pl0
												addr @a2, s_step_pl0_end
												a2 -= a1
												invoke bb.push_bytes
												a0 = outb
												a1 = mem64[stack + frame.id_d]
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_end_p
												addr @a2, s_step_end_p_end
												a2 -= a1
												invoke bb.push_bytes

												// ADVANCED_FACE
												a0 = nid
												invoke _step_alloc_id
												mem64[stack + frame.id_c] = r0  // af_id
												a1 := r0
												a0 = outb
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_af0
												addr @a2, s_step_af0_end
												a2 -= a1
												invoke bb.push_bytes
												a0 = outb
												a1 = mem64[stack + frame.id_b]
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_af1
												addr @a2, s_step_af1_end
												a2 -= a1
												invoke bb.push_bytes
												a0 = outb
												a1 = mem64[stack + frame.id_a]
												invoke _step_push_ref
												a0 = outb
												addr @a1, s_step_oe_t
												addr @a2, s_step_oe_t_end
												a2 -= a1
												invoke bb.push_bytes

												// Append af_id to af_p
												t0 = mem64[stack + frame.af_cnt]
												t1 = t0
												t1 <<= 2
												a0 = mem64[stack + frame.af_p]
												a1 = mem64[stack + frame.id_c]
												mem32[a0 + t1] = a1:32
												t0 += 1
												mem64[stack + frame.af_cnt] = t0
											end
										end
									end
								end
							end

							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
							t1 = mem64[stack + frame.tc]
						end

						// ---- Pass 4: Emit CLOSED_SHELL + MANIFOLD_SOLID_BREP ----
						t0 = mem64[stack + frame.af_cnt]
						if t0 >u 0 then
							a0 = nid
							invoke _step_alloc_id
							mem64[stack + frame.id_a] = r0      // cs_id
							a1 := r0
							a0 = outb
							invoke _step_push_ref
							a0 = outb
							addr @a1, s_step_cs0
							addr @a2, s_step_cs0_end
							a2 -= a1
							invoke bb.push_bytes

							t0 = 0
							mem64[stack + frame.i] = t0
							t1 = mem64[stack + frame.af_cnt]
							while t0 <u t1 do
								if t0 >u 0 then
									a0 = outb
									a1 = ','
									invoke bb.push_u8
								end
								t0 = mem64[stack + frame.i]
								t0 <<= 2
								t1 = mem64[stack + frame.af_p]
								a1 = mem32[t1 + t0]
								a0 = outb
								invoke _step_push_ref

								t0 = mem64[stack + frame.i]
								t0 += 1
								mem64[stack + frame.i] = t0
								t1 = mem64[stack + frame.af_cnt]
							end

							a0 = outb
							addr @a1, s_step_el1
							addr @a2, s_step_el1_end
							a2 -= a1
							invoke bb.push_bytes

							a0 = nid
							invoke _step_alloc_id
							mem64[stack + frame.msb_id] = r0
							a1 := r0
							a0 = outb
							invoke _step_push_ref
							a0 = outb
							addr @a1, s_step_msb0
							addr @a2, s_step_msb0_end
							a2 -= a1
							invoke bb.push_bytes
							a0 = outb
							a1 = mem64[stack + frame.part_idx]
							invoke bb.push_u64_dec
							a0 = outb
							addr @a1, s_step_msb1
							addr @a2, s_step_msb1_end
							a2 -= a1
							invoke bb.push_bytes
							a0 = outb
							a1 = mem64[stack + frame.id_a]
							invoke _step_push_ref
							a0 = outb
							addr @a1, s_step_end_p
							addr @a2, s_step_end_p_end
							a2 -= a1
							invoke bb.push_bytes
						end

						a0 = mem64[stack + frame.slab_p]
						a1 = mem64[stack + frame.slab_sz]
						invoke vm.free
					end
				end
			end

			r0 = mem64[stack + frame.msb_id]
		end
		ret
	end

// _step_emit_styles(arg0=**EditMesh arr, arg1=*u64 msb_ids, arg2=count, arg3=*ByteBuf outb, arg4=*u64 nid) -> ret0=REGI_OK|err
align 4
_step_emit_styles:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(nid_p: u64, si_p: u64, si_sz: u64, si_cnt: u64, i: u64, col_id: u64, tmp_id: u64, psa_id: u64, rgba_v: u64, rf: u64, gf: u64, bf: u64), align 16
			let arr @ abi.s0, msbs @ abi.s1, cnt @ abi.s2, outb @ abi.s3, rc @ abi.s4
			arr = a0
			msbs = a1
			cnt = a2
			outb = a3
			mem64[stack + frame.nid_p] = a4
			rc = abi0.REGI_OK

			t0 = cnt
			t0 <<= 3
			t0 += 4095
			movi @t1, 0xFFFFFFFFFFFFF000
			t0 &= t1
			mem64[stack + frame.si_sz] = t0
			a0 = t0
			invoke vm.alloc_rw
			if r0 == 0 then
				rc = abi0.REGI_ERR_OOM
			else
				mem64[stack + frame.si_p] = r0
				t0 = 0
				mem64[stack + frame.si_cnt] = t0
				mem64[stack + frame.i] = t0

				while t0 <u cnt do
					t1 = t0
					t1 <<= 3
					a0 = mem64[msbs + t1]
					if a0 ~= 0 then
						a1 = mem64[arr + t1]
						a2 = mem32[a1 + abi0.EditMesh.mat_rgba]
						mem64[stack + frame.rgba_v] = a2

						// r, g, b in [0, 1]
						a0 = a2
						a0 &= 0xFF
						invoke fm.from_i64
						a0 := r0
						movi @a1, F64_STEP_255
						invoke fm.div
						mem64[stack + frame.rf] = r0

						a0 = mem64[stack + frame.rgba_v]
						a0 >>= 8
						a0 &= 0xFF
						invoke fm.from_i64
						a0 := r0
						movi @a1, F64_STEP_255
						invoke fm.div
						mem64[stack + frame.gf] = r0

						a0 = mem64[stack + frame.rgba_v]
						a0 >>= 16
						a0 &= 0xFF
						invoke fm.from_i64
						a0 := r0
						movi @a1, F64_STEP_255
						invoke fm.div
						mem64[stack + frame.bf] = r0

						// COLOUR_RGB
						a0 = mem64[stack + frame.nid_p]
						invoke _step_alloc_id
						mem64[stack + frame.col_id] = r0
						a1 := r0
						a0 = outb
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_col0
						addr @a2, s_step_col0_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.i]
						invoke bb.push_u64_dec
						a0 = outb
						addr @a1, s_step_msb1
						addr @a2, s_step_msb1_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.rf]
						invoke iou.push_f64_short
						a0 = outb
						a1 = ','
						invoke bb.push_u8
						a0 = outb
						a1 = mem64[stack + frame.gf]
						invoke iou.push_f64_short
						a0 = outb
						a1 = ','
						invoke bb.push_u8
						a0 = outb
						a1 = mem64[stack + frame.bf]
						invoke iou.push_f64_short
						a0 = outb
						addr @a1, s_step_end_p
						addr @a2, s_step_end_p_end
						a2 -= a1
						invoke bb.push_bytes

						// FILL_AREA_STYLE_COLOUR
						a0 = mem64[stack + frame.nid_p]
						invoke _step_alloc_id
						mem64[stack + frame.tmp_id] = r0
						a1 := r0
						a0 = outb
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_fasc0
						addr @a2, s_step_fasc0_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.col_id]
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_end_p
						addr @a2, s_step_end_p_end
						a2 -= a1
						invoke bb.push_bytes

						// FILL_AREA_STYLE
						a0 = mem64[stack + frame.nid_p]
						invoke _step_alloc_id
						mem64[stack + frame.col_id] = r0
						a1 := r0
						a0 = outb
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_fas0
						addr @a2, s_step_fas0_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.tmp_id]
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_el1
						addr @a2, s_step_el1_end
						a2 -= a1
						invoke bb.push_bytes

						// SURFACE_STYLE_FILL_AREA
						a0 = mem64[stack + frame.nid_p]
						invoke _step_alloc_id
						mem64[stack + frame.tmp_id] = r0
						a1 := r0
						a0 = outb
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_ssfa0
						addr @a2, s_step_ssfa0_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.col_id]
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_end_p
						addr @a2, s_step_end_p_end
						a2 -= a1
						invoke bb.push_bytes

						// SURFACE_SIDE_STYLE
						a0 = mem64[stack + frame.nid_p]
						invoke _step_alloc_id
						mem64[stack + frame.col_id] = r0
						a1 := r0
						a0 = outb
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_sss0
						addr @a2, s_step_sss0_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.tmp_id]
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_el1
						addr @a2, s_step_el1_end
						a2 -= a1
						invoke bb.push_bytes

						// SURFACE_STYLE_USAGE
						a0 = mem64[stack + frame.nid_p]
						invoke _step_alloc_id
						mem64[stack + frame.tmp_id] = r0
						a1 := r0
						a0 = outb
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_ssu0
						addr @a2, s_step_ssu0_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.col_id]
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_end_p
						addr @a2, s_step_end_p_end
						a2 -= a1
						invoke bb.push_bytes

						// PRESENTATION_STYLE_ASSIGNMENT
						a0 = mem64[stack + frame.nid_p]
						invoke _step_alloc_id
						mem64[stack + frame.psa_id] = r0
						a1 := r0
						a0 = outb
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_psa0
						addr @a2, s_step_psa0_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.tmp_id]
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_el1
						addr @a2, s_step_el1_end
						a2 -= a1
						invoke bb.push_bytes

						// STYLED_ITEM
						a0 = mem64[stack + frame.nid_p]
						invoke _step_alloc_id
						mem64[stack + frame.tmp_id] = r0
						a1 := r0
						a0 = outb
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_si0
						addr @a2, s_step_si0_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.i]
						invoke bb.push_u64_dec
						a0 = outb
						addr @a1, s_step_si1
						addr @a2, s_step_si1_end
						a2 -= a1
						invoke bb.push_bytes
						a0 = outb
						a1 = mem64[stack + frame.psa_id]
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_af1
						addr @a2, s_step_af1_end
						a2 -= a1
						invoke bb.push_bytes
						t1 = mem64[stack + frame.i]
						t1 <<= 3
						a1 = mem64[msbs + t1]
						a0 = outb
						invoke _step_push_ref
						a0 = outb
						addr @a1, s_step_end_p
						addr @a2, s_step_end_p_end
						a2 -= a1
						invoke bb.push_bytes

						// Record styled item id
						t0 = mem64[stack + frame.si_cnt]
						t1 = t0
						t1 <<= 3
						a0 = mem64[stack + frame.si_p]
						a1 = mem64[stack + frame.tmp_id]
						mem64[a0 + t1] = a1
						t0 += 1
						mem64[stack + frame.si_cnt] = t0
					end

					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
				end

				// MECHANICAL_DESIGN_GEOMETRIC_PRESENTATION_REPRESENTATION
				t0 = mem64[stack + frame.si_cnt]
				if t0 >u 0 then
					a0 = mem64[stack + frame.nid_p]
					invoke _step_alloc_id
					a1 := r0
					a0 = outb
					invoke _step_push_ref
					a0 = outb
					addr @a1, s_step_mdgpr0
					addr @a2, s_step_mdgpr0_end
					a2 -= a1
					invoke bb.push_bytes

					t0 = 0
					mem64[stack + frame.i] = t0
					t1 = mem64[stack + frame.si_cnt]
					while t0 <u t1 do
						if t0 >u 0 then
							a0 = outb
							a1 = ','
							invoke bb.push_u8
						end
						t0 = mem64[stack + frame.i]
						t0 <<= 3
						a0 = mem64[stack + frame.si_p]
						a1 = mem64[a0 + t0]
						a0 = outb
						invoke _step_push_ref

						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
						t1 = mem64[stack + frame.si_cnt]
					end

					a0 = outb
					addr @a1, s_step_absr1
					addr @a2, s_step_absr1_end
					a2 -= a1
					invoke bb.push_bytes
				end

				a0 = mem64[stack + frame.si_p]
				a1 = mem64[stack + frame.si_sz]
				invoke vm.free
			end

			r0 = rc
		end
		ret
	end

// export_step(arg0=**EditMesh list, arg1=count, arg2=*bb.ByteBuf out) -> ret0=REGI_OK|err
align 4
export_step:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(next_id: u64, meta_p: u64, meta_sz: u64, msbs_p: u64, prods_p: u64, valid_cnt: u64, first_msb: u64, i: u64, orig_cp: u64, dir_z: u64, dir_x: u64, root_ax: u64, root_rep: u64, p_id: u64, pdf_id: u64, pd_id: u64, pds_id: u64, p_ax: u64, p_rep: u64, idt_id: u64, srr_id: u64, nauo_id: u64, npds_id: u64), align 16
			let arr @ abi.s0, cnt @ abi.s1, outb @ abi.s2, rc @ abi.s3, pcnt @ abi.s4
			arr = a0
			cnt = a1
			outb = a2
			rc = abi0.REGI_ERR_INVAL

			if arr ~= 0 then
				if cnt >u 0 then
					if outb ~= 0 then
						// Allocate dynamic arrays for msb_ids (cnt*8) + prod_ids (cnt*8)
						t0 = cnt
						t0 <<= 4
						t0 += 4095
						movi @t1, 0xFFFFFFFFFFFFF000
						t0 &= t1
						mem64[stack + frame.meta_sz] = t0
						a0 = t0
						invoke vm.alloc_rw
						if r0 == 0 then
							rc = abi0.REGI_ERR_OOM
						else
							mem64[stack + frame.meta_p] = r0
							mem64[stack + frame.msbs_p] = r0
							t0 = cnt
							t0 <<= 3
							r0 += t0
							mem64[stack + frame.prods_p] = r0

							t0 = 20
							mem64[stack + frame.next_id] = t0
							t0 = 0
							mem64[stack + frame.valid_cnt] = t0
							mem64[stack + frame.first_msb] = t0

							// Emit ISO 10303-21 AP214 header + preamble (#1..#13)
							a0 = outb
							addr @a1, s_step_hdr
							addr @a2, s_step_hdr_end
							a2 -= a1
							invoke bb.push_bytes

							// Emit each non-empty mesh as MANIFOLD_SOLID_BREP
							t0 = 0
							mem64[stack + frame.i] = t0
							while t0 <u cnt do
								t1 = t0
								t1 <<= 3
								a0 = mem64[arr + t1]
								a1 = t0
								a2 = outb
								addr_stack @a3, frame.next_id
								invoke _step_emit_part
								if r0 ~= 0 then
									a1 := r0
									t0 = mem64[stack + frame.i]
									t0 <<= 3
									a0 = mem64[stack + frame.msbs_p]
									mem64[a0 + t0] = a1
									t1 = mem64[stack + frame.valid_cnt]
									if t1 == 0 then
										mem64[stack + frame.first_msb] = a1
									end
									t1 += 1
									mem64[stack + frame.valid_cnt] = t1
								end

								t0 = mem64[stack + frame.i]
								t0 += 1
								mem64[stack + frame.i] = t0
							end

							t0 = mem64[stack + frame.valid_cnt]
							if t0 == 0 then
								rc = abi0.REGI_ERR_INVAL
							elseif t0 == 1 then
								// Single-part ADVANCED_BREP_SHAPE_REPRESENTATION
								addr_stack @a0, frame.next_id
								invoke _step_alloc_id
								mem64[stack + frame.p_rep] = r0
								a1 := r0
								a0 = outb
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_absr0
								addr @a2, s_step_absr0_end
								a2 -= a1
								invoke bb.push_bytes
								a0 = outb
								a1 = mem64[stack + frame.first_msb]
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_absr1
								addr @a2, s_step_absr1_end
								a2 -= a1
								invoke bb.push_bytes

								addr_stack @a0, frame.next_id
								invoke _step_alloc_id
								a1 := r0
								a0 = outb
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_sdr0
								addr @a2, s_step_sdr0_end
								a2 -= a1
								invoke bb.push_bytes
								a0 = outb
								a1 = mem64[stack + frame.p_rep]
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_end_p
								addr @a2, s_step_end_p_end
								a2 -= a1
								invoke bb.push_bytes

								addr_stack @a0, frame.next_id
								invoke _step_alloc_id
								a1 := r0
								a0 = outb
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_prpc0
								addr @a2, s_step_prpc0_end
								a2 -= a1
								invoke bb.push_bytes
								a0 = outb
								a1 = 4
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_el1
								addr @a2, s_step_el1_end
								a2 -= a1
								invoke bb.push_bytes
								rc = abi0.REGI_OK
							else
								// Multi-part AP214 assembly hierarchy
								addr_stack @a0, frame.next_id
								invoke _step_alloc_id
								mem64[stack + frame.orig_cp] = r0
								a1 := r0
								a0 = outb
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_orig
								addr @a2, s_step_orig_end
								a2 -= a1
								invoke bb.push_bytes

								addr_stack @a0, frame.next_id
								invoke _step_alloc_id
								mem64[stack + frame.dir_z] = r0
								a1 := r0
								a0 = outb
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_dz
								addr @a2, s_step_dz_end
								a2 -= a1
								invoke bb.push_bytes

								addr_stack @a0, frame.next_id
								invoke _step_alloc_id
								mem64[stack + frame.dir_x] = r0
								a1 := r0
								a0 = outb
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_dx
								addr @a2, s_step_dx_end
								a2 -= a1
								invoke bb.push_bytes

								addr_stack @a0, frame.next_id
								invoke _step_alloc_id
								mem64[stack + frame.root_ax] = r0
								a1 := r0
								a0 = outb
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_wax
								addr @a2, s_step_wax_end
								a2 -= a1
								invoke bb.push_bytes
								a0 = outb
								a1 = mem64[stack + frame.orig_cp]
								invoke _step_push_ref
								a0 = outb
								a1 = ','
								invoke bb.push_u8
								a0 = outb
								a1 = mem64[stack + frame.dir_z]
								invoke _step_push_ref
								a0 = outb
								a1 = ','
								invoke bb.push_u8
								a0 = outb
								a1 = mem64[stack + frame.dir_x]
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_end_p
								addr @a2, s_step_end_p_end
								a2 -= a1
								invoke bb.push_bytes

								addr_stack @a0, frame.next_id
								invoke _step_alloc_id
								mem64[stack + frame.root_rep] = r0
								a1 := r0
								a0 = outb
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_srep0
								addr @a2, s_step_srep0_end
								a2 -= a1
								invoke bb.push_bytes
								a0 = outb
								a1 = mem64[stack + frame.root_ax]
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_absr1
								addr @a2, s_step_absr1_end
								a2 -= a1
								invoke bb.push_bytes

								addr_stack @a0, frame.next_id
								invoke _step_alloc_id
								a1 := r0
								a0 = outb
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_sdr0
								addr @a2, s_step_sdr0_end
								a2 -= a1
								invoke bb.push_bytes
								a0 = outb
								a1 = mem64[stack + frame.root_rep]
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_end_p
								addr @a2, s_step_end_p_end
								a2 -= a1
								invoke bb.push_bytes

								pcnt = 0
								t0 = 0
								mem64[stack + frame.i] = t0
								while t0 <u cnt do
									t1 = t0
									t1 <<= 3
									a0 = mem64[stack + frame.msbs_p]
									a0 = mem64[a0 + t1]
									if a0 ~= 0 then
										// Allocate 12 assembly entities for this part
										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										mem64[stack + frame.p_id] = r0
										t1 = pcnt
										t1 <<= 3
										a1 = mem64[stack + frame.prods_p]
										mem64[a1 + t1] = r0
										pcnt += 1

										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										mem64[stack + frame.pdf_id] = r0
										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										mem64[stack + frame.pd_id] = r0
										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										mem64[stack + frame.pds_id] = r0
										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										mem64[stack + frame.p_ax] = r0
										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										mem64[stack + frame.p_rep] = r0

										// PRODUCT
										a0 = outb
										a1 = mem64[stack + frame.p_id]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_prod0
										addr @a2, s_step_prod0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.i]
										invoke bb.push_u64_dec
										a0 = outb
										addr @a1, s_step_prod1
										addr @a2, s_step_prod1_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.i]
										invoke bb.push_u64_dec
										a0 = outb
										addr @a1, s_step_prod2
										addr @a2, s_step_prod2_end
										a2 -= a1
										invoke bb.push_bytes

										// PRODUCT_DEFINITION_FORMATION
										a0 = outb
										a1 = mem64[stack + frame.pdf_id]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_pdf0
										addr @a2, s_step_pdf0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.p_id]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_end_p
										addr @a2, s_step_end_p_end
										a2 -= a1
										invoke bb.push_bytes

										// PRODUCT_DEFINITION
										a0 = outb
										a1 = mem64[stack + frame.pd_id]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_pd0
										addr @a2, s_step_pd0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.pdf_id]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_pd1
										addr @a2, s_step_pd1_end
										a2 -= a1
										invoke bb.push_bytes

										// PRODUCT_DEFINITION_SHAPE
										a0 = outb
										a1 = mem64[stack + frame.pds_id]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_pds0
										addr @a2, s_step_pds0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.pd_id]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_end_p
										addr @a2, s_step_end_p_end
										a2 -= a1
										invoke bb.push_bytes

										// AXIS2_PLACEMENT_3D
										a0 = outb
										a1 = mem64[stack + frame.p_ax]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_pax0
										addr @a2, s_step_pax0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.i]
										invoke bb.push_u64_dec
										a0 = outb
										addr @a1, s_step_msb1
										addr @a2, s_step_msb1_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.orig_cp]
										invoke _step_push_ref
										a0 = outb
										a1 = ','
										invoke bb.push_u8
										a0 = outb
										a1 = mem64[stack + frame.dir_z]
										invoke _step_push_ref
										a0 = outb
										a1 = ','
										invoke bb.push_u8
										a0 = outb
										a1 = mem64[stack + frame.dir_x]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_end_p
										addr @a2, s_step_end_p_end
										a2 -= a1
										invoke bb.push_bytes

										// ADVANCED_BREP_SHAPE_REPRESENTATION
										a0 = outb
										a1 = mem64[stack + frame.p_rep]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_pabsr0
										addr @a2, s_step_pabsr0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.i]
										invoke bb.push_u64_dec
										a0 = outb
										addr @a1, s_step_pabsr1
										addr @a2, s_step_pabsr1_end
										a2 -= a1
										invoke bb.push_bytes
										t1 = mem64[stack + frame.i]
										t1 <<= 3
										a0 = mem64[stack + frame.msbs_p]
										a1 = mem64[a0 + t1]
										a0 = outb
										invoke _step_push_ref
										a0 = outb
										a1 = ','
										invoke bb.push_u8
										a0 = outb
										a1 = mem64[stack + frame.p_ax]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_absr1
										addr @a2, s_step_absr1_end
										a2 -= a1
										invoke bb.push_bytes

										// SHAPE_DEFINITION_REPRESENTATION
										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										a1 := r0
										a0 = outb
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_sdr_g0
										addr @a2, s_step_sdr_g0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.pds_id]
										invoke _step_push_ref
										a0 = outb
										a1 = ','
										invoke bb.push_u8
										a0 = outb
										a1 = mem64[stack + frame.p_rep]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_end_p
										addr @a2, s_step_end_p_end
										a2 -= a1
										invoke bb.push_bytes

										// ITEM_DEFINED_TRANSFORMATION
										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										mem64[stack + frame.idt_id] = r0
										a1 := r0
										a0 = outb
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_idt0
										addr @a2, s_step_idt0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.root_ax]
										invoke _step_push_ref
										a0 = outb
										a1 = ','
										invoke bb.push_u8
										a0 = outb
										a1 = mem64[stack + frame.p_ax]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_end_p
										addr @a2, s_step_end_p_end
										a2 -= a1
										invoke bb.push_bytes

										// REPRESENTATION_RELATIONSHIP_WITH_TRANSFORMATION
										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										mem64[stack + frame.srr_id] = r0
										a1 := r0
										a0 = outb
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_srr0
										addr @a2, s_step_srr0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.p_rep]
										invoke _step_push_ref
										a0 = outb
										a1 = ','
										invoke bb.push_u8
										a0 = outb
										a1 = mem64[stack + frame.root_rep]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_srr1
										addr @a2, s_step_srr1_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.idt_id]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_srr2
										addr @a2, s_step_srr2_end
										a2 -= a1
										invoke bb.push_bytes

										// NEXT_ASSEMBLY_USAGE_OCCURRENCE
										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										mem64[stack + frame.nauo_id] = r0
										a1 := r0
										a0 = outb
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_nauo0
										addr @a2, s_step_nauo0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.i]
										invoke bb.push_u64_dec
										a0 = outb
										addr @a1, s_step_prod1
										addr @a2, s_step_prod1_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.i]
										invoke bb.push_u64_dec
										a0 = outb
										addr @a1, s_step_nauo1
										addr @a2, s_step_nauo1_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.pd_id]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_nauo2
										addr @a2, s_step_nauo2_end
										a2 -= a1
										invoke bb.push_bytes

										// PRODUCT_DEFINITION_SHAPE for NAUO
										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										mem64[stack + frame.npds_id] = r0
										a1 := r0
										a0 = outb
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_pds0
										addr @a2, s_step_pds0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.nauo_id]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_end_p
										addr @a2, s_step_end_p_end
										a2 -= a1
										invoke bb.push_bytes

										// CONTEXT_DEPENDENT_SHAPE_REPRESENTATION
										addr_stack @a0, frame.next_id
										invoke _step_alloc_id
										a1 := r0
										a0 = outb
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_cdsr0
										addr @a2, s_step_cdsr0_end
										a2 -= a1
										invoke bb.push_bytes
										a0 = outb
										a1 = mem64[stack + frame.srr_id]
										invoke _step_push_ref
										a0 = outb
										a1 = ','
										invoke bb.push_u8
										a0 = outb
										a1 = mem64[stack + frame.npds_id]
										invoke _step_push_ref
										a0 = outb
										addr @a1, s_step_end_p
										addr @a2, s_step_end_p_end
										a2 -= a1
										invoke bb.push_bytes
									end

									t0 = mem64[stack + frame.i]
									t0 += 1
									mem64[stack + frame.i] = t0
								end

								// PRODUCT_RELATED_PRODUCT_CATEGORY('part','',(#4,#p0,...))
								addr_stack @a0, frame.next_id
								invoke _step_alloc_id
								a1 := r0
								a0 = outb
								invoke _step_push_ref
								a0 = outb
								addr @a1, s_step_prpc0
								addr @a2, s_step_prpc0_end
								a2 -= a1
								invoke bb.push_bytes
								a0 = outb
								a1 = 4
								invoke _step_push_ref
								t0 = 0
								mem64[stack + frame.i] = t0
								while t0 <u pcnt do
									a0 = outb
									a1 = ','
									invoke bb.push_u8
									t0 = mem64[stack + frame.i]
									t0 <<= 3
									a0 = mem64[stack + frame.prods_p]
									a1 = mem64[a0 + t0]
									a0 = outb
									invoke _step_push_ref
									t0 = mem64[stack + frame.i]
									t0 += 1
									mem64[stack + frame.i] = t0
								end
								a0 = outb
								addr @a1, s_step_el1
								addr @a2, s_step_el1_end
								a2 -= a1
								invoke bb.push_bytes
								rc = abi0.REGI_OK
							end

							if rc == abi0.REGI_OK then
								// Emit AP214 presentation styles from EditMesh.mat_rgba
								a0 = arr
								a1 = mem64[stack + frame.msbs_p]
								a2 = cnt
								a3 = outb
								addr_stack @a4, frame.next_id
								invoke _step_emit_styles
								rc = r0
							end

							if rc == abi0.REGI_OK then
								a0 = outb
								addr @a1, s_step_end
								addr @a2, s_step_end_end
								a2 -= a1
								invoke bb.push_bytes

								a0 = outb
								invoke bb.error
								if r0 ~= 0 then
									rc = abi0.REGI_ERR_CAP
								end
							end

							a0 = mem64[stack + frame.meta_p]
							a1 = mem64[stack + frame.meta_sz]
							invoke vm.free
						end
					end
				end
			end

			r0 = rc
		end
		ret
	end

end
