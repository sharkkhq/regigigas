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
F64_STEP_1E9        = 0x3E112E0BE826D695 // 1e-9
F64_STEP_1E7        = 0x3E7AD7F29ABCAF48 // 1e-7
F64_STEP_1E4        = 0x3F1A36E2EB1C432D // 1e-4
F64_STEP_1E3        = 0x3F50624DD2F1A9FC // 1e-3
F64_STEP_2E3        = 0x3F60624DD2F1A9FC // 2e-3
F64_STEP_3E3        = 0x3F689374BC6A7EFA // 3e-3
F64_STEP_5E2        = 0x3FA999999999999A // 0.05
F64_STEP_070        = 0x3FE6666666666666 // 0.70
F64_STEP_085        = 0x3FEB333333333333 // 0.85
F64_STEP_0975       = 0x3FEF333333333333 // 0.975 (cos(12.84 deg): rejects <=12-gon prisms, accepts >=16-seg cylinders)
F64_STEP_0999       = 0x3FEFF7CED916872B // 0.999
F64_STEP_09995      = 0x3FEFFBE76C8B4396 // 0.9995
F64_STEP_0999999    = 0x3FEFFFFDE7210BE9 // 0.999999
F64_STEP_1001       = 0x3FF004189374BC6A // 1.001
F64_STEP_THIRD      = 0x3FD5555555555555 // 1.0 / 3.0
F64_STEP_INF        = 0x46293E5939A08CEA // 1e30
F64_STEP_NINF       = 0xC6293E5939A08CEA // -1e30
STEP_HASH_K0        = 0x9E3779B97F4A7C15
STEP_HASH_K1        = 0xBF58476D1CE4E5B9
STEP_HASH_K2        = 0x94D049BB133111EB

STEP_SURF_PLANE     = 0
STEP_SURF_CYL       = 1
STEP_SURF_CONE      = 2
STEP_SURF_SPHERE    = 3
STEP_SURF_TORUS     = 4

// Per-part temporary vertex hash slot (8 bytes: orig_vi+1, canon_vi)
struct StepVertSlot, layout=c
	orig_plus1: u32                 // +0  0 = empty, else orig_vi + 1
	canon_vi:   u32                 // +4  canonical unique vertex index
end
assert StepVertSlot.SIZE == 8

// Per-part temporary undirected edge hash slot (16 bytes)
struct StepEdgeSlot, layout=c
	lo_plus1:  u32                  // +0  0 = empty, else lo_vi + 1
	hi_vi:     u32                  // +4  hi_vi
	ec_id:     u32                  // +8  EDGE_CURVE entity id
	use_flags: u32                  // +12 low16=.T. count, high16=.F. count (polyhedron check)
end
assert StepEdgeSlot.SIZE == 16

// Directed half-edge hash slot for planar region adjacency (16 bytes)
struct StepHalfEdgeSlot, layout=c
	u_plus1: u32                    // +0  0 = empty, else u_vi + 1
	v_vi:    u32                    // +4  v_vi
	tri_idx: u32                    // +8  valid triangle index
	_pad0:   u32                    // +12
end
assert StepHalfEdgeSlot.SIZE == 16

// Analytic circle seam specification (80 bytes)
struct StepCircleSpec, layout=c
	cx:  u64                        // +0
	cy:  u64                        // +8
	cz:  u64                        // +16
	ax:  u64                        // +24
	ay:  u64                        // +32
	az:  u64                        // +40
	rx:  u64                        // +48
	ry:  u64                        // +56
	rz:  u64                        // +64
	rad: u64                        // +72
end
assert StepCircleSpec.SIZE == 80

// Emitted circle pair (2 antipodal vertices + 2 semicircle EDGE_CURVEs, 96 bytes)
struct StepCircleOut, layout=c
	cp_c:    u32                    // +0
	ax_id:   u32                    // +4
	cir_id:  u32                    // +8
	cp_pos:  u32                    // +12
	vp_pos:  u32                    // +16
	cp_neg:  u32                    // +20
	vp_neg:  u32                    // +24
	ec1:     u32                    // +28  vp_pos -> vp_neg (.T. along +u)
	ec2:     u32                    // +32  vp_neg -> vp_pos (.T. along +u)
	zdir_id: u32                    // +36
	p_pos:   u8[24]                 // +40
	p_neg:   u8[24]                 // +64
	xdir_id: u32                    // +88
	_pad0:   u32                    // +92
end
assert StepCircleOut.SIZE == 96

// Heap-hosted per-part analytic staging context (fits in first 4096-byte page of staging slab)
struct StepAnalyticCtx, layout=c
	stage_bb:  u8[32]               // +0   atomic staging ByteBuf
	stage_nid: u64                  // +32  atomic staging next entity id
	part_idx:  u64                  // +40
	mp:        u64                  // +48  *EditMesh
	vc:        u64                  // +56
	tc:        u64                  // +64
	diag:      u64                  // +72  f64 AABB diagonal
	c_spec:    u8[80]               // +80  StepCircleSpec
	ring0:     u8[96]               // +160 StepCircleOut
	ring1:     u8[96]               // +256 StepCircleOut
	ring2:     u8[96]               // +352 StepCircleOut
	ring3:     u8[96]               // +448 StepCircleOut
	v0:        u8[24]               // +544
	v1:        u8[24]               // +568
	v2:        u8[24]               // +592
	v3:        u8[24]               // +616
	v4:        u8[24]               // +640
	v5:        u8[24]               // +664
	v6:        u8[24]               // +688
	v7:        u8[24]               // +712
	u_dir:     u8[24]               // +736
	v_dir:     u8[24]               // +760
	a_dir:     u8[24]               // +784
	center:    u8[24]               // +808
	oe_ids:    u8[32]               // +832 u32[8]
	fb_ids:    u8[16]               // +864 u32[4]
	af_ids:    u8[32]               // +880 u32[8]
	p_rmaj:    u64                  // +912
	p_rmin:    u64                  // +920
	p_rbot:    u64                  // +928
	p_rtop:    u64                  // +936
	p_rin:     u64                  // +944
	p_rout:    u64                  // +952
	p_hmin:    u64                  // +960
	p_hmax:    u64                  // +968
	p_hspan:   u64                  // +976
	p_uc:      u64                  // +984
	p_vc:      u64                  // +992
	p_rref:    u64                  // +1000
	p_na_exp:  u64                  // +1008
	p_nr_exp:  u64                  // +1016
	p_tol:     u64                  // +1024
	p_s0:      u64                  // +1032
	p_s1:      u64                  // +1040
	p_s2:      u64                  // +1048
	p_s3:      u64                  // +1056
	p_c0:      u64                  // +1064
	p_c1:      u64                  // +1072
	p_c2:      u64                  // +1080
	p_c3:      u64                  // +1088
	p_c4:      u64                  // +1096
	p_c5:      u64                  // +1104
	p_surf:    u64                  // +1112
	p_surf2:   u64                  // +1120
	p_seam0:   u64                  // +1128
	p_seam1:   u64                  // +1136
	p_seam2:   u64                  // +1144
	p_seam3:   u64                  // +1152
	p_kind:    u64                  // +1160
	ps_slab:   u64                  // +1168
	ps_slabsz: u64                  // +1176
	ps_vht:    u64                  // +1184
	ps_vmask:  u64                  // +1192
	ps_heht:   u64                  // +1200
	ps_hemask: u64                  // +1208
	ps_beht:   u64                  // +1216
	ps_bemask: u64                  // +1224
	ps_becap:  u64                  // +1232
	ps_vmap:   u64                  // +1240
	ps_rep:    u64                  // +1248
	ps_cp:     u64                  // +1256
	ps_vp:     u64                  // +1264
	ps_vout:   u64                  // +1272
	ps_triv:   u64                  // +1280
	ps_trin:   u64                  // +1288
	ps_regid:  u64                  // +1296
	ps_bfs:    u64                  // +1304
	ps_rstart: u64                  // +1312
	ps_rcnt:   u64                  // +1320
	ps_rseed:  u64                  // +1328
	ps_af:     u64                  // +1336
	ps_bheu:   u64                  // +1344
	ps_bhev:   u64                  // +1352
	ps_bused:  u64                  // +1360
	ps_chain:  u64                  // +1368
	ps_oebuf:  u64                  // +1376
	ps_lstart: u64                  // +1384
	ps_llen:   u64                  // +1392
	ps_larea:  u64                  // +1400
	ps_fbbuf:  u64                  // +1408
	ps_uniq_v: u64                  // +1416
	ps_vtc:    u64                  // +1424
	ps_nregs:  u64                  // +1432
end
assert StepAnalyticCtx.SIZE == 1440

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

contract _step_load_vert
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _step_set_axis_basis
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _step_emit_cp
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract _step_emit_dir
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract _step_emit_vp
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract _step_emit_ax2
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract _step_emit_surf
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 768
	stack_net 0
end

contract _step_emit_line_ec
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 896
	stack_net 0
end

contract _step_emit_circle_pair
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 960
	stack_net 0
end

contract _step_emit_oe
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract _step_emit_loop_bound
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract _step_emit_adv_face
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract _step_emit_shell_msb
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract _step_try_sphere
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1152
	stack_net 0
end

contract _step_try_torus
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1152
	stack_net 0
end

contract _step_find_revolved_axis
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 448
	stack_net 0
end

contract _step_try_revolved
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1152
	stack_net 0
end

contract _step_poly_he_lookup
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.arg2, abi.arg4, abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract _step_poly_ensure_vert
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 832
	stack_net 0
end

contract _step_poly_edge_get
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 992
	stack_net 0
end

contract _step_try_polyhedron
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1184
	stack_net 0
end

contract _step_is_closed_manifold
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract _step_emit_part_analytic
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1280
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
s_step_fb0:     byte "=FACE_BOUND('',"
s_step_fb0_end:
s_step_ax0:     byte "=AXIS2_PLACEMENT_3D('',"
s_step_ax0_end:
s_step_cir0:    byte "=CIRCLE('',"
s_step_cir0_end:
s_step_pl0:     byte "=PLANE('',"
s_step_pl0_end:
s_step_cyl0:    byte "=CYLINDRICAL_SURFACE('',"
s_step_cyl0_end:
s_step_con0:    byte "=CONICAL_SURFACE('',"
s_step_con0_end:
s_step_sph0:    byte "=SPHERICAL_SURFACE('',"
s_step_sph0_end:
s_step_tor0:    byte "=TOROIDAL_SURFACE('',"
s_step_tor0_end:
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

// _step_load_vert(arg0=*EditMesh mp, arg1=vi, arg2=*Vec3 out)
align 4
_step_load_vert:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let t0 @ abi.t0, t1 @ abi.t1
		t0 = a1
		t0 <<= 3
		t1 = mem64[a0 + abi0.EditMesh.verts_x]
		t1 = mem64[t1 + t0]
		mem64[a2 + 0] = t1
		t1 = mem64[a0 + abi0.EditMesh.verts_y]
		t1 = mem64[t1 + t0]
		mem64[a2 + 8] = t1
		t1 = mem64[a0 + abi0.EditMesh.verts_z]
		t1 = mem64[t1 + t0]
		mem64[a2 + 16] = t1
		ret
	end

// _step_set_axis_basis(arg0=*StepAnalyticCtx ctx, arg1=ax_idx: 0=X,1=Y,2=Z)
// Sets right-handed orthonormal (u_dir, v_dir, a_dir) in ctx.
align 4
_step_set_axis_basis:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let t0 @ abi.t0, t1 @ abi.t1
		t0 = 0
		movi @t1, fm.F64_ONE
		mem64[a0 + StepAnalyticCtx.u_dir + 0] = t0
		mem64[a0 + StepAnalyticCtx.u_dir + 8] = t0
		mem64[a0 + StepAnalyticCtx.u_dir + 16] = t0
		mem64[a0 + StepAnalyticCtx.v_dir + 0] = t0
		mem64[a0 + StepAnalyticCtx.v_dir + 8] = t0
		mem64[a0 + StepAnalyticCtx.v_dir + 16] = t0
		mem64[a0 + StepAnalyticCtx.a_dir + 0] = t0
		mem64[a0 + StepAnalyticCtx.a_dir + 8] = t0
		mem64[a0 + StepAnalyticCtx.a_dir + 16] = t0
		if a1 == 0 then
			// A=X, U=Y, V=Z
			mem64[a0 + StepAnalyticCtx.a_dir + 0] = t1
			mem64[a0 + StepAnalyticCtx.u_dir + 8] = t1
			mem64[a0 + StepAnalyticCtx.v_dir + 16] = t1
		elseif a1 == 1 then
			// A=Y, U=Z, V=X
			mem64[a0 + StepAnalyticCtx.a_dir + 8] = t1
			mem64[a0 + StepAnalyticCtx.u_dir + 16] = t1
			mem64[a0 + StepAnalyticCtx.v_dir + 0] = t1
		else
			// A=Z, U=X, V=Y
			mem64[a0 + StepAnalyticCtx.a_dir + 16] = t1
			mem64[a0 + StepAnalyticCtx.u_dir + 0] = t1
			mem64[a0 + StepAnalyticCtx.v_dir + 8] = t1
		end
		ret
	end

// _step_emit_cp(arg0=*ByteBuf outb, arg1=*u64 nid, arg2=*Vec3 p) -> ret0=cp_id
align 4
_step_emit_cp:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let outb @ abi.s0, pv @ abi.s1, idv @ abi.s2
			outb = a0
			pv = a2
			a0 = a1
			invoke _step_alloc_id
			idv = r0

			a0 = outb
			a1 = idv
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_cp
			addr @a2, s_step_cp_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = mem64[pv + 0]
			a2 = mem64[pv + 8]
			a3 = mem64[pv + 16]
			invoke _step_push_xyz
			a0 = outb
			addr @a1, s_step_end_p
			addr @a2, s_step_end_p_end
			a2 -= a1
			invoke bb.push_bytes
			r0 = idv
		end
		ret
	end

// _step_emit_dir(arg0=*ByteBuf outb, arg1=*u64 nid, arg2=*Vec3 d) -> ret0=dir_id
align 4
_step_emit_dir:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let outb @ abi.s0, dv @ abi.s1, idv @ abi.s2
			outb = a0
			dv = a2
			a0 = a1
			invoke _step_alloc_id
			idv = r0

			a0 = outb
			a1 = idv
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_dir
			addr @a2, s_step_dir_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = mem64[dv + 0]
			a2 = mem64[dv + 8]
			a3 = mem64[dv + 16]
			invoke _step_push_xyz
			a0 = outb
			addr @a1, s_step_end_p
			addr @a2, s_step_end_p_end
			a2 -= a1
			invoke bb.push_bytes
			r0 = idv
		end
		ret
	end

// _step_emit_vp(arg0=*ByteBuf outb, arg1=*u64 nid, arg2=cp_id) -> ret0=vp_id
align 4
_step_emit_vp:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let outb @ abi.s0, cp_id @ abi.s1, idv @ abi.s2
			outb = a0
			cp_id = a2
			a0 = a1
			invoke _step_alloc_id
			idv = r0

			a0 = outb
			a1 = idv
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_vp
			addr @a2, s_step_vp_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = cp_id
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_end_p
			addr @a2, s_step_end_p_end
			a2 -= a1
			invoke bb.push_bytes
			r0 = idv
		end
		ret
	end

// _step_emit_ax2(arg0=*ByteBuf outb, arg1=*u64 nid, arg2=cp_id, arg3=zdir_id, arg4=xdir_id) -> ret0=ax_id
align 4
_step_emit_ax2:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, align 16
			let outb @ abi.s0, cp_id @ abi.s1, zdir @ abi.s2, xdir @ abi.s3, idv @ abi.s4
			outb = a0
			cp_id = a2
			zdir = a3
			xdir = a4
			a0 = a1
			invoke _step_alloc_id
			idv = r0

			a0 = outb
			a1 = idv
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_ax0
			addr @a2, s_step_ax0_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = cp_id
			invoke _step_push_ref
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = zdir
			invoke _step_push_ref
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = xdir
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_end_p
			addr @a2, s_step_end_p_end
			a2 -= a1
			invoke bb.push_bytes
			r0 = idv
		end
		ret
	end

// _step_emit_surf(arg0=*ByteBuf outb, arg1=*u64 nid, arg2=kind, arg3=ax_id, arg4=p0_f64, arg5=p1_f64) -> ret0=surf_id
align 4
_step_emit_surf:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(p1: u64, idv: u64), align 16
			let outb @ abi.s0, kind @ abi.s1, ax_id @ abi.s2, p0 @ abi.s3, nid @ abi.s4
			outb = a0
			nid = a1
			kind = a2
			ax_id = a3
			p0 = a4
			mem64[stack + frame.p1] = a5

			a0 = nid
			invoke _step_alloc_id
			mem64[stack + frame.idv] = r0
			a1 := r0
			a0 = outb
			invoke _step_push_ref

			a0 = outb
			if kind == STEP_SURF_PLANE then
				addr @a1, s_step_pl0
				addr @a2, s_step_pl0_end
			elseif kind == STEP_SURF_CYL then
				addr @a1, s_step_cyl0
				addr @a2, s_step_cyl0_end
			elseif kind == STEP_SURF_CONE then
				addr @a1, s_step_con0
				addr @a2, s_step_con0_end
			elseif kind == STEP_SURF_SPHERE then
				addr @a1, s_step_sph0
				addr @a2, s_step_sph0_end
			else
				addr @a1, s_step_tor0
				addr @a2, s_step_tor0_end
			end
			a2 -= a1
			invoke bb.push_bytes

			a0 = outb
			a1 = ax_id
			invoke _step_push_ref

			if kind ~= STEP_SURF_PLANE then
				a0 = outb
				a1 = ','
				invoke bb.push_u8
				a0 = outb
				a1 = p0
				invoke iou.push_f64_short
				if kind == STEP_SURF_CONE then
					a0 = outb
					a1 = ','
					invoke bb.push_u8
					a0 = outb
					a1 = mem64[stack + frame.p1]
					invoke iou.push_f64_short
				elseif kind == STEP_SURF_TORUS then
					a0 = outb
					a1 = ','
					invoke bb.push_u8
					a0 = outb
					a1 = mem64[stack + frame.p1]
					invoke iou.push_f64_short
				end
			end

			a0 = outb
			addr @a1, s_step_end_p
			addr @a2, s_step_end_p_end
			a2 -= a1
			invoke bb.push_bytes
			r0 = mem64[stack + frame.idv]
		end
		ret
	end

// _step_emit_line_ec(arg0=outb, arg1=nid, arg2=cp0, arg3=vp0, arg4=vp1, arg5=*Vec3 dir_unit) -> ret0=ec_id
align 4
_step_emit_line_ec:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vp1: u64, tmp_id: u64), align 16
			let outb @ abi.s0, nid @ abi.s1, cp0 @ abi.s2, vp0 @ abi.s3, dir_id @ abi.s4
			outb = a0
			nid = a1
			cp0 = a2
			vp0 = a3
			mem64[stack + frame.vp1] = a4

			// DIRECTION
			a0 = outb
			a1 = nid
			a2 = a5
			invoke _step_emit_dir
			dir_id = r0

			// VECTOR
			a0 = nid
			invoke _step_alloc_id
			mem64[stack + frame.tmp_id] = r0
			a1 := r0
			a0 = outb
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_vec0
			addr @a2, s_step_vec0_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = dir_id
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_vec1
			addr @a2, s_step_vec1_end
			a2 -= a1
			invoke bb.push_bytes

			// LINE (dir_id now holds vec_id)
			dir_id = mem64[stack + frame.tmp_id]
			a0 = nid
			invoke _step_alloc_id
			mem64[stack + frame.tmp_id] = r0
			a1 := r0
			a0 = outb
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_line
			addr @a2, s_step_line_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = cp0
			invoke _step_push_ref
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = dir_id
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_end_p
			addr @a2, s_step_end_p_end
			a2 -= a1
			invoke bb.push_bytes

			// EDGE_CURVE (dir_id now holds line_id)
			dir_id = mem64[stack + frame.tmp_id]
			a0 = nid
			invoke _step_alloc_id
			mem64[stack + frame.tmp_id] = r0
			a1 := r0
			a0 = outb
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_ec
			addr @a2, s_step_ec_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = vp0
			invoke _step_push_ref
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = mem64[stack + frame.vp1]
			invoke _step_push_ref
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = dir_id
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_ec_end0
			addr @a2, s_step_ec_end0_end
			a2 -= a1
			invoke bb.push_bytes

			r0 = mem64[stack + frame.tmp_id]
		end
		ret
	end

// _step_emit_circle_pair(arg0=outb, arg1=nid, arg2=*StepCircleSpec spec, arg3=*StepCircleOut out)
// Emits AXIS2_PLACEMENT_3D + CIRCLE + 2 antipodal vertices (+ref, -ref) + 2 semicircle EDGE_CURVEs.
align 4
_step_emit_circle_pair:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(dx: u64, dy: u64, dz: u64), align 16
			let outb @ abi.s0, nid @ abi.s1, spec @ abi.s2, co @ abi.s3, tmp @ abi.s4
			outb = a0
			nid = a1
			spec = a2
			co = a3

			// CP_c
			a0 = outb
			a1 = nid
			a2 = spec
			invoke _step_emit_cp
			mem32[co + StepCircleOut.cp_c] = r0:32

			// DIR_a
			a0 = outb
			a1 = nid
			a2 = spec
			a2 += StepCircleSpec.ax
			invoke _step_emit_dir
			mem32[co + StepCircleOut.zdir_id] = r0:32

			// DIR_r
			a0 = outb
			a1 = nid
			a2 = spec
			a2 += StepCircleSpec.rx
			invoke _step_emit_dir
			mem32[co + StepCircleOut.xdir_id] = r0:32

			// AXIS2_PLACEMENT_3D
			a0 = outb
			a1 = nid
			a2 = mem32[co + StepCircleOut.cp_c]
			a3 = mem32[co + StepCircleOut.zdir_id]
			a4 = mem32[co + StepCircleOut.xdir_id]
			invoke _step_emit_ax2
			mem32[co + StepCircleOut.ax_id] = r0:32

			// CIRCLE
			a0 = nid
			invoke _step_alloc_id
			mem32[co + StepCircleOut.cir_id] = r0:32
			a1 := r0
			a0 = outb
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_cir0
			addr @a2, s_step_cir0_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = mem32[co + StepCircleOut.ax_id]
			invoke _step_push_ref
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = mem64[spec + StepCircleSpec.rad]
			invoke iou.push_f64_short
			a0 = outb
			addr @a1, s_step_end_p
			addr @a2, s_step_end_p_end
			a2 -= a1
			invoke bb.push_bytes

			// Compute p_pos = C + R*ref, p_neg = C - R*ref
			tmp = mem64[spec + StepCircleSpec.rad]
			a0 = mem64[spec + StepCircleSpec.rx]
			a1 = tmp
			invoke fm.mul
			mem64[stack + frame.dx] = r0
			a0 = mem64[spec + StepCircleSpec.ry]
			a1 = tmp
			invoke fm.mul
			mem64[stack + frame.dy] = r0
			a0 = mem64[spec + StepCircleSpec.rz]
			a1 = tmp
			invoke fm.mul
			mem64[stack + frame.dz] = r0

			a0 = mem64[spec + StepCircleSpec.cx]
			a1 = mem64[stack + frame.dx]
			invoke fm.add
			mem64[co + StepCircleOut.p_pos + 0] = r0
			a0 = mem64[spec + StepCircleSpec.cy]
			a1 = mem64[stack + frame.dy]
			invoke fm.add
			mem64[co + StepCircleOut.p_pos + 8] = r0
			a0 = mem64[spec + StepCircleSpec.cz]
			a1 = mem64[stack + frame.dz]
			invoke fm.add
			mem64[co + StepCircleOut.p_pos + 16] = r0

			a0 = mem64[spec + StepCircleSpec.cx]
			a1 = mem64[stack + frame.dx]
			invoke fm.sub
			mem64[co + StepCircleOut.p_neg + 0] = r0
			a0 = mem64[spec + StepCircleSpec.cy]
			a1 = mem64[stack + frame.dy]
			invoke fm.sub
			mem64[co + StepCircleOut.p_neg + 8] = r0
			a0 = mem64[spec + StepCircleSpec.cz]
			a1 = mem64[stack + frame.dz]
			invoke fm.sub
			mem64[co + StepCircleOut.p_neg + 16] = r0

			// CP_pos, VP_pos
			a0 = outb
			a1 = nid
			a2 = co
			a2 += StepCircleOut.p_pos
			invoke _step_emit_cp
			mem32[co + StepCircleOut.cp_pos] = r0:32
			a2 := r0
			a0 = outb
			a1 = nid
			invoke _step_emit_vp
			mem32[co + StepCircleOut.vp_pos] = r0:32

			// CP_neg, VP_neg
			a0 = outb
			a1 = nid
			a2 = co
			a2 += StepCircleOut.p_neg
			invoke _step_emit_cp
			mem32[co + StepCircleOut.cp_neg] = r0:32
			a2 := r0
			a0 = outb
			a1 = nid
			invoke _step_emit_vp
			mem32[co + StepCircleOut.vp_neg] = r0:32

			// EC1: vp_pos -> vp_neg (.T.)
			a0 = nid
			invoke _step_alloc_id
			mem32[co + StepCircleOut.ec1] = r0:32
			a1 := r0
			a0 = outb
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_ec
			addr @a2, s_step_ec_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = mem32[co + StepCircleOut.vp_pos]
			invoke _step_push_ref
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = mem32[co + StepCircleOut.vp_neg]
			invoke _step_push_ref
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = mem32[co + StepCircleOut.cir_id]
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_ec_end0
			addr @a2, s_step_ec_end0_end
			a2 -= a1
			invoke bb.push_bytes

			// EC2: vp_neg -> vp_pos (.T.)
			a0 = nid
			invoke _step_alloc_id
			mem32[co + StepCircleOut.ec2] = r0:32
			a1 := r0
			a0 = outb
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_ec
			addr @a2, s_step_ec_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = mem32[co + StepCircleOut.vp_neg]
			invoke _step_push_ref
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = mem32[co + StepCircleOut.vp_pos]
			invoke _step_push_ref
			a0 = outb
			a1 = ','
			invoke bb.push_u8
			a0 = outb
			a1 = mem32[co + StepCircleOut.cir_id]
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_ec_end0
			addr @a2, s_step_ec_end0_end
			a2 -= a1
			invoke bb.push_bytes
			t0 = 0
			mem32[co + StepCircleOut._pad0] = t0:32
		end
		ret
	end

// _step_emit_oe(arg0=outb, arg1=nid, arg2=ec_id, arg3=sense_bool) -> ret0=oe_id
align 4
_step_emit_oe:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, align 16
			let outb @ abi.s0, ec_id @ abi.s1, sense @ abi.s2, idv @ abi.s3
			outb = a0
			ec_id = a2
			sense = a3
			a0 = a1
			invoke _step_alloc_id
			idv = r0

			a0 = outb
			a1 = idv
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_oe0
			addr @a2, s_step_oe0_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = ec_id
			invoke _step_push_ref
			a0 = outb
			if sense ~= 0 then
				addr @a1, s_step_oe_t
				addr @a2, s_step_oe_t_end
			else
				addr @a1, s_step_oe_f
				addr @a2, s_step_oe_f_end
			end
			a2 -= a1
			invoke bb.push_bytes
			r0 = idv
		end
		ret
	end

// _step_emit_loop_bound(arg0=outb, arg1=nid, arg2=*u32 oe_ids, arg3=cnt, arg4=is_outer) -> ret0=fb_id
align 4
_step_emit_loop_bound:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(is_outer: u64, el_id: u64, fb_id: u64, idx: u64), align 16
			let outb @ abi.s0, nid @ abi.s1, oes @ abi.s2, cnt @ abi.s3, cur @ abi.s4
			outb = a0
			nid = a1
			oes = a2
			cnt = a3
			mem64[stack + frame.is_outer] = a4

			// EDGE_LOOP
			a0 = nid
			invoke _step_alloc_id
			mem64[stack + frame.el_id] = r0
			a1 := r0
			a0 = outb
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_el0
			addr @a2, s_step_el0_end
			a2 -= a1
			invoke bb.push_bytes

			cur = 0
			while cur <u cnt do
				if cur >u 0 then
					a0 = outb
					a1 = ','
					invoke bb.push_u8
				end
				t0 = cur
				t0 <<= 2
				a1 = mem32[oes + t0]
				a0 = outb
				invoke _step_push_ref
				cur += 1
			end

			a0 = outb
			addr @a1, s_step_el1
			addr @a2, s_step_el1_end
			a2 -= a1
			invoke bb.push_bytes

			// FACE_OUTER_BOUND or FACE_BOUND
			a0 = nid
			invoke _step_alloc_id
			mem64[stack + frame.fb_id] = r0
			a1 := r0
			a0 = outb
			invoke _step_push_ref
			a0 = outb
			t0 = mem64[stack + frame.is_outer]
			if t0 ~= 0 then
				addr @a1, s_step_fob0
				addr @a2, s_step_fob0_end
			else
				addr @a1, s_step_fb0
				addr @a2, s_step_fb0_end
			end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = mem64[stack + frame.el_id]
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_oe_t
			addr @a2, s_step_oe_t_end
			a2 -= a1
			invoke bb.push_bytes
			mem64[stack + frame.idx] = cur
			r0 = mem64[stack + frame.fb_id]
		end
		ret
	end

// _step_emit_adv_face(arg0=outb, arg1=nid, arg2=*u32 fb_ids, arg3=fb_cnt, arg4=surf_id, arg5=same_sense) -> ret0=af_id
align 4
_step_emit_adv_face:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(sense: u64, af_id: u64), align 16
			let outb @ abi.s0, fbs @ abi.s1, fcnt @ abi.s2, surf @ abi.s3, cur @ abi.s4
			outb = a0
			fbs = a2
			fcnt = a3
			surf = a4
			mem64[stack + frame.sense] = a5

			a0 = a1
			invoke _step_alloc_id
			mem64[stack + frame.af_id] = r0
			a1 := r0
			a0 = outb
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_af0
			addr @a2, s_step_af0_end
			a2 -= a1
			invoke bb.push_bytes

			cur = 0
			while cur <u fcnt do
				if cur >u 0 then
					a0 = outb
					a1 = ','
					invoke bb.push_u8
				end
				t0 = cur
				t0 <<= 2
				a1 = mem32[fbs + t0]
				a0 = outb
				invoke _step_push_ref
				cur += 1
			end

			a0 = outb
			addr @a1, s_step_af1
			addr @a2, s_step_af1_end
			a2 -= a1
			invoke bb.push_bytes
			a0 = outb
			a1 = surf
			invoke _step_push_ref
			a0 = outb
			t0 = mem64[stack + frame.sense]
			if t0 ~= 0 then
				addr @a1, s_step_oe_t
				addr @a2, s_step_oe_t_end
			else
				addr @a1, s_step_oe_f
				addr @a2, s_step_oe_f_end
			end
			a2 -= a1
			invoke bb.push_bytes
			r0 = mem64[stack + frame.af_id]
		end
		ret
	end

// _step_emit_shell_msb(arg0=outb, arg1=nid, arg2=*u32 af_ids, arg3=af_cnt, arg4=part_idx) -> ret0=msb_id
align 4
_step_emit_shell_msb:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(part_idx: u64, cs_id: u64, msb_id: u64), align 16
			let outb @ abi.s0, nid @ abi.s1, afs @ abi.s2, acnt @ abi.s3, cur @ abi.s4
			outb = a0
			nid = a1
			afs = a2
			acnt = a3
			mem64[stack + frame.part_idx] = a4

			a0 = nid
			invoke _step_alloc_id
			mem64[stack + frame.cs_id] = r0
			a1 := r0
			a0 = outb
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_cs0
			addr @a2, s_step_cs0_end
			a2 -= a1
			invoke bb.push_bytes

			cur = 0
			while cur <u acnt do
				if cur >u 0 then
					a0 = outb
					a1 = ','
					invoke bb.push_u8
				end
				t0 = cur
				t0 <<= 2
				a1 = mem32[afs + t0]
				a0 = outb
				invoke _step_push_ref
				cur += 1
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
			a1 = mem64[stack + frame.cs_id]
			invoke _step_push_ref
			a0 = outb
			addr @a1, s_step_end_p
			addr @a2, s_step_end_p_end
			a2 -= a1
			invoke bb.push_bytes
			r0 = mem64[stack + frame.msb_id]
		end
		ret
	end

// _step_try_sphere(arg0=*StepAnalyticCtx ctx) -> ret0=msb_id (0 if not sphere)
align 4
_step_try_sphere:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(i: u64, ok: u64, vcnt: u64, sx: u64, sy: u64, sz: u64, rsum: u64), align 16
			let ctx @ abi.s0, mp @ abi.s1, vc @ abi.s2, tc @ abi.s3, tmp @ abi.s4
			ctx = a0
			mp = mem64[ctx + StepAnalyticCtx.mp]
			vc = mem64[ctx + StepAnalyticCtx.vc]
			tc = mem64[ctx + StepAnalyticCtx.tc]
			t0 = 0
			mem64[stack + frame.ok] = t0

			if vc >=u 12 then
				if tc >=u 20 then
					t0 = 1
					mem64[stack + frame.ok] = t0
					t0 = 0
					mem64[stack + frame.sx] = t0
					mem64[stack + frame.sy] = t0
					mem64[stack + frame.sz] = t0
					mem64[stack + frame.i] = t0

					// Pass 1: centroid C = mean(v_i)
					while t0 <u vc do
						a0 = mp
						a1 = t0
						a2 = ctx
						a2 += StepAnalyticCtx.v0
						invoke _step_load_vert

						a0 = mem64[stack + frame.sx]
						a1 = mem64[ctx + StepAnalyticCtx.v0 + 0]
						invoke fm.add
						mem64[stack + frame.sx] = r0

						a0 = mem64[stack + frame.sy]
						a1 = mem64[ctx + StepAnalyticCtx.v0 + 8]
						invoke fm.add
						mem64[stack + frame.sy] = r0

						a0 = mem64[stack + frame.sz]
						a1 = mem64[ctx + StepAnalyticCtx.v0 + 16]
						invoke fm.add
						mem64[stack + frame.sz] = r0

						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
					end

					a0 = vc
					invoke fm.from_i64
					tmp = r0

					a0 = mem64[stack + frame.sx]
					a1 = tmp
					invoke fm.div
					mem64[ctx + StepAnalyticCtx.center + 0] = r0
					a0 = mem64[stack + frame.sy]
					a1 = tmp
					invoke fm.div
					mem64[ctx + StepAnalyticCtx.center + 8] = r0
					a0 = mem64[stack + frame.sz]
					a1 = tmp
					invoke fm.div
					mem64[ctx + StepAnalyticCtx.center + 16] = r0

					// Pass 2: mean radius R = mean(|v_i - C|)
					t0 = 0
					mem64[stack + frame.rsum] = t0
					mem64[stack + frame.i] = t0
					while t0 <u vc do
						a0 = mp
						a1 = t0
						a2 = ctx
						a2 += StepAnalyticCtx.v0
						invoke _step_load_vert
						a0 = ctx
						a0 += StepAnalyticCtx.v1
						a1 = ctx
						a1 += StepAnalyticCtx.v0
						a2 = ctx
						a2 += StepAnalyticCtx.center
						invoke fm.vec3_sub
						a0 = ctx
						a0 += StepAnalyticCtx.v1
						a1 = ctx
						a1 += StepAnalyticCtx.v1
						invoke fm.vec3_dot
						a0 := r0
						invoke fm.sqrt
						a1 := r0
						a0 = mem64[stack + frame.rsum]
						invoke fm.add
						mem64[stack + frame.rsum] = r0

						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
					end

					a0 = mem64[stack + frame.rsum]
					a1 = tmp
					invoke fm.div
					mem64[ctx + StepAnalyticCtx.p_rmaj] = r0

					a0 := r0
					movi @a1, F64_STEP_1E9
					invoke fm.cmp_gt
					if r0 == 0 then
						t0 = 0
						mem64[stack + frame.ok] = t0
					end

					// Pass 3: every vertex within 2e-3 * R of sphere surface
					t0 = mem64[stack + frame.ok]
					if t0 ~= 0 then
						a0 = mem64[ctx + StepAnalyticCtx.p_rmaj]
						movi @a1, F64_STEP_2E3
						invoke fm.mul
						mem64[ctx + StepAnalyticCtx.p_tol] = r0

						t0 = 0
						mem64[stack + frame.i] = t0
						while t0 <u vc do
							a0 = mp
							a1 = t0
							a2 = ctx
							a2 += StepAnalyticCtx.v0
							invoke _step_load_vert
							a0 = ctx
							a0 += StepAnalyticCtx.v1
							a1 = ctx
							a1 += StepAnalyticCtx.v0
							a2 = ctx
							a2 += StepAnalyticCtx.center
							invoke fm.vec3_sub
							a0 = ctx
							a0 += StepAnalyticCtx.v1
							a1 = ctx
							a1 += StepAnalyticCtx.v1
							invoke fm.vec3_dot
							a0 := r0
							invoke fm.sqrt
							a0 := r0
							a1 = mem64[ctx + StepAnalyticCtx.p_rmaj]
							invoke fm.sub
							a0 := r0
							invoke fm.abs
							a0 := r0
							a1 = mem64[ctx + StepAnalyticCtx.p_tol]
							invoke fm.cmp_lt
							if r0 == 0 then
								t0 = 0
								mem64[stack + frame.ok] = t0
								break
							end
							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
						end
					end

					// Pass 4: every non-degenerate face normal points radially outward: dot(n_f, G_f - C) > 0.85 * R
					t0 = mem64[stack + frame.ok]
					if t0 ~= 0 then
						a0 = mem64[ctx + StepAnalyticCtx.p_rmaj]
						movi @a1, F64_STEP_085
						invoke fm.mul
						mem64[ctx + StepAnalyticCtx.p_tol] = r0

						t0 = 0
						mem64[stack + frame.vcnt] = t0
						mem64[stack + frame.i] = t0
						while t0 <u tc do
							t1 = t0
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							a1 = mem32[a0 + t1]
							a0 = mp
							a2 = ctx
							a2 += StepAnalyticCtx.v0
							invoke _step_load_vert

							t1 = mem64[stack + frame.i]
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a1 = mem32[a0 + t1]
							a0 = mp
							a2 = ctx
							a2 += StepAnalyticCtx.v1
							invoke _step_load_vert

							t1 = mem64[stack + frame.i]
							t1 <<= 2
							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							a1 = mem32[a0 + t1]
							a0 = mp
							a2 = ctx
							a2 += StepAnalyticCtx.v2
							invoke _step_load_vert

							// e1 = v1 - v0 -> v3, e2 = v2 - v0 -> v4, nrm = norm(e1 x e2) -> v6
							a0 = ctx
							a0 += StepAnalyticCtx.v3
							a1 = ctx
							a1 += StepAnalyticCtx.v1
							a2 = ctx
							a2 += StepAnalyticCtx.v0
							invoke fm.vec3_sub

							a0 = ctx
							a0 += StepAnalyticCtx.v4
							a1 = ctx
							a1 += StepAnalyticCtx.v2
							a2 = ctx
							a2 += StepAnalyticCtx.v0
							invoke fm.vec3_sub

							a0 = ctx
							a0 += StepAnalyticCtx.v3
							a1 = ctx
							a1 += StepAnalyticCtx.v4
							a2 = ctx
							a2 += StepAnalyticCtx.v5
							invoke fm.vec3_cross

							a0 = ctx
							a0 += StepAnalyticCtx.v5
							a1 = ctx
							a1 += StepAnalyticCtx.v6
							invoke fm.vec3_norm
							a0 := r0
							movi @a1, F64_STEP_EPS
							invoke fm.cmp_gt
							if r0 ~= 0 then
								t0 = mem64[stack + frame.vcnt]
								t0 += 1
								mem64[stack + frame.vcnt] = t0

								// G_f = (v0 + v1 + v2) * (1/3) -> v3
								a0 = ctx
								a0 += StepAnalyticCtx.v3
								a1 = ctx
								a1 += StepAnalyticCtx.v0
								a2 = ctx
								a2 += StepAnalyticCtx.v1
								invoke fm.vec3_add
								a0 = ctx
								a0 += StepAnalyticCtx.v3
								a1 = ctx
								a1 += StepAnalyticCtx.v3
								a2 = ctx
								a2 += StepAnalyticCtx.v2
								invoke fm.vec3_add
								a0 = ctx
								a0 += StepAnalyticCtx.v3
								a1 = ctx
								a1 += StepAnalyticCtx.v3
								movi @a2, F64_STEP_THIRD
								invoke fm.vec3_scale

								a0 = ctx
								a0 += StepAnalyticCtx.v4
								a1 = ctx
								a1 += StepAnalyticCtx.v3
								a2 = ctx
								a2 += StepAnalyticCtx.center
								invoke fm.vec3_sub

								a0 = ctx
								a0 += StepAnalyticCtx.v6
								a1 = ctx
								a1 += StepAnalyticCtx.v4
								invoke fm.vec3_dot
								a0 := r0
								a1 = mem64[ctx + StepAnalyticCtx.p_tol]
								invoke fm.cmp_gt
								if r0 == 0 then
									t0 = 0
									mem64[stack + frame.ok] = t0
									break
								end
							end

							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
						end

						t0 = mem64[stack + frame.vcnt]
						if t0 <u 20 then
							t0 = 0
							mem64[stack + frame.ok] = t0
						end
					end
				end
			end

			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				// Emit exact 2-hemisphere SPHERICAL_SURFACE B-Rep
				t0 = mem64[ctx + StepAnalyticCtx.center + 0]
				mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cx] = t0
				t0 = mem64[ctx + StepAnalyticCtx.center + 8]
				mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cy] = t0
				t0 = mem64[ctx + StepAnalyticCtx.center + 16]
				mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cz] = t0

				t0 = 0
				movi @t1, fm.F64_ONE
				mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.ax] = t0
				mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.ay] = t0
				mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.az] = t1
				mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rx] = t1
				mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.ry] = t0
				mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rz] = t0
				t0 = mem64[ctx + StepAnalyticCtx.p_rmaj]
				mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = t0

				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = ctx
				a2 += StepAnalyticCtx.c_spec
				a3 = ctx
				a3 += StepAnalyticCtx.ring0
				invoke _step_emit_circle_pair

				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = STEP_SURF_SPHERE
				a3 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ax_id]
				a4 = mem64[ctx + StepAnalyticCtx.p_rmaj]
				a5 = 0
				invoke _step_emit_surf
				mem64[ctx + StepAnalyticCtx.p_surf] = r0

				// North hemisphere: OE(ec1, .T.), OE(ec2, .T.)
				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec1]
				a3 = 1
				invoke _step_emit_oe
				mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32

				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec2]
				a3 = 1
				invoke _step_emit_oe
				mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32

				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = ctx
				a2 += StepAnalyticCtx.oe_ids
				a3 = 2
				a4 = 1
				invoke _step_emit_loop_bound
				mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32

				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = ctx
				a2 += StepAnalyticCtx.fb_ids
				a3 = 1
				a4 = mem64[ctx + StepAnalyticCtx.p_surf]
				a5 = 1
				invoke _step_emit_adv_face
				mem32[ctx + StepAnalyticCtx.af_ids + 0] = r0:32

				// South hemisphere: OE(ec2, .F.), OE(ec1, .F.)
				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec2]
				a3 = 0
				invoke _step_emit_oe
				mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32

				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec1]
				a3 = 0
				invoke _step_emit_oe
				mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32

				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = ctx
				a2 += StepAnalyticCtx.oe_ids
				a3 = 2
				a4 = 1
				invoke _step_emit_loop_bound
				mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32

				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = ctx
				a2 += StepAnalyticCtx.fb_ids
				a3 = 1
				a4 = mem64[ctx + StepAnalyticCtx.p_surf]
				a5 = 1
				invoke _step_emit_adv_face
				mem32[ctx + StepAnalyticCtx.af_ids + 4] = r0:32

				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = ctx
				a2 += StepAnalyticCtx.af_ids
				a3 = 2
				a4 = mem64[ctx + StepAnalyticCtx.part_idx]
				invoke _step_emit_shell_msb
			else
				r0 = 0
			end
		end
		ret
	end

// _step_try_torus(arg0=*StepAnalyticCtx ctx) -> ret0=msb_id (0 if not torus)
align 4
_step_try_torus:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(i: u64, ax_i: u64, ok: u64, vcnt: u64, du: u64, dv: u64, dh: u64, rho: u64), align 16
			let ctx @ abi.s0, mp @ abi.s1, vc @ abi.s2, tc @ abi.s3, msb @ abi.s4
			ctx = a0
			mp = mem64[ctx + StepAnalyticCtx.mp]
			vc = mem64[ctx + StepAnalyticCtx.vc]
			tc = mem64[ctx + StepAnalyticCtx.tc]
			msb = 0

			if vc >=u 24 then
				if tc >=u 32 then
					// Compute vertex centroid C
					t0 = 0
					mem64[ctx + StepAnalyticCtx.p_s0] = t0
					mem64[ctx + StepAnalyticCtx.p_s1] = t0
					mem64[ctx + StepAnalyticCtx.p_s2] = t0
					mem64[stack + frame.i] = t0
					while t0 <u vc do
						a0 = mp
						a1 = t0
						a2 = ctx
						a2 += StepAnalyticCtx.v0
						invoke _step_load_vert
						a0 = mem64[ctx + StepAnalyticCtx.p_s0]
						a1 = mem64[ctx + StepAnalyticCtx.v0 + 0]
						invoke fm.add
						mem64[ctx + StepAnalyticCtx.p_s0] = r0
						a0 = mem64[ctx + StepAnalyticCtx.p_s1]
						a1 = mem64[ctx + StepAnalyticCtx.v0 + 8]
						invoke fm.add
						mem64[ctx + StepAnalyticCtx.p_s1] = r0
						a0 = mem64[ctx + StepAnalyticCtx.p_s2]
						a1 = mem64[ctx + StepAnalyticCtx.v0 + 16]
						invoke fm.add
						mem64[ctx + StepAnalyticCtx.p_s2] = r0
						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
					end

					a0 = vc
					invoke fm.from_i64
					mem64[ctx + StepAnalyticCtx.p_s3] = r0
					a1 := r0
					a0 = mem64[ctx + StepAnalyticCtx.p_s0]
					invoke fm.div
					mem64[ctx + StepAnalyticCtx.center + 0] = r0
					a0 = mem64[ctx + StepAnalyticCtx.p_s1]
					a1 = mem64[ctx + StepAnalyticCtx.p_s3]
					invoke fm.div
					mem64[ctx + StepAnalyticCtx.center + 8] = r0
					a0 = mem64[ctx + StepAnalyticCtx.p_s2]
					a1 = mem64[ctx + StepAnalyticCtx.p_s3]
					invoke fm.div
					mem64[ctx + StepAnalyticCtx.center + 16] = r0

					// Test candidate axes: Z (2), X (0), Y (1)
					t0 = 0
					mem64[stack + frame.ax_i] = t0
					while t0 <u 3 do
						if t0 == 0 then
							a1 = 2
						elseif t0 == 1 then
							a1 = 0
						else
							a1 = 1
						end
						a0 = ctx
						invoke _step_set_axis_basis

						movi @t0, F64_STEP_INF
						movi @t1, F64_STEP_NINF
						mem64[ctx + StepAnalyticCtx.p_rbot] = t0    // rho_min
						mem64[ctx + StepAnalyticCtx.p_rtop] = t1    // rho_max
						mem64[ctx + StepAnalyticCtx.p_hmin] = t0    // h_min
						mem64[ctx + StepAnalyticCtx.p_hmax] = t1    // h_max

						t0 = 0
						mem64[stack + frame.i] = t0
						while t0 <u vc do
							a0 = mp
							a1 = t0
							a2 = ctx
							a2 += StepAnalyticCtx.v0
							invoke _step_load_vert
							a0 = ctx
							a0 += StepAnalyticCtx.v1
							a1 = ctx
							a1 += StepAnalyticCtx.v0
							a2 = ctx
							a2 += StepAnalyticCtx.center
							invoke fm.vec3_sub

							a0 = ctx
							a0 += StepAnalyticCtx.v1
							a1 = ctx
							a1 += StepAnalyticCtx.u_dir
							invoke fm.vec3_dot
							mem64[stack + frame.du] = r0
							a0 = ctx
							a0 += StepAnalyticCtx.v1
							a1 = ctx
							a1 += StepAnalyticCtx.v_dir
							invoke fm.vec3_dot
							mem64[stack + frame.dv] = r0
							a0 = ctx
							a0 += StepAnalyticCtx.v1
							a1 = ctx
							a1 += StepAnalyticCtx.a_dir
							invoke fm.vec3_dot
							mem64[stack + frame.dh] = r0

							a0 = mem64[stack + frame.du]
							a1 = mem64[stack + frame.dv]
							invoke fm.hypot
							mem64[stack + frame.rho] = r0

							a0 := r0
							a1 = mem64[ctx + StepAnalyticCtx.p_rbot]
							invoke fm.min
							mem64[ctx + StepAnalyticCtx.p_rbot] = r0
							a0 = mem64[stack + frame.rho]
							a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
							invoke fm.max
							mem64[ctx + StepAnalyticCtx.p_rtop] = r0

							a0 = mem64[stack + frame.dh]
							a1 = mem64[ctx + StepAnalyticCtx.p_hmin]
							invoke fm.min
							mem64[ctx + StepAnalyticCtx.p_hmin] = r0
							a0 = mem64[stack + frame.dh]
							a1 = mem64[ctx + StepAnalyticCtx.p_hmax]
							invoke fm.max
							mem64[ctx + StepAnalyticCtx.p_hmax] = r0

							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
						end

						// R = 0.5*(rho_max + rho_min), r = 0.5*(rho_max - rho_min)
						a0 = mem64[ctx + StepAnalyticCtx.p_rtop]
						a1 = mem64[ctx + StepAnalyticCtx.p_rbot]
						invoke fm.add
						a0 := r0
						movi @a1, fm.F64_HALF
						invoke fm.mul
						mem64[ctx + StepAnalyticCtx.p_rmaj] = r0

						a0 = mem64[ctx + StepAnalyticCtx.p_rtop]
						a1 = mem64[ctx + StepAnalyticCtx.p_rbot]
						invoke fm.sub
						a0 := r0
						movi @a1, fm.F64_HALF
						invoke fm.mul
						mem64[ctx + StepAnalyticCtx.p_rmin] = r0

						t0 = 1
						mem64[stack + frame.ok] = t0

						// Check r > 1e-9 and R > 1.001 * r
						a0 = mem64[ctx + StepAnalyticCtx.p_rmin]
						movi @a1, F64_STEP_1E9
						invoke fm.cmp_gt
						if r0 == 0 then
							t0 = 0
							mem64[stack + frame.ok] = t0
						end

						t0 = mem64[stack + frame.ok]
						if t0 ~= 0 then
							a0 = mem64[ctx + StepAnalyticCtx.p_rmin]
							movi @a1, F64_STEP_1001
							invoke fm.mul
							a1 := r0
							a0 = mem64[ctx + StepAnalyticCtx.p_rmaj]
							invoke fm.cmp_gt
							if r0 == 0 then
								t0 = 0
								mem64[stack + frame.ok] = t0
							end
						end

						// Check |0.5*(h_max - h_min) - r| < 0.05 * R
						t0 = mem64[stack + frame.ok]
						if t0 ~= 0 then
							a0 = mem64[ctx + StepAnalyticCtx.p_hmax]
							a1 = mem64[ctx + StepAnalyticCtx.p_hmin]
							invoke fm.sub
							a0 := r0
							movi @a1, fm.F64_HALF
							invoke fm.mul
							a0 := r0
							a1 = mem64[ctx + StepAnalyticCtx.p_rmin]
							invoke fm.sub
							a0 := r0
							invoke fm.abs
							mem64[stack + frame.rho] = r0
							a0 = mem64[ctx + StepAnalyticCtx.p_rmaj]
							movi @a1, F64_STEP_5E2
							invoke fm.mul
							a1 := r0
							a0 = mem64[stack + frame.rho]
							invoke fm.cmp_lt
							if r0 == 0 then
								t0 = 0
								mem64[stack + frame.ok] = t0
							end
						end

						// Pass 2: every vertex satisfies |hypot(rho_i - R, h_i) - r| < 3e-3 * R
						t0 = mem64[stack + frame.ok]
						if t0 ~= 0 then
							a0 = mem64[ctx + StepAnalyticCtx.p_rmaj]
							movi @a1, F64_STEP_3E3
							invoke fm.mul
							mem64[ctx + StepAnalyticCtx.p_tol] = r0

							t0 = 0
							mem64[stack + frame.i] = t0
							while t0 <u vc do
								a0 = mp
								a1 = t0
								a2 = ctx
								a2 += StepAnalyticCtx.v0
								invoke _step_load_vert
								a0 = ctx
								a0 += StepAnalyticCtx.v1
								a1 = ctx
								a1 += StepAnalyticCtx.v0
								a2 = ctx
								a2 += StepAnalyticCtx.center
								invoke fm.vec3_sub

								a0 = ctx
								a0 += StepAnalyticCtx.v1
								a1 = ctx
								a1 += StepAnalyticCtx.u_dir
								invoke fm.vec3_dot
								mem64[stack + frame.du] = r0
								a0 = ctx
								a0 += StepAnalyticCtx.v1
								a1 = ctx
								a1 += StepAnalyticCtx.v_dir
								invoke fm.vec3_dot
								mem64[stack + frame.dv] = r0
								a0 = ctx
								a0 += StepAnalyticCtx.v1
								a1 = ctx
								a1 += StepAnalyticCtx.a_dir
								invoke fm.vec3_dot
								mem64[stack + frame.dh] = r0

								a0 = mem64[stack + frame.du]
								a1 = mem64[stack + frame.dv]
								invoke fm.hypot
								a0 := r0
								a1 = mem64[ctx + StepAnalyticCtx.p_rmaj]
								invoke fm.sub
								a0 := r0
								a1 = mem64[stack + frame.dh]
								invoke fm.hypot
								a0 := r0
								a1 = mem64[ctx + StepAnalyticCtx.p_rmin]
								invoke fm.sub
								a0 := r0
								invoke fm.abs
								a0 := r0
								a1 = mem64[ctx + StepAnalyticCtx.p_tol]
								invoke fm.cmp_lt
								if r0 == 0 then
									t0 = 0
									mem64[stack + frame.ok] = t0
									break
								end

								t0 = mem64[stack + frame.i]
								t0 += 1
								mem64[stack + frame.i] = t0
							end
						end

						// Pass 3: every triangle normal points radially outward from tube core (> 0.70 * r)
						t0 = mem64[stack + frame.ok]
						if t0 ~= 0 then
							a0 = mem64[ctx + StepAnalyticCtx.p_rmin]
							movi @a1, F64_STEP_070
							invoke fm.mul
							mem64[ctx + StepAnalyticCtx.p_tol] = r0

							t0 = 0
							mem64[stack + frame.vcnt] = t0
							mem64[stack + frame.i] = t0
							while t0 <u tc do
								t1 = t0
								t1 <<= 2
								a0 = mem64[mp + abi0.EditMesh.tris_i0]
								a1 = mem32[a0 + t1]
								a0 = mp
								a2 = ctx
								a2 += StepAnalyticCtx.v0
								invoke _step_load_vert

								t1 = mem64[stack + frame.i]
								t1 <<= 2
								a0 = mem64[mp + abi0.EditMesh.tris_i1]
								a1 = mem32[a0 + t1]
								a0 = mp
								a2 = ctx
								a2 += StepAnalyticCtx.v1
								invoke _step_load_vert

								t1 = mem64[stack + frame.i]
								t1 <<= 2
								a0 = mem64[mp + abi0.EditMesh.tris_i2]
								a1 = mem32[a0 + t1]
								a0 = mp
								a2 = ctx
								a2 += StepAnalyticCtx.v2
								invoke _step_load_vert

								a0 = ctx
								a0 += StepAnalyticCtx.v3
								a1 = ctx
								a1 += StepAnalyticCtx.v1
								a2 = ctx
								a2 += StepAnalyticCtx.v0
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v4
								a1 = ctx
								a1 += StepAnalyticCtx.v2
								a2 = ctx
								a2 += StepAnalyticCtx.v0
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v3
								a1 = ctx
								a1 += StepAnalyticCtx.v4
								a2 = ctx
								a2 += StepAnalyticCtx.v5
								invoke fm.vec3_cross
								a0 = ctx
								a0 += StepAnalyticCtx.v5
								a1 = ctx
								a1 += StepAnalyticCtx.v6
								invoke fm.vec3_norm
								a0 := r0
								movi @a1, F64_STEP_EPS
								invoke fm.cmp_gt
								if r0 ~= 0 then
									t0 = mem64[stack + frame.vcnt]
									t0 += 1
									mem64[stack + frame.vcnt] = t0

									// G_f - center -> v4
									a0 = ctx
									a0 += StepAnalyticCtx.v3
									a1 = ctx
									a1 += StepAnalyticCtx.v0
									a2 = ctx
									a2 += StepAnalyticCtx.v1
									invoke fm.vec3_add
									a0 = ctx
									a0 += StepAnalyticCtx.v3
									a1 = ctx
									a1 += StepAnalyticCtx.v3
									a2 = ctx
									a2 += StepAnalyticCtx.v2
									invoke fm.vec3_add
									a0 = ctx
									a0 += StepAnalyticCtx.v3
									a1 = ctx
									a1 += StepAnalyticCtx.v3
									movi @a2, F64_STEP_THIRD
									invoke fm.vec3_scale
									a0 = ctx
									a0 += StepAnalyticCtx.v4
									a1 = ctx
									a1 += StepAnalyticCtx.v3
									a2 = ctx
									a2 += StepAnalyticCtx.center
									invoke fm.vec3_sub

									a0 = ctx
									a0 += StepAnalyticCtx.v4
									a1 = ctx
									a1 += StepAnalyticCtx.u_dir
									invoke fm.vec3_dot
									mem64[stack + frame.du] = r0
									a0 = ctx
									a0 += StepAnalyticCtx.v4
									a1 = ctx
									a1 += StepAnalyticCtx.v_dir
									invoke fm.vec3_dot
									mem64[stack + frame.dv] = r0
									a0 = ctx
									a0 += StepAnalyticCtx.v4
									a1 = ctx
									a1 += StepAnalyticCtx.a_dir
									invoke fm.vec3_dot
									mem64[stack + frame.dh] = r0

									a0 = mem64[stack + frame.du]
									a1 = mem64[stack + frame.dv]
									invoke fm.hypot
									mem64[stack + frame.rho] = r0
									a0 := r0
									movi @a1, F64_STEP_1E9
									invoke fm.cmp_gt
									if r0 == 0 then
										t0 = 0
										mem64[stack + frame.ok] = t0
										break
									end

									// alpha = (rho - R) / rho
									a0 = mem64[stack + frame.rho]
									a1 = mem64[ctx + StepAnalyticCtx.p_rmaj]
									invoke fm.sub
									a0 := r0
									a1 = mem64[stack + frame.rho]
									invoke fm.div
									mem64[ctx + StepAnalyticCtx.p_s0] = r0

									// radial_dot = du*(n.u) + dv*(n.v)
									a0 = ctx
									a0 += StepAnalyticCtx.v6
									a1 = ctx
									a1 += StepAnalyticCtx.u_dir
									invoke fm.vec3_dot
									a0 := r0
									a1 = mem64[stack + frame.du]
									invoke fm.mul
									mem64[ctx + StepAnalyticCtx.p_s1] = r0

									a0 = ctx
									a0 += StepAnalyticCtx.v6
									a1 = ctx
									a1 += StepAnalyticCtx.v_dir
									invoke fm.vec3_dot
									a0 := r0
									a1 = mem64[stack + frame.dv]
									invoke fm.mul
									a1 := r0
									a0 = mem64[ctx + StepAnalyticCtx.p_s1]
									invoke fm.add
									a0 := r0
									a1 = mem64[ctx + StepAnalyticCtx.p_s0]
									invoke fm.mul
									mem64[ctx + StepAnalyticCtx.p_s1] = r0

									// + dh * (n.a)
									a0 = ctx
									a0 += StepAnalyticCtx.v6
									a1 = ctx
									a1 += StepAnalyticCtx.a_dir
									invoke fm.vec3_dot
									a0 := r0
									a1 = mem64[stack + frame.dh]
									invoke fm.mul
									a1 := r0
									a0 = mem64[ctx + StepAnalyticCtx.p_s1]
									invoke fm.add
									a0 := r0
									a1 = mem64[ctx + StepAnalyticCtx.p_tol]
									invoke fm.cmp_gt
									if r0 == 0 then
										t0 = 0
										mem64[stack + frame.ok] = t0
										break
									end
								end

								t0 = mem64[stack + frame.i]
								t0 += 1
								mem64[stack + frame.i] = t0
							end

							t0 = mem64[stack + frame.vcnt]
							if t0 <u 32 then
								t0 = 0
								mem64[stack + frame.ok] = t0
							end
						end

						t0 = mem64[stack + frame.ok]
						if t0 ~= 0 then
							// Emit 4 exact quadrant TOROIDAL_SURFACE faces + 4 seam circle pairs!
							t0 = mem64[ctx + StepAnalyticCtx.a_dir + 0]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.ax] = t0
							t0 = mem64[ctx + StepAnalyticCtx.a_dir + 8]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.ay] = t0
							t0 = mem64[ctx + StepAnalyticCtx.a_dir + 16]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.az] = t0
							t0 = mem64[ctx + StepAnalyticCtx.u_dir + 0]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rx] = t0
							t0 = mem64[ctx + StepAnalyticCtx.u_dir + 8]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.ry] = t0
							t0 = mem64[ctx + StepAnalyticCtx.u_dir + 16]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rz] = t0

							// Ring 0: outer equator (C, R + r)
							t0 = mem64[ctx + StepAnalyticCtx.center + 0]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cx] = t0
							t0 = mem64[ctx + StepAnalyticCtx.center + 8]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cy] = t0
							t0 = mem64[ctx + StepAnalyticCtx.center + 16]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cz] = t0
							a0 = mem64[ctx + StepAnalyticCtx.p_rmaj]
							a1 = mem64[ctx + StepAnalyticCtx.p_rmin]
							invoke fm.add
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = r0
							a0 = ctx
							a1 = ctx
							a1 += StepAnalyticCtx.stage_nid
							a2 = ctx
							a2 += StepAnalyticCtx.c_spec
							a3 = ctx
							a3 += StepAnalyticCtx.ring0
							invoke _step_emit_circle_pair

							// Ring 1: top crown (C + r*A, R)
							a0 = ctx
							a0 += StepAnalyticCtx.v0
							a1 = ctx
							a1 += StepAnalyticCtx.a_dir
							a2 = mem64[ctx + StepAnalyticCtx.p_rmin]
							invoke fm.vec3_scale
							a0 = ctx
							a0 += StepAnalyticCtx.c_spec
							a1 = ctx
							a1 += StepAnalyticCtx.center
							a2 = ctx
							a2 += StepAnalyticCtx.v0
							invoke fm.vec3_add
							t0 = mem64[ctx + StepAnalyticCtx.p_rmaj]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = t0
							a0 = ctx
							a1 = ctx
							a1 += StepAnalyticCtx.stage_nid
							a2 = ctx
							a2 += StepAnalyticCtx.c_spec
							a3 = ctx
							a3 += StepAnalyticCtx.ring1
							invoke _step_emit_circle_pair

							// Ring 2: inner equator (C, R - r)
							t0 = mem64[ctx + StepAnalyticCtx.center + 0]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cx] = t0
							t0 = mem64[ctx + StepAnalyticCtx.center + 8]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cy] = t0
							t0 = mem64[ctx + StepAnalyticCtx.center + 16]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cz] = t0
							a0 = mem64[ctx + StepAnalyticCtx.p_rmaj]
							a1 = mem64[ctx + StepAnalyticCtx.p_rmin]
							invoke fm.sub
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = r0
							a0 = ctx
							a1 = ctx
							a1 += StepAnalyticCtx.stage_nid
							a2 = ctx
							a2 += StepAnalyticCtx.c_spec
							a3 = ctx
							a3 += StepAnalyticCtx.ring2
							invoke _step_emit_circle_pair

							// Ring 3: bottom crown (C - r*A, R)
							a0 = ctx
							a0 += StepAnalyticCtx.v0
							a1 = ctx
							a1 += StepAnalyticCtx.a_dir
							a2 = mem64[ctx + StepAnalyticCtx.p_rmin]
							invoke fm.vec3_scale
							a0 = ctx
							a0 += StepAnalyticCtx.c_spec
							a1 = ctx
							a1 += StepAnalyticCtx.center
							a2 = ctx
							a2 += StepAnalyticCtx.v0
							invoke fm.vec3_sub
							t0 = mem64[ctx + StepAnalyticCtx.p_rmaj]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = t0
							a0 = ctx
							a1 = ctx
							a1 += StepAnalyticCtx.stage_nid
							a2 = ctx
							a2 += StepAnalyticCtx.c_spec
							a3 = ctx
							a3 += StepAnalyticCtx.ring3
							invoke _step_emit_circle_pair

							// TOROIDAL_SURFACE reusing ring0's AXIS2_PLACEMENT_3D at C
							a0 = ctx
							a1 = ctx
							a1 += StepAnalyticCtx.stage_nid
							a2 = STEP_SURF_TORUS
							a3 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ax_id]
							a4 = mem64[ctx + StepAnalyticCtx.p_rmaj]
							a5 = mem64[ctx + StepAnalyticCtx.p_rmin]
							invoke _step_emit_surf
							mem64[ctx + StepAnalyticCtx.p_surf] = r0

							// Emit 4 quadrant ADVANCED_FACEs: q=0..3 between ring[q] (+u) and ring[(q+1)&3] (-u)
							t0 = 0
							mem64[stack + frame.i] = t0
							while t0 <u 4 do
								t1 = t0
								a0 = 96
								t1 *= a0
								a0 = ctx
								a0 += StepAnalyticCtx.ring0
								a0 += t1
								mem64[ctx + StepAnalyticCtx.p_c0] = a0

								t1 = t0
								t1 += 1
								t1 &= 3
								a0 = 96
								t1 *= a0
								a0 = ctx
								a0 += StepAnalyticCtx.ring0
								a0 += t1
								mem64[ctx + StepAnalyticCtx.p_c1] = a0

								// Outer bound (+u on r_lo)
								t1 = mem64[ctx + StepAnalyticCtx.p_c0]
								a2 = mem32[t1 + StepCircleOut.ec1]
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32

								t1 = mem64[ctx + StepAnalyticCtx.p_c0]
								a2 = mem32[t1 + StepCircleOut.ec2]
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 2
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32

								// Inner bound (-u on r_hi)
								t1 = mem64[ctx + StepAnalyticCtx.p_c1]
								a2 = mem32[t1 + StepCircleOut.ec2]
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32

								t1 = mem64[ctx + StepAnalyticCtx.p_c1]
								a2 = mem32[t1 + StepCircleOut.ec1]
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 2
								a4 = 0
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 4] = r0:32

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 2
								a4 = mem64[ctx + StepAnalyticCtx.p_surf]
								a5 = 1
								invoke _step_emit_adv_face
								a1 := r0
								t0 = mem64[stack + frame.i]
								t1 = t0
								t1 <<= 2
								a0 = ctx
								a0 += StepAnalyticCtx.af_ids
								mem32[a0 + t1] = a1:32

								t0 += 1
								mem64[stack + frame.i] = t0
							end

							a0 = ctx
							a1 = ctx
							a1 += StepAnalyticCtx.stage_nid
							a2 = ctx
							a2 += StepAnalyticCtx.af_ids
							a3 = 4
							a4 = mem64[ctx + StepAnalyticCtx.part_idx]
							invoke _step_emit_shell_msb
							msb = r0
							break
						end

						t0 = mem64[stack + frame.ax_i]
						t0 += 1
						mem64[stack + frame.ax_i] = t0
					end
				end
			end

			r0 = msb
		end
		ret
	end

// _step_find_revolved_axis(arg0=*StepAnalyticCtx ctx) -> ret0=1|0
// Detects the dominant cap plane normal N_cand via 4-slot Misra-Gries majority voting over triangle normals.
// If N_cand is not already parallel to X/Y/Z, constructs exact right-handed orthonormal basis
// (U = normalize(cross(ref, A)), V = cross(A, U), A = N_cand) in ctx.(u_dir, v_dir, a_dir) and returns 1.
align 4
_step_find_revolved_axis:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(slots: u8[128], i: u64, s: u64, matched: u64, best_s: u64, best_c: u64), align 16
			let ctx @ abi.s0, mp @ abi.s1, tc @ abi.s2, slots_p @ abi.s3, ok @ abi.s4
			ctx = a0
			mp = mem64[ctx + StepAnalyticCtx.mp]
			tc = mem64[ctx + StepAnalyticCtx.tc]
			addr_stack @slots_p, frame.slots
			ok = 0

			// Initialize 4 candidate normal slots (each 32 bytes: nx, ny, nz, cnt)
			t0 = 0
			a0 = 0
			while t0 <u 4 do
				t1 = t0
				t1 <<= 5
				t1 += slots_p
				mem64[t1 + 24] = a0
				t0 += 1
			end

			// Pass 1: 4-slot Misra-Gries majority vote on undirected triangle normals
			t0 = 0
			mem64[stack + frame.i] = t0
			while t0 <u tc do
				t1 = t0
				t1 <<= 2
				a0 = mem64[mp + abi0.EditMesh.tris_i0]
				a1 = mem32[a0 + t1]
				a0 = mp
				a2 = ctx
				a2 += StepAnalyticCtx.v0
				invoke _step_load_vert

				t1 = mem64[stack + frame.i]
				t1 <<= 2
				a0 = mem64[mp + abi0.EditMesh.tris_i1]
				a1 = mem32[a0 + t1]
				a0 = mp
				a2 = ctx
				a2 += StepAnalyticCtx.v1
				invoke _step_load_vert

				t1 = mem64[stack + frame.i]
				t1 <<= 2
				a0 = mem64[mp + abi0.EditMesh.tris_i2]
				a1 = mem32[a0 + t1]
				a0 = mp
				a2 = ctx
				a2 += StepAnalyticCtx.v2
				invoke _step_load_vert

				a0 = ctx
				a0 += StepAnalyticCtx.v3
				a1 = ctx
				a1 += StepAnalyticCtx.v1
				a2 = ctx
				a2 += StepAnalyticCtx.v0
				invoke fm.vec3_sub
				a0 = ctx
				a0 += StepAnalyticCtx.v4
				a1 = ctx
				a1 += StepAnalyticCtx.v2
				a2 = ctx
				a2 += StepAnalyticCtx.v0
				invoke fm.vec3_sub
				a0 = ctx
				a0 += StepAnalyticCtx.v3
				a1 = ctx
				a1 += StepAnalyticCtx.v4
				a2 = ctx
				a2 += StepAnalyticCtx.v5
				invoke fm.vec3_cross
				a0 = ctx
				a0 += StepAnalyticCtx.v5
				a1 = ctx
				a1 += StepAnalyticCtx.v6
				invoke fm.vec3_norm
				a0 := r0
				movi @a1, F64_STEP_EPS
				invoke fm.cmp_gt
				if r0 ~= 0 then
					t0 = 0
					mem64[stack + frame.matched] = t0
					mem64[stack + frame.s] = t0
					while t0 <u 4 do
						t1 = t0
						t1 <<= 5
						t1 += slots_p
						a0 = mem64[t1 + 24]
						if a0 >u 0 then
							a0 = ctx
							a0 += StepAnalyticCtx.v6
							a1 = t1
							invoke fm.vec3_dot
							a0 := r0
							invoke fm.abs
							a0 := r0
							movi @a1, F64_STEP_09995
							invoke fm.cmp_gt
							if r0 ~= 0 then
								t0 = mem64[stack + frame.s]
								t1 = t0
								t1 <<= 5
								t1 += slots_p
								a0 = mem64[t1 + 24]
								a0 += 1
								mem64[t1 + 24] = a0
								t0 = 1
								mem64[stack + frame.matched] = t0
								break
							end
						end
						t0 = mem64[stack + frame.s]
						t0 += 1
						mem64[stack + frame.s] = t0
					end

					t0 = mem64[stack + frame.matched]
					if t0 == 0 then
						t0 = 0
						while t0 <u 4 do
							t1 = t0
							t1 <<= 5
							t1 += slots_p
							a0 = mem64[t1 + 24]
							if a0 == 0 then
								a0 = mem64[ctx + StepAnalyticCtx.v6 + 0]
								mem64[t1 + 0] = a0
								a0 = mem64[ctx + StepAnalyticCtx.v6 + 8]
								mem64[t1 + 8] = a0
								a0 = mem64[ctx + StepAnalyticCtx.v6 + 16]
								mem64[t1 + 16] = a0
								a0 = 1
								mem64[t1 + 24] = a0
								mem64[stack + frame.matched] = a0
								break
							end
							t0 += 1
						end
					end

					t0 = mem64[stack + frame.matched]
					if t0 == 0 then
						t0 = 0
						while t0 <u 4 do
							t1 = t0
							t1 <<= 5
							t1 += slots_p
							a0 = mem64[t1 + 24]
							if a0 >u 0 then
								a0 -= 1
								mem64[t1 + 24] = a0
							end
							t0 += 1
						end
					end
				end

				t0 = mem64[stack + frame.i]
				t0 += 1
				mem64[stack + frame.i] = t0
			end

			// Pick highest-count candidate normal
			t0 = 0
			mem64[stack + frame.best_s] = t0
			mem64[stack + frame.best_c] = t0
			while t0 <u 4 do
				t1 = t0
				t1 <<= 5
				t1 += slots_p
				a0 = mem64[t1 + 24]
				a1 = mem64[stack + frame.best_c]
				if a0 >u a1 then
					mem64[stack + frame.best_c] = a0
					mem64[stack + frame.best_s] = t0
				end
				t0 += 1
			end

			t0 = mem64[stack + frame.best_c]
			if t0 >u 0 then
				t1 = mem64[stack + frame.best_s]
				t1 <<= 5
				t1 += slots_p
				a0 = mem64[t1 + 0]
				mem64[ctx + StepAnalyticCtx.a_dir + 0] = a0
				a0 = mem64[t1 + 8]
				mem64[ctx + StepAnalyticCtx.a_dir + 8] = a0
				a0 = mem64[t1 + 16]
				mem64[ctx + StepAnalyticCtx.a_dir + 16] = a0

				// Skip if already parallel to world X/Y/Z
				a0 = mem64[ctx + StepAnalyticCtx.a_dir + 0]
				invoke fm.abs
				a0 := r0
				movi @a1, F64_STEP_0999999
				invoke fm.cmp_lt
				if r0 ~= 0 then
					a0 = mem64[ctx + StepAnalyticCtx.a_dir + 8]
					invoke fm.abs
					a0 := r0
					movi @a1, F64_STEP_0999999
					invoke fm.cmp_lt
					if r0 ~= 0 then
						a0 = mem64[ctx + StepAnalyticCtx.a_dir + 16]
						invoke fm.abs
						a0 := r0
						movi @a1, F64_STEP_0999999
						invoke fm.cmp_lt
						if r0 ~= 0 then
							// Choose well-conditioned ref vector not parallel to A
							t0 = 0
							movi @t1, fm.F64_ONE
							mem64[ctx + StepAnalyticCtx.v0 + 0] = t0
							mem64[ctx + StepAnalyticCtx.v0 + 8] = t0
							mem64[ctx + StepAnalyticCtx.v0 + 16] = t0
							a0 = mem64[ctx + StepAnalyticCtx.a_dir + 0]
							invoke fm.abs
							a0 := r0
							movi @a1, F64_STEP_085
							invoke fm.cmp_lt
							movi @t1, fm.F64_ONE
							if r0 ~= 0 then
								mem64[ctx + StepAnalyticCtx.v0 + 0] = t1
							else
								mem64[ctx + StepAnalyticCtx.v0 + 8] = t1
							end

							// U = normalize(cross(ref, A)), V = cross(A, U)
							a0 = ctx
							a0 += StepAnalyticCtx.v0
							a1 = ctx
							a1 += StepAnalyticCtx.a_dir
							a2 = ctx
							a2 += StepAnalyticCtx.v1
							invoke fm.vec3_cross
							a0 = ctx
							a0 += StepAnalyticCtx.v1
							a1 = ctx
							a1 += StepAnalyticCtx.u_dir
							invoke fm.vec3_norm
							a0 := r0
							movi @a1, F64_STEP_EPS
							invoke fm.cmp_gt
							if r0 ~= 0 then
								a0 = ctx
								a0 += StepAnalyticCtx.a_dir
								a1 = ctx
								a1 += StepAnalyticCtx.u_dir
								a2 = ctx
								a2 += StepAnalyticCtx.v_dir
								invoke fm.vec3_cross
								ok = 1
							end
						end
					end
				end
			end

			r0 = ok
		end
		ret
	end

// _step_try_revolved(arg0=*StepAnalyticCtx ctx) -> ret0=msb_id (0 if not cyl/pipe/frustum/cone)
align 4
_step_try_revolved:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(i: u64, k: u64, ax_i: u64, ok: u64, na: u64, nhu: u64, nhv: u64, srad: u64, pu: u64, pv: u64, hp: u64, rhop: u64), align 16
			let ctx @ abi.s0, mp @ abi.s1, vc @ abi.s2, tc @ abi.s3, msb @ abi.s4
			ctx = a0
			mp = mem64[ctx + StepAnalyticCtx.mp]
			vc = mem64[ctx + StepAnalyticCtx.vc]
			tc = mem64[ctx + StepAnalyticCtx.tc]
			msb = 0

			if vc >=u 10 then
				if tc >=u 16 then
					t0 = 0
					mem64[stack + frame.ax_i] = t0
					while t0 <u 4 do
						if t0 <u 3 then
							if t0 == 0 then
								a1 = 2
							elseif t0 == 1 then
								a1 = 0
							else
								a1 = 1
							end
							a0 = ctx
							invoke _step_set_axis_basis
						else
							a0 = ctx
							invoke _step_find_revolved_axis
							if r0 == 0 then
								break
							end
						end

						// Pass 1: compute mean (u_c, v_c) and [h_min, h_max]
						t0 = 0
						mem64[ctx + StepAnalyticCtx.p_s0] = t0
						mem64[ctx + StepAnalyticCtx.p_s1] = t0
						movi @t0, F64_STEP_INF
						movi @t1, F64_STEP_NINF
						mem64[ctx + StepAnalyticCtx.p_hmin] = t0
						mem64[ctx + StepAnalyticCtx.p_hmax] = t1

						t0 = 0
						mem64[stack + frame.i] = t0
						while t0 <u vc do
							a0 = mp
							a1 = t0
							a2 = ctx
							a2 += StepAnalyticCtx.v0
							invoke _step_load_vert

							a0 = ctx
							a0 += StepAnalyticCtx.v0
							a1 = ctx
							a1 += StepAnalyticCtx.u_dir
							invoke fm.vec3_dot
							a1 := r0
							a0 = mem64[ctx + StepAnalyticCtx.p_s0]
							invoke fm.add
							mem64[ctx + StepAnalyticCtx.p_s0] = r0

							a0 = ctx
							a0 += StepAnalyticCtx.v0
							a1 = ctx
							a1 += StepAnalyticCtx.v_dir
							invoke fm.vec3_dot
							a1 := r0
							a0 = mem64[ctx + StepAnalyticCtx.p_s1]
							invoke fm.add
							mem64[ctx + StepAnalyticCtx.p_s1] = r0

							a0 = ctx
							a0 += StepAnalyticCtx.v0
							a1 = ctx
							a1 += StepAnalyticCtx.a_dir
							invoke fm.vec3_dot
							mem64[stack + frame.hp] = r0
							a0 := r0
							a1 = mem64[ctx + StepAnalyticCtx.p_hmin]
							invoke fm.min
							mem64[ctx + StepAnalyticCtx.p_hmin] = r0
							a0 = mem64[stack + frame.hp]
							a1 = mem64[ctx + StepAnalyticCtx.p_hmax]
							invoke fm.max
							mem64[ctx + StepAnalyticCtx.p_hmax] = r0

							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
						end

						a0 = vc
						invoke fm.from_i64
						mem64[ctx + StepAnalyticCtx.p_s2] = r0
						a1 := r0
						a0 = mem64[ctx + StepAnalyticCtx.p_s0]
						invoke fm.div
						mem64[ctx + StepAnalyticCtx.p_uc] = r0
						a0 = mem64[ctx + StepAnalyticCtx.p_s1]
						a1 = mem64[ctx + StepAnalyticCtx.p_s2]
						invoke fm.div
						mem64[ctx + StepAnalyticCtx.p_vc] = r0

						a0 = mem64[ctx + StepAnalyticCtx.p_hmax]
						a1 = mem64[ctx + StepAnalyticCtx.p_hmin]
						invoke fm.sub
						mem64[ctx + StepAnalyticCtx.p_hspan] = r0

						t0 = 1
						mem64[stack + frame.ok] = t0
						a0 := r0
						movi @a1, F64_STEP_1E9
						invoke fm.cmp_gt
						if r0 == 0 then
							t0 = 0
							mem64[stack + frame.ok] = t0
						end

						// Pass 2: partition triangles into top cap / bot cap / outward lat / inward lat
						t0 = mem64[stack + frame.ok]
						if t0 ~= 0 then
							a0 = mem64[ctx + StepAnalyticCtx.p_hspan]
							movi @a1, F64_STEP_1E3
							invoke fm.mul
							mem64[ctx + StepAnalyticCtx.p_tol] = r0     // h_tol = 1e-3 * H

							// Counters & sums:
							// p_c0 = top_cnt, p_c1 = bot_cnt, p_c2 = out_cnt, p_c3 = in_cnt, p_c4 = rbot_cnt, p_c5 = rtop_cnt
							// p_s0 = rbot_sum, p_s1 = rtop_sum, p_s2 = rin_sum, p_s3 = rin_cnt
							t0 = 0
							mem64[ctx + StepAnalyticCtx.p_c0] = t0
							mem64[ctx + StepAnalyticCtx.p_c1] = t0
							mem64[ctx + StepAnalyticCtx.p_c2] = t0
							mem64[ctx + StepAnalyticCtx.p_c3] = t0
							mem64[ctx + StepAnalyticCtx.p_c4] = t0
							mem64[ctx + StepAnalyticCtx.p_c5] = t0
							mem64[ctx + StepAnalyticCtx.p_s0] = t0
							mem64[ctx + StepAnalyticCtx.p_s1] = t0
							mem64[ctx + StepAnalyticCtx.p_s2] = t0
							mem64[ctx + StepAnalyticCtx.p_s3] = t0
							mem64[stack + frame.i] = t0

							while t0 <u tc do
								t1 = t0
								t1 <<= 2
								a0 = mem64[mp + abi0.EditMesh.tris_i0]
								a1 = mem32[a0 + t1]
								a0 = mp
								a2 = ctx
								a2 += StepAnalyticCtx.v0
								invoke _step_load_vert

								t1 = mem64[stack + frame.i]
								t1 <<= 2
								a0 = mem64[mp + abi0.EditMesh.tris_i1]
								a1 = mem32[a0 + t1]
								a0 = mp
								a2 = ctx
								a2 += StepAnalyticCtx.v1
								invoke _step_load_vert

								t1 = mem64[stack + frame.i]
								t1 <<= 2
								a0 = mem64[mp + abi0.EditMesh.tris_i2]
								a1 = mem32[a0 + t1]
								a0 = mp
								a2 = ctx
								a2 += StepAnalyticCtx.v2
								invoke _step_load_vert

								a0 = ctx
								a0 += StepAnalyticCtx.v3
								a1 = ctx
								a1 += StepAnalyticCtx.v1
								a2 = ctx
								a2 += StepAnalyticCtx.v0
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v4
								a1 = ctx
								a1 += StepAnalyticCtx.v2
								a2 = ctx
								a2 += StepAnalyticCtx.v0
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v3
								a1 = ctx
								a1 += StepAnalyticCtx.v4
								a2 = ctx
								a2 += StepAnalyticCtx.v5
								invoke fm.vec3_cross
								a0 = ctx
								a0 += StepAnalyticCtx.v5
								a1 = ctx
								a1 += StepAnalyticCtx.v6
								invoke fm.vec3_norm
								a0 := r0
								movi @a1, F64_STEP_EPS
								invoke fm.cmp_gt
								if r0 ~= 0 then
									a0 = ctx
									a0 += StepAnalyticCtx.v6
									a1 = ctx
									a1 += StepAnalyticCtx.a_dir
									invoke fm.vec3_dot
									mem64[stack + frame.na] = r0

									a0 := r0
									movi @a1, F64_STEP_0999
									invoke fm.cmp_gt
									if r0 ~= 0 then
										// Top cap: all 3 vertices must sit at h_max
										t0 = 0
										mem64[stack + frame.k] = t0
										while t0 <u 3 do
											t1 = t0
											a0 = 24
											t1 *= a0
											a0 = ctx
											a0 += StepAnalyticCtx.v0
											a0 += t1
											a1 = ctx
											a1 += StepAnalyticCtx.a_dir
											invoke fm.vec3_dot
											a0 := r0
											a1 = mem64[ctx + StepAnalyticCtx.p_hmax]
											invoke fm.sub
											a0 := r0
											invoke fm.abs
											a0 := r0
											a1 = mem64[ctx + StepAnalyticCtx.p_tol]
											invoke fm.cmp_lt
											if r0 == 0 then
												t0 = 0
												mem64[stack + frame.ok] = t0
												break
											end
											t0 = mem64[stack + frame.k]
											t0 += 1
											mem64[stack + frame.k] = t0
										end
										t0 = mem64[stack + frame.ok]
										if t0 == 0 then
											break
										end
										t0 = mem64[ctx + StepAnalyticCtx.p_c0]
										t0 += 1
										mem64[ctx + StepAnalyticCtx.p_c0] = t0
									else
										a0 = mem64[stack + frame.na]
										invoke fm.neg
										a0 := r0
										movi @a1, F64_STEP_0999
										invoke fm.cmp_gt
										if r0 ~= 0 then
											// Bottom cap: all 3 vertices must sit at h_min
											t0 = 0
											mem64[stack + frame.k] = t0
											while t0 <u 3 do
												t1 = t0
												a0 = 24
												t1 *= a0
												a0 = ctx
												a0 += StepAnalyticCtx.v0
												a0 += t1
												a1 = ctx
												a1 += StepAnalyticCtx.a_dir
												invoke fm.vec3_dot
												a0 := r0
												a1 = mem64[ctx + StepAnalyticCtx.p_hmin]
												invoke fm.sub
												a0 := r0
												invoke fm.abs
												a0 := r0
												a1 = mem64[ctx + StepAnalyticCtx.p_tol]
												invoke fm.cmp_lt
												if r0 == 0 then
													t0 = 0
													mem64[stack + frame.ok] = t0
													break
												end
												t0 = mem64[stack + frame.k]
												t0 += 1
												mem64[stack + frame.k] = t0
											end
											t0 = mem64[stack + frame.ok]
											if t0 == 0 then
												break
											end
											t0 = mem64[ctx + StepAnalyticCtx.p_c1]
											t0 += 1
											mem64[ctx + StepAnalyticCtx.p_c1] = t0
										else
											// Lateral triangle: check horizontal radial alignment (rejects boxes, prisms, bevels, gears!)
											a0 = ctx
											a0 += StepAnalyticCtx.v6
											a1 = ctx
											a1 += StepAnalyticCtx.u_dir
											invoke fm.vec3_dot
											mem64[stack + frame.nhu] = r0
											a0 = ctx
											a0 += StepAnalyticCtx.v6
											a1 = ctx
											a1 += StepAnalyticCtx.v_dir
											invoke fm.vec3_dot
											mem64[stack + frame.nhv] = r0

											a0 = mem64[stack + frame.nhu]
											a1 = mem64[stack + frame.nhv]
											invoke fm.hypot
											mem64[stack + frame.rhop] = r0
											a0 := r0
											movi @a1, F64_STEP_1E4
											invoke fm.cmp_gt
											if r0 == 0 then
												t0 = 0
												mem64[stack + frame.ok] = t0
												break
											end
											a0 = mem64[stack + frame.nhu]
											a1 = mem64[stack + frame.rhop]
											invoke fm.div
											mem64[stack + frame.nhu] = r0
											a0 = mem64[stack + frame.nhv]
											a1 = mem64[stack + frame.rhop]
											invoke fm.div
											mem64[stack + frame.nhv] = r0

											// Centroid G_t -> v3
											a0 = ctx
											a0 += StepAnalyticCtx.v3
											a1 = ctx
											a1 += StepAnalyticCtx.v0
											a2 = ctx
											a2 += StepAnalyticCtx.v1
											invoke fm.vec3_add
											a0 = ctx
											a0 += StepAnalyticCtx.v3
											a1 = ctx
											a1 += StepAnalyticCtx.v3
											a2 = ctx
											a2 += StepAnalyticCtx.v2
											invoke fm.vec3_add
											a0 = ctx
											a0 += StepAnalyticCtx.v3
											a1 = ctx
											a1 += StepAnalyticCtx.v3
											movi @a2, F64_STEP_THIRD
											invoke fm.vec3_scale

											a0 = ctx
											a0 += StepAnalyticCtx.v3
											a1 = ctx
											a1 += StepAnalyticCtx.u_dir
											invoke fm.vec3_dot
											a0 := r0
											a1 = mem64[ctx + StepAnalyticCtx.p_uc]
											invoke fm.sub
											mem64[stack + frame.pu] = r0

											a0 = ctx
											a0 += StepAnalyticCtx.v3
											a1 = ctx
											a1 += StepAnalyticCtx.v_dir
											invoke fm.vec3_dot
											a0 := r0
											a1 = mem64[ctx + StepAnalyticCtx.p_vc]
											invoke fm.sub
											mem64[stack + frame.pv] = r0

											a0 = mem64[stack + frame.pu]
											a1 = mem64[stack + frame.pv]
											invoke fm.hypot
											mem64[stack + frame.rhop] = r0
											a0 := r0
											movi @a1, F64_STEP_1E9
											invoke fm.cmp_gt
											if r0 == 0 then
												t0 = 0
												mem64[stack + frame.ok] = t0
												break
											end

											// srad = (nhu*pu + nhv*pv) / rho_g
											a0 = mem64[stack + frame.nhu]
											a1 = mem64[stack + frame.pu]
											invoke fm.mul
											mem64[stack + frame.srad] = r0
											a0 = mem64[stack + frame.nhv]
											a1 = mem64[stack + frame.pv]
											invoke fm.mul
											a1 := r0
											a0 = mem64[stack + frame.srad]
											invoke fm.add
											a0 := r0
											a1 = mem64[stack + frame.rhop]
											invoke fm.div
											mem64[stack + frame.srad] = r0

											a0 := r0
											invoke fm.abs
											a0 := r0
											movi @a1, F64_STEP_0975
											invoke fm.cmp_gt
											if r0 == 0 then
												t0 = 0
												mem64[stack + frame.ok] = t0
												break
											end

											// Check srad > 0 (outward) vs < 0 (inward)
											a0 = mem64[stack + frame.srad]
											a1 = 0
											invoke fm.cmp_gt
											if r0 ~= 0 then
												t0 = mem64[ctx + StepAnalyticCtx.p_c2]
												t0 += 1
												mem64[ctx + StepAnalyticCtx.p_c2] = t0
												t0 = 1
												mem64[stack + frame.srad] = t0
											else
												t0 = mem64[ctx + StepAnalyticCtx.p_c3]
												t0 += 1
												mem64[ctx + StepAnalyticCtx.p_c3] = t0
												t0 = 0
												mem64[stack + frame.srad] = t0
											end

											// Check all 3 vertices for circular radial alignment + accumulate radius samples
											t0 = 0
											mem64[stack + frame.k] = t0
											while t0 <u 3 do
												t1 = t0
												a0 = 24
												t1 *= a0
												a0 = ctx
												a0 += StepAnalyticCtx.v0
												a0 += t1
												a1 = ctx
												a1 += StepAnalyticCtx.u_dir
												invoke fm.vec3_dot
												a0 := r0
												a1 = mem64[ctx + StepAnalyticCtx.p_uc]
												invoke fm.sub
												mem64[stack + frame.pu] = r0

												t0 = mem64[stack + frame.k]
												t1 = t0
												a0 = 24
												t1 *= a0
												a0 = ctx
												a0 += StepAnalyticCtx.v0
												a0 += t1
												a1 = ctx
												a1 += StepAnalyticCtx.v_dir
												invoke fm.vec3_dot
												a0 := r0
												a1 = mem64[ctx + StepAnalyticCtx.p_vc]
												invoke fm.sub
												mem64[stack + frame.pv] = r0

												t0 = mem64[stack + frame.k]
												t1 = t0
												a0 = 24
												t1 *= a0
												a0 = ctx
												a0 += StepAnalyticCtx.v0
												a0 += t1
												a1 = ctx
												a1 += StepAnalyticCtx.a_dir
												invoke fm.vec3_dot
												mem64[stack + frame.hp] = r0

												a0 = mem64[stack + frame.pu]
												a1 = mem64[stack + frame.pv]
												invoke fm.hypot
												mem64[stack + frame.rhop] = r0

												// If rho_p > 1e-4 * H (not an apex vertex), check radial dot > 0.90
												a0 = mem64[ctx + StepAnalyticCtx.p_hspan]
												movi @a1, F64_STEP_1E4
												invoke fm.mul
												a1 := r0
												a0 = mem64[stack + frame.rhop]
												invoke fm.cmp_gt
												if r0 ~= 0 then
													a0 = mem64[stack + frame.nhu]
													a1 = mem64[stack + frame.pu]
													invoke fm.mul
													mem64[ctx + StepAnalyticCtx.p_rref] = r0
													a0 = mem64[stack + frame.nhv]
													a1 = mem64[stack + frame.pv]
													invoke fm.mul
													a1 := r0
													a0 = mem64[ctx + StepAnalyticCtx.p_rref]
													invoke fm.add
													a0 := r0
													a1 = mem64[stack + frame.rhop]
													invoke fm.div
													t0 = mem64[stack + frame.srad]
													if t0 == 0 then
														a0 := r0
														invoke fm.neg
													end
													a0 := r0
													movi @a1, F64_STEP_0975
													invoke fm.cmp_gt
													if r0 == 0 then
														t0 = 0
														mem64[stack + frame.ok] = t0
														break
													end
												end

												// Accumulate radius sums
												t0 = mem64[stack + frame.srad]
												if t0 ~= 0 then
													a0 = mem64[stack + frame.hp]
													a1 = mem64[ctx + StepAnalyticCtx.p_hmin]
													invoke fm.sub
													a0 := r0
													invoke fm.abs
													a0 := r0
													a1 = mem64[ctx + StepAnalyticCtx.p_tol]
													invoke fm.cmp_lt
													if r0 ~= 0 then
														a0 = mem64[ctx + StepAnalyticCtx.p_s0]
														a1 = mem64[stack + frame.rhop]
														invoke fm.add
														mem64[ctx + StepAnalyticCtx.p_s0] = r0
														t0 = mem64[ctx + StepAnalyticCtx.p_c4]
														t0 += 1
														mem64[ctx + StepAnalyticCtx.p_c4] = t0
													else
														a0 = mem64[stack + frame.hp]
														a1 = mem64[ctx + StepAnalyticCtx.p_hmax]
														invoke fm.sub
														a0 := r0
														invoke fm.abs
														a0 := r0
														a1 = mem64[ctx + StepAnalyticCtx.p_tol]
														invoke fm.cmp_lt
														if r0 ~= 0 then
															a0 = mem64[ctx + StepAnalyticCtx.p_s1]
															a1 = mem64[stack + frame.rhop]
															invoke fm.add
															mem64[ctx + StepAnalyticCtx.p_s1] = r0
															t0 = mem64[ctx + StepAnalyticCtx.p_c5]
															t0 += 1
															mem64[ctx + StepAnalyticCtx.p_c5] = t0
														end
													end
												else
													a0 = mem64[ctx + StepAnalyticCtx.p_s2]
													a1 = mem64[stack + frame.rhop]
													invoke fm.add
													mem64[ctx + StepAnalyticCtx.p_s2] = r0
													t0 = mem64[ctx + StepAnalyticCtx.p_s3]
													t0 += 1
													mem64[ctx + StepAnalyticCtx.p_s3] = t0
												end

												t0 = mem64[stack + frame.k]
												t0 += 1
												mem64[stack + frame.k] = t0
											end

											t0 = mem64[stack + frame.ok]
											if t0 == 0 then
												break
											end
										end
									end
								end

								t0 = mem64[stack + frame.i]
								t0 += 1
								mem64[stack + frame.i] = t0
							end
						end

						// Evaluate subtype and run strict Pass 3 verification
						t0 = 0
						mem64[ctx + StepAnalyticCtx.p_kind] = t0
						t0 = mem64[stack + frame.ok]
						if t0 ~= 0 then
							// Require (top_cnt > 0 || bot_cnt > 0) AND out_cnt >= 32 (both caps: cyl/frustum/pipe) or >= 16 (single cap: pointed cone)
							t0 = mem64[ctx + StepAnalyticCtx.p_c2]
							t1 = mem64[ctx + StepAnalyticCtx.p_c0]
							a0 = mem64[ctx + StepAnalyticCtx.p_c1]
							a1 = t1
							a1 |= a0
							if a1 == 0 then
								t0 = 0
								mem64[stack + frame.ok] = t0
							elseif t1 >u 0 then
								if a0 >u 0 then
									if t0 <u 32 then
										t0 = 0
										mem64[stack + frame.ok] = t0
									end
								elseif t0 <u 16 then
									t0 = 0
									mem64[stack + frame.ok] = t0
								end
							elseif t0 <u 16 then
								t0 = 0
								mem64[stack + frame.ok] = t0
							end
						end

						t0 = mem64[stack + frame.ok]
						if t0 ~= 0 then
							// r_bot, r_top, R_ref = max(r_bot, r_top)
							t0 = mem64[ctx + StepAnalyticCtx.p_c4]
							if t0 >u 0 then
								a0 = t0
								invoke fm.from_i64
								a1 := r0
								a0 = mem64[ctx + StepAnalyticCtx.p_s0]
								invoke fm.div
								mem64[ctx + StepAnalyticCtx.p_rbot] = r0
							else
								t0 = 0
								mem64[ctx + StepAnalyticCtx.p_rbot] = t0
							end

							t0 = mem64[ctx + StepAnalyticCtx.p_c5]
							if t0 >u 0 then
								a0 = t0
								invoke fm.from_i64
								a1 := r0
								a0 = mem64[ctx + StepAnalyticCtx.p_s1]
								invoke fm.div
								mem64[ctx + StepAnalyticCtx.p_rtop] = r0
							else
								t0 = 0
								mem64[ctx + StepAnalyticCtx.p_rtop] = t0
							end

							a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
							a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
							invoke fm.max
							mem64[ctx + StepAnalyticCtx.p_rref] = r0
							a0 := r0
							movi @a1, F64_STEP_1E9
							invoke fm.cmp_gt
							if r0 == 0 then
								t0 = 0
								mem64[stack + frame.ok] = t0
							end
						end

						t0 = mem64[stack + frame.ok]
						if t0 ~= 0 then
							a0 = mem64[ctx + StepAnalyticCtx.p_rref]
							movi @a1, F64_STEP_2E3
							invoke fm.mul
							mem64[ctx + StepAnalyticCtx.p_tol] = r0     // r_tol = 2e-3 * R_ref

							t0 = mem64[ctx + StepAnalyticCtx.p_c3]      // in_cnt
							if t0 >u 0 then
								// ---- Pipe Candidate (kind = 2) ----
								t1 = mem64[ctx + StepAnalyticCtx.p_c0]
								a0 = mem64[ctx + StepAnalyticCtx.p_c1]
								a1 = mem64[ctx + StepAnalyticCtx.p_s3]
								if t0 <u 32 then
									t0 = 0
									mem64[stack + frame.ok] = t0
								elseif t1 == 0 then
									t0 = 0
									mem64[stack + frame.ok] = t0
								elseif a0 == 0 then
									t0 = 0
									mem64[stack + frame.ok] = t0
								elseif a1 == 0 then
									t0 = 0
									mem64[stack + frame.ok] = t0
								end

								t0 = mem64[stack + frame.ok]
								if t0 ~= 0 then
									// |r_bot - r_top| < r_tol
									a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
									a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
									invoke fm.sub
									a0 := r0
									invoke fm.abs
									a0 := r0
									a1 = mem64[ctx + StepAnalyticCtx.p_tol]
									invoke fm.cmp_lt
									if r0 == 0 then
										t0 = 0
										mem64[stack + frame.ok] = t0
									end
								end

								t0 = mem64[stack + frame.ok]
								if t0 ~= 0 then
									a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
									a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
									invoke fm.add
									a0 := r0
									movi @a1, fm.F64_HALF
									invoke fm.mul
									mem64[ctx + StepAnalyticCtx.p_rout] = r0

									a0 = mem64[ctx + StepAnalyticCtx.p_s3]
									invoke fm.from_i64
									a1 := r0
									a0 = mem64[ctx + StepAnalyticCtx.p_s2]
									invoke fm.div
									mem64[ctx + StepAnalyticCtx.p_rin] = r0

									// R_in > 1e-9 and R_out - R_in > 1e-4 * R_out
									a0 := r0
									movi @a1, F64_STEP_1E9
									invoke fm.cmp_gt
									if r0 == 0 then
										t0 = 0
										mem64[stack + frame.ok] = t0
									else
										a0 = mem64[ctx + StepAnalyticCtx.p_rout]
										a1 = mem64[ctx + StepAnalyticCtx.p_rin]
										invoke fm.sub
										mem64[stack + frame.rhop] = r0
										a0 = mem64[ctx + StepAnalyticCtx.p_rout]
										movi @a1, F64_STEP_1E4
										invoke fm.mul
										a1 := r0
										a0 = mem64[stack + frame.rhop]
										invoke fm.cmp_gt
										if r0 == 0 then
											t0 = 0
											mem64[stack + frame.ok] = t0
										end
									end
								end

								// Pass 3 (Pipe): every lateral tri vertical (|na| < 1e-3), verts strictly on R_out or R_in
								t0 = mem64[stack + frame.ok]
								if t0 ~= 0 then
									t0 = 0
									mem64[stack + frame.i] = t0
									while t0 <u tc do
										t1 = t0
										t1 <<= 2
										a0 = mem64[mp + abi0.EditMesh.tris_i0]
										a1 = mem32[a0 + t1]
										a0 = mp
										a2 = ctx
										a2 += StepAnalyticCtx.v0
										invoke _step_load_vert
										t1 = mem64[stack + frame.i]
										t1 <<= 2
										a0 = mem64[mp + abi0.EditMesh.tris_i1]
										a1 = mem32[a0 + t1]
										a0 = mp
										a2 = ctx
										a2 += StepAnalyticCtx.v1
										invoke _step_load_vert
										t1 = mem64[stack + frame.i]
										t1 <<= 2
										a0 = mem64[mp + abi0.EditMesh.tris_i2]
										a1 = mem32[a0 + t1]
										a0 = mp
										a2 = ctx
										a2 += StepAnalyticCtx.v2
										invoke _step_load_vert

										a0 = ctx
										a0 += StepAnalyticCtx.v3
										a1 = ctx
										a1 += StepAnalyticCtx.v1
										a2 = ctx
										a2 += StepAnalyticCtx.v0
										invoke fm.vec3_sub
										a0 = ctx
										a0 += StepAnalyticCtx.v4
										a1 = ctx
										a1 += StepAnalyticCtx.v2
										a2 = ctx
										a2 += StepAnalyticCtx.v0
										invoke fm.vec3_sub
										a0 = ctx
										a0 += StepAnalyticCtx.v3
										a1 = ctx
										a1 += StepAnalyticCtx.v4
										a2 = ctx
										a2 += StepAnalyticCtx.v5
										invoke fm.vec3_cross
										a0 = ctx
										a0 += StepAnalyticCtx.v5
										a1 = ctx
										a1 += StepAnalyticCtx.v6
										invoke fm.vec3_norm
										a0 := r0
										movi @a1, F64_STEP_EPS
										invoke fm.cmp_gt
										if r0 ~= 0 then
											a0 = ctx
											a0 += StepAnalyticCtx.v6
											a1 = ctx
											a1 += StepAnalyticCtx.a_dir
											invoke fm.vec3_dot
											a0 := r0
											invoke fm.abs
											mem64[stack + frame.na] = r0
											a0 := r0
											movi @a1, F64_STEP_0999
											invoke fm.cmp_le
											if r0 ~= 0 then
												// Lateral tri: |na| < 1e-3
												a0 = mem64[stack + frame.na]
												movi @a1, F64_STEP_1E3
												invoke fm.cmp_lt
												if r0 == 0 then
													t0 = 0
													mem64[stack + frame.ok] = t0
													break
												end

												// Determine out vs in via centroid radial sign
												a0 = ctx
												a0 += StepAnalyticCtx.v3
												a1 = ctx
												a1 += StepAnalyticCtx.v0
												a2 = ctx
												a2 += StepAnalyticCtx.v1
												invoke fm.vec3_add
												a0 = ctx
												a0 += StepAnalyticCtx.v3
												a1 = ctx
												a1 += StepAnalyticCtx.v3
												a2 = ctx
												a2 += StepAnalyticCtx.v2
												invoke fm.vec3_add
												a0 = ctx
												a0 += StepAnalyticCtx.v3
												a1 = ctx
												a1 += StepAnalyticCtx.v3
												movi @a2, F64_STEP_THIRD
												invoke fm.vec3_scale

												a0 = ctx
												a0 += StepAnalyticCtx.v3
												a1 = ctx
												a1 += StepAnalyticCtx.u_dir
												invoke fm.vec3_dot
												a0 := r0
												a1 = mem64[ctx + StepAnalyticCtx.p_uc]
												invoke fm.sub
												mem64[stack + frame.pu] = r0
												a0 = ctx
												a0 += StepAnalyticCtx.v3
												a1 = ctx
												a1 += StepAnalyticCtx.v_dir
												invoke fm.vec3_dot
												a0 := r0
												a1 = mem64[ctx + StepAnalyticCtx.p_vc]
												invoke fm.sub
												mem64[stack + frame.pv] = r0

												a0 = ctx
												a0 += StepAnalyticCtx.v6
												a1 = ctx
												a1 += StepAnalyticCtx.u_dir
												invoke fm.vec3_dot
												a0 := r0
												a1 = mem64[stack + frame.pu]
												invoke fm.mul
												mem64[stack + frame.srad] = r0
												a0 = ctx
												a0 += StepAnalyticCtx.v6
												a1 = ctx
												a1 += StepAnalyticCtx.v_dir
												invoke fm.vec3_dot
												a0 := r0
												a1 = mem64[stack + frame.pv]
												invoke fm.mul
												a1 := r0
												a0 = mem64[stack + frame.srad]
												invoke fm.add
												a0 := r0
												a1 = 0
												invoke fm.cmp_gt
												if r0 ~= 0 then
													t0 = mem64[ctx + StepAnalyticCtx.p_rout]
												else
													t0 = mem64[ctx + StepAnalyticCtx.p_rin]
												end
												mem64[stack + frame.srad] = t0  // expected radius

												t0 = 0
												mem64[stack + frame.k] = t0
												while t0 <u 3 do
													t1 = t0
													a0 = 24
													t1 *= a0
													a0 = ctx
													a0 += StepAnalyticCtx.v0
													a0 += t1
													a1 = ctx
													a1 += StepAnalyticCtx.u_dir
													invoke fm.vec3_dot
													a0 := r0
													a1 = mem64[ctx + StepAnalyticCtx.p_uc]
													invoke fm.sub
													mem64[stack + frame.pu] = r0

													t0 = mem64[stack + frame.k]
													t1 = t0
													a0 = 24
													t1 *= a0
													a0 = ctx
													a0 += StepAnalyticCtx.v0
													a0 += t1
													a1 = ctx
													a1 += StepAnalyticCtx.v_dir
													invoke fm.vec3_dot
													a0 := r0
													a1 = mem64[ctx + StepAnalyticCtx.p_vc]
													invoke fm.sub
													a1 := r0
													a0 = mem64[stack + frame.pu]
													invoke fm.hypot
													a0 := r0
													a1 = mem64[stack + frame.srad]
													invoke fm.sub
													a0 := r0
													invoke fm.abs
													a0 := r0
													a1 = mem64[ctx + StepAnalyticCtx.p_tol]
													invoke fm.cmp_lt
													if r0 == 0 then
														t0 = 0
														mem64[stack + frame.ok] = t0
														break
													end
													t0 = mem64[stack + frame.k]
													t0 += 1
													mem64[stack + frame.k] = t0
												end
												t0 = mem64[stack + frame.ok]
												if t0 == 0 then
													break
												end
											end
										end

										t0 = mem64[stack + frame.i]
										t0 += 1
										mem64[stack + frame.i] = t0
									end
								end

								// Also check every vertex in mesh lies in [R_in - tol, R_out + tol]
								t0 = mem64[stack + frame.ok]
								if t0 ~= 0 then
									t0 = 0
									mem64[stack + frame.i] = t0
									while t0 <u vc do
										a0 = mp
										a1 = t0
										a2 = ctx
										a2 += StepAnalyticCtx.v0
										invoke _step_load_vert
										a0 = ctx
										a0 += StepAnalyticCtx.v0
										a1 = ctx
										a1 += StepAnalyticCtx.u_dir
										invoke fm.vec3_dot
										a0 := r0
										a1 = mem64[ctx + StepAnalyticCtx.p_uc]
										invoke fm.sub
										mem64[stack + frame.pu] = r0
										a0 = ctx
										a0 += StepAnalyticCtx.v0
										a1 = ctx
										a1 += StepAnalyticCtx.v_dir
										invoke fm.vec3_dot
										a0 := r0
										a1 = mem64[ctx + StepAnalyticCtx.p_vc]
										invoke fm.sub
										a1 := r0
										a0 = mem64[stack + frame.pu]
										invoke fm.hypot
										mem64[stack + frame.rhop] = r0

										a0 = mem64[ctx + StepAnalyticCtx.p_rout]
										a1 = mem64[ctx + StepAnalyticCtx.p_tol]
										invoke fm.add
										a1 := r0
										a0 = mem64[stack + frame.rhop]
										invoke fm.cmp_le
										if r0 == 0 then
											t0 = 0
											mem64[stack + frame.ok] = t0
											break
										end
										a0 = mem64[ctx + StepAnalyticCtx.p_rin]
										a1 = mem64[ctx + StepAnalyticCtx.p_tol]
										invoke fm.sub
										a0 := r0
										a1 = mem64[stack + frame.rhop]
										invoke fm.cmp_le
										if r0 == 0 then
											t0 = 0
											mem64[stack + frame.ok] = t0
											break
										end

										t0 = mem64[stack + frame.i]
										t0 += 1
										mem64[stack + frame.i] = t0
									end
								end

								t0 = mem64[stack + frame.ok]
								if t0 ~= 0 then
									t0 = 2
									mem64[ctx + StepAnalyticCtx.p_kind] = t0
								end
							else
								// ---- Solid Cylinder / Frustum / Cone Candidate (in_cnt == 0) ----
								// Expected lateral axial normal component: n_a_exp = (r_bot - r_top) / hypot(r_bot - r_top, H)
								a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
								a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
								invoke fm.sub
								mem64[stack + frame.pu] = r0
								a0 := r0
								a1 = mem64[ctx + StepAnalyticCtx.p_hspan]
								invoke fm.hypot
								a1 := r0
								a0 = mem64[stack + frame.pu]
								invoke fm.div
								mem64[ctx + StepAnalyticCtx.p_na_exp] = r0

								// Pass 3: verify every lateral tri matches slope normal & linear r(h) profile
								t0 = 0
								mem64[stack + frame.i] = t0
								while t0 <u tc do
									t1 = t0
									t1 <<= 2
									a0 = mem64[mp + abi0.EditMesh.tris_i0]
									a1 = mem32[a0 + t1]
									a0 = mp
									a2 = ctx
									a2 += StepAnalyticCtx.v0
									invoke _step_load_vert
									t1 = mem64[stack + frame.i]
									t1 <<= 2
									a0 = mem64[mp + abi0.EditMesh.tris_i1]
									a1 = mem32[a0 + t1]
									a0 = mp
									a2 = ctx
									a2 += StepAnalyticCtx.v1
									invoke _step_load_vert
									t1 = mem64[stack + frame.i]
									t1 <<= 2
									a0 = mem64[mp + abi0.EditMesh.tris_i2]
									a1 = mem32[a0 + t1]
									a0 = mp
									a2 = ctx
									a2 += StepAnalyticCtx.v2
									invoke _step_load_vert

									a0 = ctx
									a0 += StepAnalyticCtx.v3
									a1 = ctx
									a1 += StepAnalyticCtx.v1
									a2 = ctx
									a2 += StepAnalyticCtx.v0
									invoke fm.vec3_sub
									a0 = ctx
									a0 += StepAnalyticCtx.v4
									a1 = ctx
									a1 += StepAnalyticCtx.v2
									a2 = ctx
									a2 += StepAnalyticCtx.v0
									invoke fm.vec3_sub
									a0 = ctx
									a0 += StepAnalyticCtx.v3
									a1 = ctx
									a1 += StepAnalyticCtx.v4
									a2 = ctx
									a2 += StepAnalyticCtx.v5
									invoke fm.vec3_cross
									a0 = ctx
									a0 += StepAnalyticCtx.v5
									a1 = ctx
									a1 += StepAnalyticCtx.v6
									invoke fm.vec3_norm
									a0 := r0
									movi @a1, F64_STEP_EPS
									invoke fm.cmp_gt
									if r0 ~= 0 then
										a0 = ctx
										a0 += StepAnalyticCtx.v6
										a1 = ctx
										a1 += StepAnalyticCtx.a_dir
										invoke fm.vec3_dot
										mem64[stack + frame.na] = r0
										a0 := r0
										invoke fm.abs
										a0 := r0
										movi @a1, F64_STEP_0999
										invoke fm.cmp_le
										if r0 ~= 0 then
											// Check |na - n_a_exp| < 0.05
											a0 = mem64[stack + frame.na]
											a1 = mem64[ctx + StepAnalyticCtx.p_na_exp]
											invoke fm.sub
											a0 := r0
											invoke fm.abs
											a0 := r0
											movi @a1, F64_STEP_5E2
											invoke fm.cmp_lt
											if r0 == 0 then
												t0 = 0
												mem64[stack + frame.ok] = t0
												break
											end

											// Check all 3 vertices against linear profile r(h)
											t0 = 0
											mem64[stack + frame.k] = t0
											while t0 <u 3 do
												t1 = t0
												a0 = 24
												t1 *= a0
												a0 = ctx
												a0 += StepAnalyticCtx.v0
												a0 += t1
												a1 = ctx
												a1 += StepAnalyticCtx.u_dir
												invoke fm.vec3_dot
												a0 := r0
												a1 = mem64[ctx + StepAnalyticCtx.p_uc]
												invoke fm.sub
												mem64[stack + frame.pu] = r0

												t0 = mem64[stack + frame.k]
												t1 = t0
												a0 = 24
												t1 *= a0
												a0 = ctx
												a0 += StepAnalyticCtx.v0
												a0 += t1
												a1 = ctx
												a1 += StepAnalyticCtx.v_dir
												invoke fm.vec3_dot
												a0 := r0
												a1 = mem64[ctx + StepAnalyticCtx.p_vc]
												invoke fm.sub
												a1 := r0
												a0 = mem64[stack + frame.pu]
												invoke fm.hypot
												mem64[stack + frame.rhop] = r0

												t0 = mem64[stack + frame.k]
												t1 = t0
												a0 = 24
												t1 *= a0
												a0 = ctx
												a0 += StepAnalyticCtx.v0
												a0 += t1
												a1 = ctx
												a1 += StepAnalyticCtx.a_dir
												invoke fm.vec3_dot
												a0 := r0
												a1 = mem64[ctx + StepAnalyticCtx.p_hmin]
												invoke fm.sub
												a0 := r0
												a1 = mem64[ctx + StepAnalyticCtx.p_hspan]
												invoke fm.div
												mem64[stack + frame.hp] = r0

												// r_exp = lerp(r_bot, r_top, t_h)
												a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
												a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
												a2 = mem64[stack + frame.hp]
												invoke fm.lerp
												a1 := r0
												a0 = mem64[stack + frame.rhop]
												invoke fm.sub
												a0 := r0
												invoke fm.abs
												a0 := r0
												a1 = mem64[ctx + StepAnalyticCtx.p_tol]
												invoke fm.cmp_lt
												if r0 == 0 then
													t0 = 0
													mem64[stack + frame.ok] = t0
													break
												end

												t0 = mem64[stack + frame.k]
												t0 += 1
												mem64[stack + frame.k] = t0
											end
											t0 = mem64[stack + frame.ok]
											if t0 == 0 then
												break
											end
										end
									end

									t0 = mem64[stack + frame.i]
									t0 += 1
									mem64[stack + frame.i] = t0
								end

								// Verify every vertex in mesh satisfies rho_p <= r_exp(h) + r_tol
								t0 = mem64[stack + frame.ok]
								if t0 ~= 0 then
									t0 = 0
									mem64[stack + frame.i] = t0
									while t0 <u vc do
										a0 = mp
										a1 = t0
										a2 = ctx
										a2 += StepAnalyticCtx.v0
										invoke _step_load_vert
										a0 = ctx
										a0 += StepAnalyticCtx.v0
										a1 = ctx
										a1 += StepAnalyticCtx.u_dir
										invoke fm.vec3_dot
										a0 := r0
										a1 = mem64[ctx + StepAnalyticCtx.p_uc]
										invoke fm.sub
										mem64[stack + frame.pu] = r0
										a0 = ctx
										a0 += StepAnalyticCtx.v0
										a1 = ctx
										a1 += StepAnalyticCtx.v_dir
										invoke fm.vec3_dot
										a0 := r0
										a1 = mem64[ctx + StepAnalyticCtx.p_vc]
										invoke fm.sub
										a1 := r0
										a0 = mem64[stack + frame.pu]
										invoke fm.hypot
										mem64[stack + frame.rhop] = r0

										a0 = ctx
										a0 += StepAnalyticCtx.v0
										a1 = ctx
										a1 += StepAnalyticCtx.a_dir
										invoke fm.vec3_dot
										a0 := r0
										a1 = mem64[ctx + StepAnalyticCtx.p_hmin]
										invoke fm.sub
										a0 := r0
										a1 = mem64[ctx + StepAnalyticCtx.p_hspan]
										invoke fm.div
										a2 := r0
										a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
										a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
										invoke fm.lerp
										a0 := r0
										a1 = mem64[ctx + StepAnalyticCtx.p_tol]
										invoke fm.add
										a1 := r0
										a0 = mem64[stack + frame.rhop]
										invoke fm.cmp_le
										if r0 == 0 then
											t0 = 0
											mem64[stack + frame.ok] = t0
											break
										end

										t0 = mem64[stack + frame.i]
										t0 += 1
										mem64[stack + frame.i] = t0
									end
								end

								// Classify into Cylinder (1), Frustum (3), Pointed Cone Top (4), Pointed Cone Bot (5)
								t0 = mem64[stack + frame.ok]
								if t0 ~= 0 then
									a0 = mem64[ctx + StepAnalyticCtx.p_rref]
									movi @a1, F64_STEP_1E4
									invoke fm.mul
									mem64[stack + frame.hp] = r0            // r_zero_thr = 1e-4 * R_ref

									a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
									a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
									invoke fm.sub
									a0 := r0
									invoke fm.abs
									a0 := r0
									a1 = mem64[ctx + StepAnalyticCtx.p_tol]
									invoke fm.cmp_le
									if r0 ~= 0 then
										// Solid Cylinder
										t0 = mem64[ctx + StepAnalyticCtx.p_c0]
										t1 = mem64[ctx + StepAnalyticCtx.p_c1]
										if t0 >u 0 then
											if t1 >u 0 then
												a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
												a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
												invoke fm.add
												a0 := r0
												movi @a1, fm.F64_HALF
												invoke fm.mul
												mem64[ctx + StepAnalyticCtx.p_rout] = r0
												t0 = 1
												mem64[ctx + StepAnalyticCtx.p_kind] = t0
											end
										end
									else
										a0 = mem64[ctx + StepAnalyticCtx.p_rtop]
										a1 = mem64[stack + frame.hp]
										invoke fm.cmp_le
										if r0 ~= 0 then
											// Pointed Cone (apex at top): bot_cnt > 0 && top_cnt == 0
											t0 = mem64[ctx + StepAnalyticCtx.p_c1]
											t1 = mem64[ctx + StepAnalyticCtx.p_c0]
											if t0 >u 0 then
												if t1 == 0 then
													t0 = 4
													mem64[ctx + StepAnalyticCtx.p_kind] = t0
												end
											end
										else
											a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
											a1 = mem64[stack + frame.hp]
											invoke fm.cmp_le
											if r0 ~= 0 then
												// Inverted Pointed Cone (apex at bot): top_cnt > 0 && bot_cnt == 0
												t0 = mem64[ctx + StepAnalyticCtx.p_c0]
												t1 = mem64[ctx + StepAnalyticCtx.p_c1]
												if t0 >u 0 then
													if t1 == 0 then
														t0 = 5
														mem64[ctx + StepAnalyticCtx.p_kind] = t0
													end
												end
											else
												// Tapered Frustum: both caps present
												t0 = mem64[ctx + StepAnalyticCtx.p_c0]
												t1 = mem64[ctx + StepAnalyticCtx.p_c1]
												if t0 >u 0 then
													if t1 >u 0 then
														t0 = 3
														mem64[ctx + StepAnalyticCtx.p_kind] = t0
													end
												end
											end
										end
									end
								end
							end
						end

						// If classified (p_kind != 0), emit exact analytic B-Rep and break!
						t0 = mem64[ctx + StepAnalyticCtx.p_kind]
						if t0 ~= 0 then
							// Compute center_base = u_c*U + v_c*V -> ctx.center
							a0 = ctx
							a0 += StepAnalyticCtx.v0
							a1 = ctx
							a1 += StepAnalyticCtx.u_dir
							a2 = mem64[ctx + StepAnalyticCtx.p_uc]
							invoke fm.vec3_scale
							a0 = ctx
							a0 += StepAnalyticCtx.v1
							a1 = ctx
							a1 += StepAnalyticCtx.v_dir
							a2 = mem64[ctx + StepAnalyticCtx.p_vc]
							invoke fm.vec3_scale
							a0 = ctx
							a0 += StepAnalyticCtx.center
							a1 = ctx
							a1 += StepAnalyticCtx.v0
							a2 = ctx
							a2 += StepAnalyticCtx.v1
							invoke fm.vec3_add

							// C_bot -> v6, C_top -> v7
							a0 = ctx
							a0 += StepAnalyticCtx.v0
							a1 = ctx
							a1 += StepAnalyticCtx.a_dir
							a2 = mem64[ctx + StepAnalyticCtx.p_hmin]
							invoke fm.vec3_scale
							a0 = ctx
							a0 += StepAnalyticCtx.v6
							a1 = ctx
							a1 += StepAnalyticCtx.center
							a2 = ctx
							a2 += StepAnalyticCtx.v0
							invoke fm.vec3_add

							a0 = ctx
							a0 += StepAnalyticCtx.v0
							a1 = ctx
							a1 += StepAnalyticCtx.a_dir
							a2 = mem64[ctx + StepAnalyticCtx.p_hmax]
							invoke fm.vec3_scale
							a0 = ctx
							a0 += StepAnalyticCtx.v7
							a1 = ctx
							a1 += StepAnalyticCtx.center
							a2 = ctx
							a2 += StepAnalyticCtx.v0
							invoke fm.vec3_add

							// Common circle spec axis (+A) and ref (+U)
							t0 = mem64[ctx + StepAnalyticCtx.a_dir + 0]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.ax] = t0
							t0 = mem64[ctx + StepAnalyticCtx.a_dir + 8]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.ay] = t0
							t0 = mem64[ctx + StepAnalyticCtx.a_dir + 16]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.az] = t0
							t0 = mem64[ctx + StepAnalyticCtx.u_dir + 0]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rx] = t0
							t0 = mem64[ctx + StepAnalyticCtx.u_dir + 8]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.ry] = t0
							t0 = mem64[ctx + StepAnalyticCtx.u_dir + 16]
							mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rz] = t0

							// Pre-emit -A direction -> ctx.p_c4
							a0 = ctx
							a0 += StepAnalyticCtx.v5
							a1 = ctx
							a1 += StepAnalyticCtx.a_dir
							movi @a2, fm.F64_NEG_ONE
							invoke fm.vec3_scale
							a0 = ctx
							a1 = ctx
							a1 += StepAnalyticCtx.stage_nid
							a2 = ctx
							a2 += StepAnalyticCtx.v5
							invoke _step_emit_dir
							mem64[ctx + StepAnalyticCtx.p_c4] = r0

							t0 = mem64[ctx + StepAnalyticCtx.p_kind]
							if t0 == 1 then
								// ---- Emit Solid Cylinder (4 faces, 6 edges) ----
								t1 = mem64[ctx + StepAnalyticCtx.p_rout]
								mem64[ctx + StepAnalyticCtx.p_rbot] = t1
								mem64[ctx + StepAnalyticCtx.p_rtop] = t1
							end

							t0 = mem64[ctx + StepAnalyticCtx.p_kind]
							if t0 == 1 then
								// Fall into shared Cylinder/Frustum emitter (t0 == 1 or 3)
								t1 = 1
							elseif t0 == 3 then
								t1 = 1
							else
								t1 = 0
							end

							if t1 ~= 0 then
								// Ring 0 (bot)
								t0 = mem64[ctx + StepAnalyticCtx.v6 + 0]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cx] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v6 + 8]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cy] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v6 + 16]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cz] = t0
								t0 = mem64[ctx + StepAnalyticCtx.p_rbot]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = t0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.c_spec
								a3 = ctx
								a3 += StepAnalyticCtx.ring0
								invoke _step_emit_circle_pair

								// Ring 1 (top)
								t0 = mem64[ctx + StepAnalyticCtx.v7 + 0]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cx] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v7 + 8]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cy] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v7 + 16]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cz] = t0
								t0 = mem64[ctx + StepAnalyticCtx.p_rtop]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = t0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.c_spec
								a3 = ctx
								a3 += StepAnalyticCtx.ring1
								invoke _step_emit_circle_pair

								// Lateral surface: CYLINDRICAL_SURFACE or CONICAL_SURFACE
								t0 = mem64[ctx + StepAnalyticCtx.p_kind]
								if t0 == 1 then
									a0 = ctx
									a1 = ctx
									a1 += StepAnalyticCtx.stage_nid
									a2 = STEP_SURF_CYL
									a3 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ax_id]
									a4 = mem64[ctx + StepAnalyticCtx.p_rout]
									a5 = 0
									invoke _step_emit_surf
									mem64[ctx + StepAnalyticCtx.p_surf] = r0
								else
									// Frustum CONICAL_SURFACE placed at smaller radius end
									a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
									a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
									invoke fm.cmp_gt
									if r0 ~= 0 then
										// r_bot > r_top: apex side at C_top, axis = -A
										a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
										a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
										invoke fm.sub
										a0 := r0
										a1 = mem64[ctx + StepAnalyticCtx.p_hspan]
										invoke fm.atan2
										mem64[ctx + StepAnalyticCtx.p_s0] = r0

										a0 = ctx
										a1 = ctx
										a1 += StepAnalyticCtx.stage_nid
										a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.cp_c]
										a3 = mem64[ctx + StepAnalyticCtx.p_c4]
										a4 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.xdir_id]
										invoke _step_emit_ax2
										a3 := r0
										a0 = ctx
										a1 = ctx
										a1 += StepAnalyticCtx.stage_nid
										a2 = STEP_SURF_CONE
										a4 = mem64[ctx + StepAnalyticCtx.p_rtop]
										a5 = mem64[ctx + StepAnalyticCtx.p_s0]
										invoke _step_emit_surf
										mem64[ctx + StepAnalyticCtx.p_surf] = r0
									else
										// r_top > r_bot: smaller end at C_bot, axis = +A (ring0.ax_id)
										a0 = mem64[ctx + StepAnalyticCtx.p_rtop]
										a1 = mem64[ctx + StepAnalyticCtx.p_rbot]
										invoke fm.sub
										a0 := r0
										a1 = mem64[ctx + StepAnalyticCtx.p_hspan]
										invoke fm.atan2
										a5 := r0
										a0 = ctx
										a1 = ctx
										a1 += StepAnalyticCtx.stage_nid
										a2 = STEP_SURF_CONE
										a3 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ax_id]
										a4 = mem64[ctx + StepAnalyticCtx.p_rbot]
										invoke _step_emit_surf
										mem64[ctx + StepAnalyticCtx.p_surf] = r0
									end
								end

								// 2 axial/slant seams: ring0.pos -> ring1.pos, ring0.neg -> ring1.neg
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.ring1 + StepCircleOut.p_pos
								a2 = ctx
								a2 += StepAnalyticCtx.ring0 + StepCircleOut.p_pos
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v3
								invoke fm.vec3_norm
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.cp_pos]
								a3 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.vp_pos]
								a4 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.vp_pos]
								a5 = ctx
								a5 += StepAnalyticCtx.v3
								invoke _step_emit_line_ec
								mem64[ctx + StepAnalyticCtx.p_seam0] = r0

								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.ring1 + StepCircleOut.p_neg
								a2 = ctx
								a2 += StepAnalyticCtx.ring0 + StepCircleOut.p_neg
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v3
								invoke fm.vec3_norm
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.cp_neg]
								a3 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.vp_neg]
								a4 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.vp_neg]
								a5 = ctx
								a5 += StepAnalyticCtx.v3
								invoke _step_emit_line_ec
								mem64[ctx + StepAnalyticCtx.p_seam1] = r0

								// Top cap PLANE (+A)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = STEP_SURF_PLANE
								a3 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ax_id]
								a4 = 0
								a5 = 0
								invoke _step_emit_surf
								mem64[ctx + StepAnalyticCtx.p_surf2] = r0

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec2]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 2
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf2]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 0] = r0:32

								// Bottom cap PLANE (-A)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.cp_c]
								a3 = mem64[ctx + StepAnalyticCtx.p_c4]
								a4 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.xdir_id]
								invoke _step_emit_ax2
								a3 := r0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = STEP_SURF_PLANE
								a4 = 0
								a5 = 0
								invoke _step_emit_surf
								mem64[ctx + StepAnalyticCtx.p_surf2] = r0

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec2]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 2
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf2]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 4] = r0:32

								// Lateral half 1: ec_bot1(.T.), seam1(.T.), ec_top1(.F.), seam0(.F.)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 8] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam0]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 12] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 4
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 8] = r0:32

								// Lateral half 2: ec_bot2(.T.), seam0(.T.), ec_top2(.F.), seam1(.F.)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec2]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam0]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec2]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 8] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 12] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 4
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 12] = r0:32

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.af_ids
								a3 = 4
								a4 = mem64[ctx + StepAnalyticCtx.part_idx]
								invoke _step_emit_shell_msb
								msb = r0
							elseif t0 == 2 then
								// ---- Emit Hollow Pipe (6 faces, 12 edges, 2 annular caps with FACE_BOUND) ----
								// ring0 = outer bot, ring1 = outer top, ring2 = inner bot, ring3 = inner top
								t0 = mem64[ctx + StepAnalyticCtx.v6 + 0]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cx] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v6 + 8]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cy] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v6 + 16]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cz] = t0
								t0 = mem64[ctx + StepAnalyticCtx.p_rout]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = t0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.c_spec
								a3 = ctx
								a3 += StepAnalyticCtx.ring0
								invoke _step_emit_circle_pair

								t0 = mem64[ctx + StepAnalyticCtx.v7 + 0]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cx] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v7 + 8]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cy] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v7 + 16]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cz] = t0
								t0 = mem64[ctx + StepAnalyticCtx.p_rout]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = t0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.c_spec
								a3 = ctx
								a3 += StepAnalyticCtx.ring1
								invoke _step_emit_circle_pair

								t0 = mem64[ctx + StepAnalyticCtx.v6 + 0]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cx] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v6 + 8]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cy] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v6 + 16]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cz] = t0
								t0 = mem64[ctx + StepAnalyticCtx.p_rin]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = t0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.c_spec
								a3 = ctx
								a3 += StepAnalyticCtx.ring2
								invoke _step_emit_circle_pair

								t0 = mem64[ctx + StepAnalyticCtx.v7 + 0]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cx] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v7 + 8]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cy] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v7 + 16]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cz] = t0
								t0 = mem64[ctx + StepAnalyticCtx.p_rin]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = t0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.c_spec
								a3 = ctx
								a3 += StepAnalyticCtx.ring3
								invoke _step_emit_circle_pair

								// Outer & Inner CYLINDRICAL_SURFACEs
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = STEP_SURF_CYL
								a3 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ax_id]
								a4 = mem64[ctx + StepAnalyticCtx.p_rout]
								a5 = 0
								invoke _step_emit_surf
								mem64[ctx + StepAnalyticCtx.p_surf] = r0

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = STEP_SURF_CYL
								a3 = mem32[ctx + StepAnalyticCtx.ring2 + StepCircleOut.ax_id]
								a4 = mem64[ctx + StepAnalyticCtx.p_rin]
								a5 = 0
								invoke _step_emit_surf
								mem64[ctx + StepAnalyticCtx.p_surf2] = r0

								// 4 axial seams along +A
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.cp_pos]
								a3 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.vp_pos]
								a4 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.vp_pos]
								a5 = ctx
								a5 += StepAnalyticCtx.a_dir
								invoke _step_emit_line_ec
								mem64[ctx + StepAnalyticCtx.p_seam0] = r0

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.cp_neg]
								a3 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.vp_neg]
								a4 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.vp_neg]
								a5 = ctx
								a5 += StepAnalyticCtx.a_dir
								invoke _step_emit_line_ec
								mem64[ctx + StepAnalyticCtx.p_seam1] = r0

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring2 + StepCircleOut.cp_pos]
								a3 = mem32[ctx + StepAnalyticCtx.ring2 + StepCircleOut.vp_pos]
								a4 = mem32[ctx + StepAnalyticCtx.ring3 + StepCircleOut.vp_pos]
								a5 = ctx
								a5 += StepAnalyticCtx.a_dir
								invoke _step_emit_line_ec
								mem64[ctx + StepAnalyticCtx.p_seam2] = r0

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring2 + StepCircleOut.cp_neg]
								a3 = mem32[ctx + StepAnalyticCtx.ring2 + StepCircleOut.vp_neg]
								a4 = mem32[ctx + StepAnalyticCtx.ring3 + StepCircleOut.vp_neg]
								a5 = ctx
								a5 += StepAnalyticCtx.a_dir
								invoke _step_emit_line_ec
								mem64[ctx + StepAnalyticCtx.p_seam3] = r0

								// Top annular cap PLANE (+A): FOB outer (+u), FB inner (-u)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = STEP_SURF_PLANE
								a3 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ax_id]
								a4 = 0
								a5 = 0
								invoke _step_emit_surf
								mem64[ctx + StepAnalyticCtx.p_s0] = r0

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec2]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 2
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring3 + StepCircleOut.ec2]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring3 + StepCircleOut.ec1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 2
								a4 = 0
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 4] = r0:32

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 2
								a4 = mem64[ctx + StepAnalyticCtx.p_s0]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 0] = r0:32

								// Bottom annular cap PLANE (-A): FOB outer (-u), FB inner (+u)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.cp_c]
								a3 = mem64[ctx + StepAnalyticCtx.p_c4]
								a4 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.xdir_id]
								invoke _step_emit_ax2
								a3 := r0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = STEP_SURF_PLANE
								a4 = 0
								a5 = 0
								invoke _step_emit_surf
								mem64[ctx + StepAnalyticCtx.p_s0] = r0

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec2]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 2
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring2 + StepCircleOut.ec1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring2 + StepCircleOut.ec2]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 2
								a4 = 0
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 4] = r0:32

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 2
								a4 = mem64[ctx + StepAnalyticCtx.p_s0]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 4] = r0:32

								// Outer half 1 (.T.): ring0.ec1(.T.), seam1(.T.), ring1.ec1(.F.), seam0(.F.)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 8] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam0]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 12] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 4
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 8] = r0:32

								// Outer half 2 (.T.): ring0.ec2(.T.), seam0(.T.), ring1.ec2(.F.), seam1(.F.)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec2]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam0]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec2]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 8] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 12] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 4
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 12] = r0:32

								// Inner half 1 (reversed .F.): seam2(.T.), ring3.ec1(.T.), seam3(.F.), ring2.ec1(.F.)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam2]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring3 + StepCircleOut.ec1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam3]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 8] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring2 + StepCircleOut.ec1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 12] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 4
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf2]
								a5 = 0
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 16] = r0:32

								// Inner half 2 (reversed .F.): seam3(.T.), ring3.ec2(.T.), seam2(.F.), ring2.ec2(.F.)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam3]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring3 + StepCircleOut.ec2]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam2]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 8] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring2 + StepCircleOut.ec2]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 12] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 4
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf2]
								a5 = 0
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 20] = r0:32

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.af_ids
								a3 = 6
								a4 = mem64[ctx + StepAnalyticCtx.part_idx]
								invoke _step_emit_shell_msb
								msb = r0
							elseif t0 == 4 then
								// ---- Emit Pointed Cone, apex at top C_top (3 faces, 4 edges) ----
								t0 = mem64[ctx + StepAnalyticCtx.v6 + 0]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cx] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v6 + 8]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cy] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v6 + 16]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cz] = t0
								t0 = mem64[ctx + StepAnalyticCtx.p_rbot]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = t0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.c_spec
								a3 = ctx
								a3 += StepAnalyticCtx.ring0
								invoke _step_emit_circle_pair

								// Apex CP & VP at C_top (v7)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.v7
								invoke _step_emit_cp
								mem64[ctx + StepAnalyticCtx.p_s0] = r0      // cp_apex
								a2 := r0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								invoke _step_emit_vp
								mem64[ctx + StepAnalyticCtx.p_s1] = r0      // vp_apex

								// CONICAL_SURFACE at apex pointing -A, radius=0.0, semi_angle=atan2(r_bot, H)
								a0 = mem64[ctx + StepAnalyticCtx.p_rbot]
								a1 = mem64[ctx + StepAnalyticCtx.p_hspan]
								invoke fm.atan2
								mem64[ctx + StepAnalyticCtx.p_s2] = r0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_s0]
								a3 = mem64[ctx + StepAnalyticCtx.p_c4]
								a4 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.xdir_id]
								invoke _step_emit_ax2
								a3 := r0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = STEP_SURF_CONE
								a4 = 0
								a5 = mem64[ctx + StepAnalyticCtx.p_s2]
								invoke _step_emit_surf
								mem64[ctx + StepAnalyticCtx.p_surf] = r0

								// Slant seams: ring0.pos -> apex, ring0.neg -> apex
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v7
								a2 = ctx
								a2 += StepAnalyticCtx.ring0 + StepCircleOut.p_pos
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v3
								invoke fm.vec3_norm
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.cp_pos]
								a3 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.vp_pos]
								a4 = mem64[ctx + StepAnalyticCtx.p_s1]
								a5 = ctx
								a5 += StepAnalyticCtx.v3
								invoke _step_emit_line_ec
								mem64[ctx + StepAnalyticCtx.p_seam0] = r0

								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v7
								a2 = ctx
								a2 += StepAnalyticCtx.ring0 + StepCircleOut.p_neg
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v3
								invoke fm.vec3_norm
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.cp_neg]
								a3 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.vp_neg]
								a4 = mem64[ctx + StepAnalyticCtx.p_s1]
								a5 = ctx
								a5 += StepAnalyticCtx.v3
								invoke _step_emit_line_ec
								mem64[ctx + StepAnalyticCtx.p_seam1] = r0

								// Base cap PLANE (-A)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.cp_c]
								a3 = mem64[ctx + StepAnalyticCtx.p_c4]
								a4 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.xdir_id]
								invoke _step_emit_ax2
								a3 := r0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = STEP_SURF_PLANE
								a4 = 0
								a5 = 0
								invoke _step_emit_surf
								mem64[ctx + StepAnalyticCtx.p_surf2] = r0

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec2]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 2
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf2]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 0] = r0:32

								// Cone half 1: ring0.ec1(.T.), seam1(.T.), seam0(.F.)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam0]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 8] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 3
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 4] = r0:32

								// Cone half 2: ring0.ec2(.T.), seam0(.T.), seam1(.F.)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring0 + StepCircleOut.ec2]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam0]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 8] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 3
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 8] = r0:32

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.af_ids
								a3 = 3
								a4 = mem64[ctx + StepAnalyticCtx.part_idx]
								invoke _step_emit_shell_msb
								msb = r0
							else
								// ---- Emit Inverted Pointed Cone, apex at bot C_bot (3 faces, 4 edges) ----
								t0 = mem64[ctx + StepAnalyticCtx.v7 + 0]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cx] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v7 + 8]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cy] = t0
								t0 = mem64[ctx + StepAnalyticCtx.v7 + 16]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.cz] = t0
								t0 = mem64[ctx + StepAnalyticCtx.p_rtop]
								mem64[ctx + StepAnalyticCtx.c_spec + StepCircleSpec.rad] = t0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.c_spec
								a3 = ctx
								a3 += StepAnalyticCtx.ring1
								invoke _step_emit_circle_pair

								// Apex CP & VP at C_bot (v6)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.v6
								invoke _step_emit_cp
								mem64[ctx + StepAnalyticCtx.p_s0] = r0
								a2 := r0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								invoke _step_emit_vp
								mem64[ctx + StepAnalyticCtx.p_s1] = r0

								// CONICAL_SURFACE at apex pointing +A, radius=0.0, semi_angle=atan2(r_top, H)
								a0 = mem64[ctx + StepAnalyticCtx.p_rtop]
								a1 = mem64[ctx + StepAnalyticCtx.p_hspan]
								invoke fm.atan2
								mem64[ctx + StepAnalyticCtx.p_s2] = r0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_s0]
								a3 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.zdir_id]
								a4 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.xdir_id]
								invoke _step_emit_ax2
								a3 := r0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = STEP_SURF_CONE
								a4 = 0
								a5 = mem64[ctx + StepAnalyticCtx.p_s2]
								invoke _step_emit_surf
								mem64[ctx + StepAnalyticCtx.p_surf] = r0

								// Slant seams: apex -> ring1.pos, apex -> ring1.neg
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.ring1 + StepCircleOut.p_pos
								a2 = ctx
								a2 += StepAnalyticCtx.v6
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v3
								invoke fm.vec3_norm
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_s0]
								a3 = mem64[ctx + StepAnalyticCtx.p_s1]
								a4 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.vp_pos]
								a5 = ctx
								a5 += StepAnalyticCtx.v3
								invoke _step_emit_line_ec
								mem64[ctx + StepAnalyticCtx.p_seam0] = r0

								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.ring1 + StepCircleOut.p_neg
								a2 = ctx
								a2 += StepAnalyticCtx.v6
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v3
								invoke fm.vec3_norm
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_s0]
								a3 = mem64[ctx + StepAnalyticCtx.p_s1]
								a4 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.vp_neg]
								a5 = ctx
								a5 += StepAnalyticCtx.v3
								invoke _step_emit_line_ec
								mem64[ctx + StepAnalyticCtx.p_seam1] = r0

								// Top cap PLANE (+A)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = STEP_SURF_PLANE
								a3 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ax_id]
								a4 = 0
								a5 = 0
								invoke _step_emit_surf
								mem64[ctx + StepAnalyticCtx.p_surf2] = r0

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec2]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 2
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf2]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 0] = r0:32

								// Cone half 1: seam1(.T.), ring1.ec1(.F.), seam0(.F.)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam1]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam0]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 8] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 3
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 4] = r0:32

								// Cone half 2: seam0(.T.), ring1.ec2(.F.), seam1(.F.)
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam0]
								a3 = 1
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem32[ctx + StepAnalyticCtx.ring1 + StepCircleOut.ec2]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 4] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = mem64[ctx + StepAnalyticCtx.p_seam1]
								a3 = 0
								invoke _step_emit_oe
								mem32[ctx + StepAnalyticCtx.oe_ids + 8] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.oe_ids
								a3 = 3
								a4 = 1
								invoke _step_emit_loop_bound
								mem32[ctx + StepAnalyticCtx.fb_ids + 0] = r0:32
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.fb_ids
								a3 = 1
								a4 = mem64[ctx + StepAnalyticCtx.p_surf]
								a5 = 1
								invoke _step_emit_adv_face
								mem32[ctx + StepAnalyticCtx.af_ids + 8] = r0:32

								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a2 = ctx
								a2 += StepAnalyticCtx.af_ids
								a3 = 3
								a4 = mem64[ctx + StepAnalyticCtx.part_idx]
								invoke _step_emit_shell_msb
								msb = r0
							end
							break
						end

						t0 = mem64[stack + frame.ax_i]
						t0 += 1
						mem64[stack + frame.ax_i] = t0
					end
				end
			end

			r0 = msb
		end
		ret
	end

// _step_poly_he_lookup(arg0=*StepHalfEdgeSlot tbl, arg1=mask, arg2=u_vi, arg3=v_vi) -> ret0=tri_idx+1 (0 if absent)
align 4
_step_poly_he_lookup:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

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
		a4 += 1
		a2 = 0
		repeat
			t1 = t0
			t1 <<= 4
			t1 += a0
			a2 = mem32[t1 + StepHalfEdgeSlot.u_plus1]
			if a2 == 0 then
				a2 = 0
				break
			end
			if a2 == a4 then
				a2 = mem32[t1 + StepHalfEdgeSlot.v_vi]
				if a2 == a3 then
					a2 = mem32[t1 + StepHalfEdgeSlot.tri_idx]
					a2 += 1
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

// _step_poly_ensure_vert(arg0=*StepAnalyticCtx ctx, arg1=canon_vi) -> ret0=vp_id
align 4
_step_poly_ensure_vert:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let ctx @ abi.s0, cvi @ abi.s1, vpid @ abi.s2
			ctx = a0
			cvi = a1
			t0 = cvi
			t0 <<= 2
			t1 = mem64[ctx + StepAnalyticCtx.ps_vp]
			vpid = mem32[t1 + t0]
			if vpid == 0 then
				t1 = mem64[ctx + StepAnalyticCtx.ps_rep]
				a1 = mem32[t1 + t0]
				a0 = mem64[ctx + StepAnalyticCtx.mp]
				a2 = ctx
				a2 += StepAnalyticCtx.v0
				invoke _step_load_vert

				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				a2 = ctx
				a2 += StepAnalyticCtx.v0
				invoke _step_emit_cp
				t0 = cvi
				t0 <<= 2
				t1 = mem64[ctx + StepAnalyticCtx.ps_cp]
				mem32[t1 + t0] = r0:32

				a2 := r0
				a0 = ctx
				a1 = ctx
				a1 += StepAnalyticCtx.stage_nid
				invoke _step_emit_vp
				vpid = r0
				t0 = cvi
				t0 <<= 2
				t1 = mem64[ctx + StepAnalyticCtx.ps_vp]
				mem32[t1 + t0] = vpid:32
			end
			r0 = vpid
		end
		ret
	end

// _step_poly_edge_get(arg0=*StepAnalyticCtx ctx, arg1=lo_vi, arg2=hi_vi, arg3=sense_bool) -> ret0=ec_id (0 on err)
align 4
_step_poly_edge_get:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(ec: u64, slot: u64, vp0: u64, vp1: u64), align 16
			let ctx @ abi.s0, lo @ abi.s1, hi @ abi.s2, sense @ abi.s3, cur @ abi.s4
			ctx = a0
			lo = a1
			hi = a2
			sense = a3
			t0 = 0
			mem64[stack + frame.ec] = t0

			// Hash (lo, hi)
			cur = lo
			movi @t0, STEP_HASH_K0
			cur *= t0
			t0 = hi
			movi @t1, STEP_HASH_K1
			t0 *= t1
			cur ^= t0
			t0 = cur
			t0 >>= 33
			cur ^= t0
			t0 = mem64[ctx + StepAnalyticCtx.ps_bemask]
			cur &= t0

			repeat
				t0 = cur
				t0 <<= 4
				t1 = mem64[ctx + StepAnalyticCtx.ps_beht]
				t0 += t1
				mem64[stack + frame.slot] = t0
				t1 = mem32[t0 + StepEdgeSlot.lo_plus1]
				if t1 == 0 then
					// New undirected boundary edge: ensure vertices, compute unit dir, emit LINE + EDGE_CURVE
					a0 = ctx
					a1 = lo
					invoke _step_poly_ensure_vert
					mem64[stack + frame.vp0] = r0
					a0 = ctx
					a1 = hi
					invoke _step_poly_ensure_vert
					mem64[stack + frame.vp1] = r0

					t0 = lo
					t0 <<= 2
					t1 = mem64[ctx + StepAnalyticCtx.ps_rep]
					a1 = mem32[t1 + t0]
					a0 = mem64[ctx + StepAnalyticCtx.mp]
					a2 = ctx
					a2 += StepAnalyticCtx.v0
					invoke _step_load_vert

					t0 = hi
					t0 <<= 2
					t1 = mem64[ctx + StepAnalyticCtx.ps_rep]
					a1 = mem32[t1 + t0]
					a0 = mem64[ctx + StepAnalyticCtx.mp]
					a2 = ctx
					a2 += StepAnalyticCtx.v1
					invoke _step_load_vert

					a0 = ctx
					a0 += StepAnalyticCtx.v2
					a1 = ctx
					a1 += StepAnalyticCtx.v1
					a2 = ctx
					a2 += StepAnalyticCtx.v0
					invoke fm.vec3_sub
					a0 = ctx
					a0 += StepAnalyticCtx.v2
					a1 = ctx
					a1 += StepAnalyticCtx.v3
					invoke fm.vec3_norm
					a0 := r0
					movi @a1, F64_STEP_EPS
					invoke fm.cmp_gt
					if r0 ~= 0 then
						t0 = lo
						t0 <<= 2
						t1 = mem64[ctx + StepAnalyticCtx.ps_cp]
						a2 = mem32[t1 + t0]
						a0 = ctx
						a1 = ctx
						a1 += StepAnalyticCtx.stage_nid
						a3 = mem64[stack + frame.vp0]
						a4 = mem64[stack + frame.vp1]
						a5 = ctx
						a5 += StepAnalyticCtx.v3
						invoke _step_emit_line_ec
						mem64[stack + frame.ec] = r0

						t0 = mem64[stack + frame.slot]
						t1 = lo
						t1 += 1
						mem32[t0 + StepEdgeSlot.lo_plus1] = t1:32
						mem32[t0 + StepEdgeSlot.hi_vi] = hi:32
						mem32[t0 + StepEdgeSlot.ec_id] = r0:32
						if sense ~= 0 then
							t1 = 1
						else
							movi @t1, 0x00010000
						end
						mem32[t0 + StepEdgeSlot.use_flags] = t1:32
					end
					break
				end

				a0 = lo
				a0 += 1
				if t1 == a0 then
					t1 = mem32[t0 + StepEdgeSlot.hi_vi]
					if t1 == hi then
						t1 = mem32[t0 + StepEdgeSlot.ec_id]
						mem64[stack + frame.ec] = t1
						t1 = mem32[t0 + StepEdgeSlot.use_flags]
						if sense ~= 0 then
							t1 += 1
						else
							movi @a0, 0x00010000
							t1 += a0
						end
						mem32[t0 + StepEdgeSlot.use_flags] = t1:32
						break
					end
				end

				cur += 1
				t0 = mem64[ctx + StepAnalyticCtx.ps_bemask]
				cur &= t0
			until cur ~= cur

			r0 = mem64[stack + frame.ec]
		end
		ret
	end

// _step_try_polyhedron(arg0=*StepAnalyticCtx ctx) -> ret0=msb_id (0 on abort/fallback)
// Merges connected coplanar triangles into exact PLANE ADVANCED_FACEs with FACE_OUTER_BOUND + inner FACE_BOUND holes.
// Strictly verifies every emitted boundary EDGE_CURVE is referenced 1x .T. and 1x .F.; aborts cleanly otherwise.
align 4
_step_try_polyhedron:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(i: u64, j: u64, k: u64, ok: u64, msb: u64, cv0: u64, cv1: u64, cv2: u64, bfs_r: u64, bfs_w: u64, bhe_cnt: u64, lcnt: u64, tot_ch: u64, outer_l: u64, max_a: u64, area_eps: u64), align 16
			let ctx @ abi.s0, mp @ abi.s1, vc @ abi.s2, tc @ abi.s3, cur @ abi.s4
			ctx = a0
			mp = mem64[ctx + StepAnalyticCtx.mp]
			vc = mem64[ctx + StepAnalyticCtx.vc]
			tc = mem64[ctx + StepAnalyticCtx.tc]
			t0 = 0
			mem64[stack + frame.msb] = t0
			t0 = 1
			mem64[stack + frame.ok] = t0

			// Compute hash table capacities and allocate single page-aligned polyhedron slab
			a0 = vc
			a0 <<= 1
			invoke _step_next_pow2
			mem64[ctx + StepAnalyticCtx.p_c0] = r0          // vht_cap
			t0 = r0
			t0 -= 1
			mem64[ctx + StepAnalyticCtx.ps_vmask] = t0

			a0 = tc
			t1 = 6
			a0 *= t1
			invoke _step_next_pow2
			mem64[ctx + StepAnalyticCtx.p_c1] = r0          // heht_cap == beht_cap
			mem64[ctx + StepAnalyticCtx.ps_becap] = r0
			t0 = r0
			t0 -= 1
			mem64[ctx + StepAnalyticCtx.ps_hemask] = t0
			mem64[ctx + StepAnalyticCtx.ps_bemask] = t0

			// Total slab bytes:
			// vht(vht_cap*8) + heht(cap*16) + beht(cap*16) + vc*20 + tc*144 + 64
			t0 = mem64[ctx + StepAnalyticCtx.p_c0]
			t0 <<= 3
			t1 = mem64[ctx + StepAnalyticCtx.p_c1]
			t1 <<= 5                                        // 2 * cap * 16
			t0 += t1
			t1 = vc
			a0 = 20
			t1 *= a0
			t0 += t1
			t1 = tc
			a0 = 144                                        // generous per-tri arrays + alignment
			t1 *= a0
			t0 += t1
			movi @t1, 4159
			t0 += t1
			movi @t1, 0xFFFFFFFFFFFFF000
			t0 &= t1
			mem64[ctx + StepAnalyticCtx.ps_slabsz] = t0

			a0 = t0
			invoke vm.alloc_rw
			if r0 ~= 0 then
				mem64[ctx + StepAnalyticCtx.ps_slab] = r0
				cur = r0
				mem64[ctx + StepAnalyticCtx.ps_vht] = cur
				t0 = mem64[ctx + StepAnalyticCtx.p_c0]
				t0 <<= 3
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_heht] = cur
				t0 = mem64[ctx + StepAnalyticCtx.p_c1]
				t0 <<= 4
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_beht] = cur
				cur += t0

				// 5 per-vertex u32 arrays (vmap, rep, cp, vp, vout)
				t0 = vc
				t0 <<= 2
				mem64[ctx + StepAnalyticCtx.ps_vmap] = cur
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_rep] = cur
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_cp] = cur
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_vp] = cur
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_vout] = cur
				cur += t0
				// Align cur to 8
				cur += 7
				movi @t1, 0xFFFFFFFFFFFFFFF8
				cur &= t1

				// Per-triangle & per-region arrays
				mem64[ctx + StepAnalyticCtx.ps_trin] = cur      // tc * 32 (8-byte aligned)
				t0 = tc
				t0 <<= 5
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_larea] = cur     // tc * 8
				t0 = tc
				t0 <<= 3
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_triv] = cur      // tc * 12
				t0 = tc
				t1 = 12
				t0 *= t1
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_bheu] = cur      // 3 * tc * 4 = tc * 12
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_bhev] = cur      // tc * 12
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_chain] = cur     // tc * 12
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_oebuf] = cur     // tc * 12
				cur += t0
				t0 = tc
				t0 <<= 2
				mem64[ctx + StepAnalyticCtx.ps_regid] = cur     // tc * 4
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_bfs] = cur       // tc * 4
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_rstart] = cur    // tc * 4
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_rcnt] = cur      // tc * 4
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_rseed] = cur     // tc * 4
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_af] = cur        // tc * 4
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_lstart] = cur    // tc * 4
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_llen] = cur      // tc * 4
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_fbbuf] = cur     // tc * 4
				cur += t0
				mem64[ctx + StepAnalyticCtx.ps_bused] = cur     // 3 * tc bytes

				// Initialize vout[0..vc-1] = 0xFFFFFFFF and regid[0..tc-1] = 0xFFFFFFFF
				t0 = 0
				movi @a1, 0xFFFFFFFF
				a0 = mem64[ctx + StepAnalyticCtx.ps_vout]
				while t0 <u vc do
					t1 = t0
					t1 <<= 2
					mem32[a0 + t1] = a1:32
					t0 += 1
				end
				t0 = 0
				a0 = mem64[ctx + StepAnalyticCtx.ps_regid]
				while t0 <u tc do
					t1 = t0
					t1 <<= 2
					mem32[a0 + t1] = a1:32
					t0 += 1
				end

				// ---- Step D1: Deduplicate vertices into canonical indices ----
				t0 = 0
				mem64[ctx + StepAnalyticCtx.ps_uniq_v] = t0
				mem64[stack + frame.i] = t0
				while t0 <u vc do
					t1 = t0
					t1 <<= 3
					a0 = mem64[mp + abi0.EditMesh.verts_x]
					a0 = mem64[a0 + t1]
					invoke fm.canon_zero
					mem64[ctx + StepAnalyticCtx.v0 + 0] = r0

					t1 = mem64[stack + frame.i]
					t1 <<= 3
					a0 = mem64[mp + abi0.EditMesh.verts_y]
					a0 = mem64[a0 + t1]
					invoke fm.canon_zero
					mem64[ctx + StepAnalyticCtx.v0 + 8] = r0

					t1 = mem64[stack + frame.i]
					t1 <<= 3
					a0 = mem64[mp + abi0.EditMesh.verts_z]
					a0 = mem64[a0 + t1]
					invoke fm.canon_zero
					mem64[ctx + StepAnalyticCtx.v0 + 16] = r0

					cur = mem64[ctx + StepAnalyticCtx.v0 + 0]
					movi @t0, STEP_HASH_K0
					cur *= t0
					t0 = mem64[ctx + StepAnalyticCtx.v0 + 8]
					movi @t1, STEP_HASH_K1
					t0 *= t1
					cur ^= t0
					t0 = mem64[ctx + StepAnalyticCtx.v0 + 16]
					movi @t1, STEP_HASH_K2
					t0 *= t1
					cur ^= t0
					t0 = cur
					t0 >>= 33
					cur ^= t0
					t0 = mem64[ctx + StepAnalyticCtx.ps_vmask]
					cur &= t0

					repeat
						t0 = cur
						t0 <<= 3
						t1 = mem64[ctx + StepAnalyticCtx.ps_vht]
						t0 += t1
						mem64[stack + frame.j] = t0
						t1 = mem32[t0 + StepVertSlot.orig_plus1]
						if t1 == 0 then
							t1 = mem64[ctx + StepAnalyticCtx.ps_uniq_v]
							a0 = mem64[stack + frame.i]
							a1 = a0
							a1 += 1
							mem32[t0 + StepVertSlot.orig_plus1] = a1:32
							mem32[t0 + StepVertSlot.canon_vi] = t1:32

							a0 <<= 2
							a1 = mem64[ctx + StepAnalyticCtx.ps_vmap]
							mem32[a1 + a0] = t1:32

							a0 = t1
							a0 <<= 2
							a1 = mem64[ctx + StepAnalyticCtx.ps_rep]
							t0 = mem64[stack + frame.i]
							mem32[a1 + a0] = t0:32

							t1 += 1
							mem64[ctx + StepAnalyticCtx.ps_uniq_v] = t1
							break
						end

						t1 -= 1
						t1 <<= 3
						mem64[stack + frame.k] = t1
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						a0 = mem64[a0 + t1]
						invoke fm.canon_zero
						t0 = mem64[ctx + StepAnalyticCtx.v0 + 0]
						if r0 == t0 then
							t1 = mem64[stack + frame.k]
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a0 = mem64[a0 + t1]
							invoke fm.canon_zero
							t0 = mem64[ctx + StepAnalyticCtx.v0 + 8]
							if r0 == t0 then
								t1 = mem64[stack + frame.k]
								a0 = mem64[mp + abi0.EditMesh.verts_z]
								a0 = mem64[a0 + t1]
								invoke fm.canon_zero
								t0 = mem64[ctx + StepAnalyticCtx.v0 + 16]
								if r0 == t0 then
									t0 = mem64[stack + frame.j]
									t1 = mem32[t0 + StepVertSlot.canon_vi]
									a0 = mem64[stack + frame.i]
									a0 <<= 2
									a1 = mem64[ctx + StepAnalyticCtx.ps_vmap]
									mem32[a1 + a0] = t1:32
									break
								end
							end
						end

						cur += 1
						t0 = mem64[ctx + StepAnalyticCtx.ps_vmask]
						cur &= t0
					until cur ~= cur

					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
				end

				// ---- Step D2: Collect valid triangles & populate directed half-edge hash table ----
				t0 = 0
				mem64[ctx + StepAnalyticCtx.ps_vtc] = t0
				mem64[stack + frame.i] = t0
				while t0 <u tc do
					t1 = t0
					t1 <<= 2
					a2 = mem64[ctx + StepAnalyticCtx.ps_vmap]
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
								// Load P0, P1, P2 from rep
								t0 = a0
								t0 <<= 2
								t1 = mem64[ctx + StepAnalyticCtx.ps_rep]
								a1 = mem32[t1 + t0]
								a0 = mp
								a2 = ctx
								a2 += StepAnalyticCtx.v0
								invoke _step_load_vert

								t0 = mem64[stack + frame.cv1]
								t0 <<= 2
								t1 = mem64[ctx + StepAnalyticCtx.ps_rep]
								a1 = mem32[t1 + t0]
								a0 = mp
								a2 = ctx
								a2 += StepAnalyticCtx.v1
								invoke _step_load_vert

								t0 = mem64[stack + frame.cv2]
								t0 <<= 2
								t1 = mem64[ctx + StepAnalyticCtx.ps_rep]
								a1 = mem32[t1 + t0]
								a0 = mp
								a2 = ctx
								a2 += StepAnalyticCtx.v2
								invoke _step_load_vert

								a0 = ctx
								a0 += StepAnalyticCtx.v3
								a1 = ctx
								a1 += StepAnalyticCtx.v1
								a2 = ctx
								a2 += StepAnalyticCtx.v0
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v4
								a1 = ctx
								a1 += StepAnalyticCtx.v2
								a2 = ctx
								a2 += StepAnalyticCtx.v0
								invoke fm.vec3_sub
								a0 = ctx
								a0 += StepAnalyticCtx.v3
								a1 = ctx
								a1 += StepAnalyticCtx.v4
								a2 = ctx
								a2 += StepAnalyticCtx.v5
								invoke fm.vec3_cross
								a0 = ctx
								a0 += StepAnalyticCtx.v5
								a1 = ctx
								a1 += StepAnalyticCtx.v6
								invoke fm.vec3_norm
								a0 := r0
								movi @a1, F64_STEP_EPS
								invoke fm.cmp_gt
								if r0 ~= 0 then
									// Store tri_v[vtc] and tri_n[vtc] = (nx, ny, nz, dot(n, P0))
									a0 = ctx
									a0 += StepAnalyticCtx.v6
									a1 = ctx
									a1 += StepAnalyticCtx.v0
									invoke fm.vec3_dot
									a2 := r0

									t0 = mem64[ctx + StepAnalyticCtx.ps_vtc]
									t1 = t0
									t1 <<= 5
									a0 = mem64[ctx + StepAnalyticCtx.ps_trin]
									a0 += t1
									a1 = mem64[ctx + StepAnalyticCtx.v6 + 0]
									mem64[a0 + 0] = a1
									a1 = mem64[ctx + StepAnalyticCtx.v6 + 8]
									mem64[a0 + 8] = a1
									a1 = mem64[ctx + StepAnalyticCtx.v6 + 16]
									mem64[a0 + 16] = a1
									mem64[a0 + 24] = a2

									t1 = t0
									a1 = 12
									t1 *= a1
									a0 = mem64[ctx + StepAnalyticCtx.ps_triv]
									a0 += t1
									a1 = mem64[stack + frame.cv0]
									mem32[a0 + 0] = a1:32
									a1 = mem64[stack + frame.cv1]
									mem32[a0 + 4] = a1:32
									a1 = mem64[stack + frame.cv2]
									mem32[a0 + 8] = a1:32

									// Insert 3 directed half-edges (u->v) into heht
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

										cur = a0
										movi @t0, STEP_HASH_K0
										cur *= t0
										t0 = a1
										movi @t1, STEP_HASH_K1
										t0 *= t1
										cur ^= t0
										t0 = cur
										t0 >>= 33
										cur ^= t0
										t0 = mem64[ctx + StepAnalyticCtx.ps_hemask]
										cur &= t0

										a2 = a0
										a2 += 1
										repeat
											t0 = cur
											t0 <<= 4
											t1 = mem64[ctx + StepAnalyticCtx.ps_heht]
											t0 += t1
											t1 = mem32[t0 + StepHalfEdgeSlot.u_plus1]
											if t1 == 0 then
												mem32[t0 + StepHalfEdgeSlot.u_plus1] = a2:32
												mem32[t0 + StepHalfEdgeSlot.v_vi] = a1:32
												t1 = mem64[ctx + StepAnalyticCtx.ps_vtc]
												mem32[t0 + StepHalfEdgeSlot.tri_idx] = t1:32
												break
											end
											if t1 == a2 then
												t1 = mem32[t0 + StepHalfEdgeSlot.v_vi]
												if t1 == a1 then
													// Duplicate directed half-edge -> non-manifold, abort!
													t0 = 0
													mem64[stack + frame.ok] = t0
													break
												end
											end
											cur += 1
											t0 = mem64[ctx + StepAnalyticCtx.ps_hemask]
											cur &= t0
										until cur ~= cur

										t0 = mem64[stack + frame.ok]
										if t0 == 0 then
											break
										end
										t0 = mem64[stack + frame.k]
										t0 += 1
										mem64[stack + frame.k] = t0
									end

									t0 = mem64[stack + frame.ok]
									if t0 == 0 then
										break
									end
									t0 = mem64[ctx + StepAnalyticCtx.ps_vtc]
									t0 += 1
									mem64[ctx + StepAnalyticCtx.ps_vtc] = t0
								end
							end
						end
					end

					t0 = mem64[stack + frame.i]
					t0 += 1
					mem64[stack + frame.i] = t0
				end

				t0 = mem64[ctx + StepAnalyticCtx.ps_vtc]
				if t0 <u 4 then
					t0 = 0
					mem64[stack + frame.ok] = t0
				end

				// ---- Step D3: Verify every half-edge has an opposite twin (closed 2-manifold) ----
				t0 = mem64[stack + frame.ok]
				if t0 ~= 0 then
					t0 = 0
					mem64[stack + frame.i] = t0
					t1 = mem64[ctx + StepAnalyticCtx.ps_vtc]
					while t0 <u t1 do
						a0 = t0
						a1 = 12
						a0 *= a1
						a1 = mem64[ctx + StepAnalyticCtx.ps_triv]
						a0 += a1
						a1 = mem32[a0 + 0]
						mem64[stack + frame.cv0] = a1
						a1 = mem32[a0 + 4]
						mem64[stack + frame.cv1] = a1
						a1 = mem32[a0 + 8]
						mem64[stack + frame.cv2] = a1

						t0 = 0
						mem64[stack + frame.k] = t0
						while t0 <u 3 do
							if t0 == 0 then
								a2 = mem64[stack + frame.cv1]
								a3 = mem64[stack + frame.cv0]
							elseif t0 == 1 then
								a2 = mem64[stack + frame.cv2]
								a3 = mem64[stack + frame.cv1]
							else
								a2 = mem64[stack + frame.cv0]
								a3 = mem64[stack + frame.cv2]
							end
							a0 = mem64[ctx + StepAnalyticCtx.ps_heht]
							a1 = mem64[ctx + StepAnalyticCtx.ps_hemask]
							invoke _step_poly_he_lookup
							if r0 == 0 then
								t0 = 0
								mem64[stack + frame.ok] = t0
								break
							end
							t0 = mem64[stack + frame.k]
							t0 += 1
							mem64[stack + frame.k] = t0
						end
						t0 = mem64[stack + frame.ok]
						if t0 == 0 then
							break
						end
						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
						t1 = mem64[ctx + StepAnalyticCtx.ps_vtc]
					end
				end

				// ---- Step D4: Connected coplanar BFS flood-fill ----
				t0 = mem64[stack + frame.ok]
				if t0 ~= 0 then
					a0 = mem64[ctx + StepAnalyticCtx.diag]
					movi @a1, F64_STEP_1E7
					invoke fm.mul
					mem64[ctx + StepAnalyticCtx.p_tol] = r0     // plane_tol = 1e-7 * diag

					t0 = 0
					mem64[ctx + StepAnalyticCtx.ps_nregs] = t0
					mem64[stack + frame.bfs_w] = t0
					mem64[stack + frame.i] = t0
					t1 = mem64[ctx + StepAnalyticCtx.ps_vtc]
					while t0 <u t1 do
						a0 = t0
						a0 <<= 2
						a1 = mem64[ctx + StepAnalyticCtx.ps_regid]
						a2 = mem32[a1 + a0]
						movi @a3, 0xFFFFFFFF
						if a2 == a3 then
							// New region R
							cur = mem64[ctx + StepAnalyticCtx.ps_nregs]
							a2 = cur
							a2 <<= 2
							a3 = mem64[ctx + StepAnalyticCtx.ps_rseed]
							mem32[a3 + a2] = t0:32
							a3 = mem64[ctx + StepAnalyticCtx.ps_rstart]
							a4 = mem64[stack + frame.bfs_w]
							mem32[a3 + a2] = a4:32
							mem64[stack + frame.bfs_r] = a4

							// Load seed plane normal -> a_dir, plane offset -> p_s0
							a3 = t0
							a3 <<= 5
							a4 = mem64[ctx + StepAnalyticCtx.ps_trin]
							a4 += a3
							a3 = mem64[a4 + 0]
							mem64[ctx + StepAnalyticCtx.a_dir + 0] = a3
							a3 = mem64[a4 + 8]
							mem64[ctx + StepAnalyticCtx.a_dir + 8] = a3
							a3 = mem64[a4 + 16]
							mem64[ctx + StepAnalyticCtx.a_dir + 16] = a3
							a3 = mem64[a4 + 24]
							mem64[ctx + StepAnalyticCtx.p_s0] = a3

							mem32[a1 + a0] = cur:32
							a3 = mem64[stack + frame.bfs_w]
							a4 = a3
							a4 <<= 2
							a5 = mem64[ctx + StepAnalyticCtx.ps_bfs]
							mem32[a5 + a4] = t0:32
							a3 += 1
							mem64[stack + frame.bfs_w] = a3

							// BFS loop
							a0 = mem64[stack + frame.bfs_r]
							while a0 <u a3 do
								a1 = a0
								a1 <<= 2
								a2 = mem64[ctx + StepAnalyticCtx.ps_bfs]
								a1 = mem32[a2 + a1]                 // cur_t
								a0 += 1
								mem64[stack + frame.bfs_r] = a0

								a2 = a1
								a3 = 12
								a2 *= a3
								a3 = mem64[ctx + StepAnalyticCtx.ps_triv]
								a2 += a3
								a3 = mem32[a2 + 0]
								mem64[stack + frame.cv0] = a3
								a3 = mem32[a2 + 4]
								mem64[stack + frame.cv1] = a3
								a3 = mem32[a2 + 8]
								mem64[stack + frame.cv2] = a3

								t0 = 0
								mem64[stack + frame.k] = t0
								while t0 <u 3 do
									if t0 == 0 then
										a2 = mem64[stack + frame.cv1]
										a3 = mem64[stack + frame.cv0]
									elseif t0 == 1 then
										a2 = mem64[stack + frame.cv2]
										a3 = mem64[stack + frame.cv1]
									else
										a2 = mem64[stack + frame.cv0]
										a3 = mem64[stack + frame.cv2]
									end
									a0 = mem64[ctx + StepAnalyticCtx.ps_heht]
									a1 = mem64[ctx + StepAnalyticCtx.ps_hemask]
									invoke _step_poly_he_lookup
									if r0 ~= 0 then
										r0 -= 1
										mem64[stack + frame.j] = r0         // nb_t
										t0 = r0
										t0 <<= 2
										t1 = mem64[ctx + StepAnalyticCtx.ps_regid]
										t0 = mem32[t1 + t0]
										movi @t1, 0xFFFFFFFF
										if t0 == t1 then
											// Check coplanarity: dot(N_R, N_nb) > 0.9995
											a0 = ctx
											a0 += StepAnalyticCtx.a_dir
											a1 = mem64[stack + frame.j]
											a1 <<= 5
											t1 = mem64[ctx + StepAnalyticCtx.ps_trin]
											a1 += t1
											invoke fm.vec3_dot
											a0 := r0
											movi @a1, F64_STEP_09995
											invoke fm.cmp_gt
											if r0 ~= 0 then
												// Check all 3 vertices of nb_t within plane_tol of (N_R, D_R)
												a0 = mem64[stack + frame.j]
												a1 = 12
												a0 *= a1
												a1 = mem64[ctx + StepAnalyticCtx.ps_triv]
												a0 += a1
												mem64[ctx + StepAnalyticCtx.p_c2] = a0
												t0 = 1
												mem64[ctx + StepAnalyticCtx.p_c3] = t0
												t0 = 0
												mem64[ctx + StepAnalyticCtx.p_c4] = t0
												while t0 <u 3 do
													t1 = t0
													t1 <<= 2
													a0 = mem64[ctx + StepAnalyticCtx.p_c2]
													a1 = mem32[a0 + t1]     // canon_vi
													a1 <<= 2
													a0 = mem64[ctx + StepAnalyticCtx.ps_rep]
													a1 = mem32[a0 + a1]     // orig_vi
													a0 = mp
													a2 = ctx
													a2 += StepAnalyticCtx.v0
													invoke _step_load_vert
													a0 = ctx
													a0 += StepAnalyticCtx.a_dir
													a1 = ctx
													a1 += StepAnalyticCtx.v0
													invoke fm.vec3_dot
													a0 := r0
													a1 = mem64[ctx + StepAnalyticCtx.p_s0]
													invoke fm.sub
													a0 := r0
													invoke fm.abs
													a0 := r0
													a1 = mem64[ctx + StepAnalyticCtx.p_tol]
													invoke fm.cmp_lt
													if r0 == 0 then
														t0 = 0
														mem64[ctx + StepAnalyticCtx.p_c3] = t0
														break
													end
													t0 = mem64[ctx + StepAnalyticCtx.p_c4]
													t0 += 1
													mem64[ctx + StepAnalyticCtx.p_c4] = t0
												end

												t0 = mem64[ctx + StepAnalyticCtx.p_c3]
												if t0 ~= 0 then
													a0 = mem64[stack + frame.j]
													a1 = a0
													a1 <<= 2
													a2 = mem64[ctx + StepAnalyticCtx.ps_regid]
													mem32[a2 + a1] = cur:32
													a3 = mem64[stack + frame.bfs_w]
													a4 = a3
													a4 <<= 2
													a5 = mem64[ctx + StepAnalyticCtx.ps_bfs]
													mem32[a5 + a4] = a0:32
													a3 += 1
													mem64[stack + frame.bfs_w] = a3
												end
											end
										end
									end

									t0 = mem64[stack + frame.k]
									t0 += 1
									mem64[stack + frame.k] = t0
								end

								a0 = mem64[stack + frame.bfs_r]
								a3 = mem64[stack + frame.bfs_w]
							end

							// Record region triangle count
							a2 = cur
							a2 <<= 2
							a3 = mem64[ctx + StepAnalyticCtx.ps_rstart]
							a4 = mem32[a3 + a2]
							a5 = mem64[stack + frame.bfs_w]
							a5 -= a4
							a3 = mem64[ctx + StepAnalyticCtx.ps_rcnt]
							mem32[a3 + a2] = a5:32

							cur += 1
							mem64[ctx + StepAnalyticCtx.ps_nregs] = cur
						end

						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
						t1 = mem64[ctx + StepAnalyticCtx.ps_vtc]
					end

					t0 = mem64[ctx + StepAnalyticCtx.ps_nregs]
					if t0 <u 4 then
						t0 = 0
						mem64[stack + frame.ok] = t0
					end
				end

				// ---- Step D5: Extract boundary loops & emit PLANE ADVANCED_FACE per region ----
				t0 = mem64[stack + frame.ok]
				if t0 ~= 0 then
					// area_eps = 1e-12 * diag * diag
					a0 = mem64[ctx + StepAnalyticCtx.diag]
					a1 = a0
					invoke fm.mul
					a0 := r0
					movi @a1, F64_STEP_EPS
					invoke fm.mul
					mem64[stack + frame.area_eps] = r0

					t0 = 0
					mem64[stack + frame.i] = t0
					t1 = mem64[ctx + StepAnalyticCtx.ps_nregs]
					while t0 <u t1 do
						// Collect boundary half-edges for region R = i
						cur = t0
						a0 = cur
						a0 <<= 2
						a1 = mem64[ctx + StepAnalyticCtx.ps_rstart]
						a2 = mem32[a1 + a0]
						mem64[stack + frame.bfs_r] = a2
						a1 = mem64[ctx + StepAnalyticCtx.ps_rcnt]
						a3 = mem32[a1 + a0]
						a2 += a3
						mem64[stack + frame.bfs_w] = a2

						t0 = 0
						mem64[stack + frame.bhe_cnt] = t0
						a0 = mem64[stack + frame.bfs_r]
						while a0 <u a2 do
							a1 = a0
							a1 <<= 2
							a3 = mem64[ctx + StepAnalyticCtx.ps_bfs]
							a1 = mem32[a3 + a1]                     // tri_idx
							a2 = a1
							a3 = 12
							a2 *= a3
							a3 = mem64[ctx + StepAnalyticCtx.ps_triv]
							a2 += a3
							a3 = mem32[a2 + 0]
							mem64[stack + frame.cv0] = a3
							a3 = mem32[a2 + 4]
							mem64[stack + frame.cv1] = a3
							a3 = mem32[a2 + 8]
							mem64[stack + frame.cv2] = a3

							t0 = 0
							mem64[stack + frame.k] = t0
							while t0 <u 3 do
								if t0 == 0 then
									a2 = mem64[stack + frame.cv1]
									a3 = mem64[stack + frame.cv0]
								elseif t0 == 1 then
									a2 = mem64[stack + frame.cv2]
									a3 = mem64[stack + frame.cv1]
								else
									a2 = mem64[stack + frame.cv0]
									a3 = mem64[stack + frame.cv2]
								end
								mem64[ctx + StepAnalyticCtx.p_c2] = a3  // u
								mem64[ctx + StepAnalyticCtx.p_c3] = a2  // v
								a0 = mem64[ctx + StepAnalyticCtx.ps_heht]
								a1 = mem64[ctx + StepAnalyticCtx.ps_hemask]
								invoke _step_poly_he_lookup
								if r0 == 0 then
									t0 = 0
									mem64[stack + frame.ok] = t0
									break
								end
								t0 := r0
								t0 -= 1
								t0 <<= 2
								a0 = mem64[ctx + StepAnalyticCtx.ps_regid]
								a0 = mem32[a0 + t0]
								if a0 ~= cur then
									// Boundary half-edge (u -> v)!
									t0 = mem64[stack + frame.bhe_cnt]
									t1 = t0
									t1 <<= 2
									a0 = mem64[ctx + StepAnalyticCtx.ps_bheu]
									a1 = mem64[ctx + StepAnalyticCtx.p_c2]
									mem32[a0 + t1] = a1:32
									a0 = mem64[ctx + StepAnalyticCtx.ps_bhev]
									a1 = mem64[ctx + StepAnalyticCtx.p_c3]
									mem32[a0 + t1] = a1:32
									a0 = mem64[ctx + StepAnalyticCtx.ps_bused]
									a1 = 0
									mem8[a0 + t0] = a1
									t0 += 1
									mem64[stack + frame.bhe_cnt] = t0
								end

								t0 = mem64[stack + frame.k]
								t0 += 1
								mem64[stack + frame.k] = t0
							end

							t0 = mem64[stack + frame.ok]
							if t0 == 0 then
								break
							end
							a0 = mem64[stack + frame.bfs_r]
							a0 += 1
							mem64[stack + frame.bfs_r] = a0
							a2 = mem64[stack + frame.bfs_w]
						end

						t0 = mem64[stack + frame.bhe_cnt]
						if t0 <u 3 then
							t0 = 0
							mem64[stack + frame.ok] = t0
						end
						t0 = mem64[stack + frame.ok]
						if t0 == 0 then
							break
						end

						// Populate vout[bhe_u[k]] = k (abort if pinch vertex out-degree > 1)
						t0 = 0
						t1 = mem64[stack + frame.bhe_cnt]
						a2 = mem64[ctx + StepAnalyticCtx.ps_bheu]
						a3 = mem64[ctx + StepAnalyticCtx.ps_vout]
						movi @a4, 0xFFFFFFFF
						while t0 <u t1 do
							a0 = t0
							a0 <<= 2
							a1 = mem32[a2 + a0]
							a1 <<= 2
							a5 = mem32[a3 + a1]
							if a5 ~= a4 then
								a0 = 0
								mem64[stack + frame.ok] = a0
								break
							end
							mem32[a3 + a1] = t0:32
							t0 += 1
						end

						// Chain boundary half-edges into closed loops
						t0 = mem64[stack + frame.ok]
						if t0 ~= 0 then
							t0 = 0
							mem64[stack + frame.lcnt] = t0
							mem64[stack + frame.tot_ch] = t0
							mem64[stack + frame.k] = t0
							t1 = mem64[stack + frame.bhe_cnt]
							while t0 <u t1 do
								a0 = mem64[ctx + StepAnalyticCtx.ps_bused]
								a1 = mem8[a0 + t0]
								if a1 == 0 then
									a2 = mem64[stack + frame.lcnt]
									a3 = a2
									a3 <<= 2
									a4 = mem64[ctx + StepAnalyticCtx.ps_lstart]
									a5 = mem64[stack + frame.tot_ch]
									mem32[a4 + a3] = a5:32

									a4 = t0
									a4 <<= 2
									a5 = mem64[ctx + StepAnalyticCtx.ps_bheu]
									a5 = mem32[a5 + a4]             // start_u
									mem64[ctx + StepAnalyticCtx.p_c2] = a5
									a4 = t0                         // cur_k
									repeat
										a0 = mem64[ctx + StepAnalyticCtx.ps_bused]
										a1 = mem8[a0 + a4]
										if a1 ~= 0 then
											t0 = 0
											mem64[stack + frame.ok] = t0
											break
										end
										a1 = 1
										mem8[a0 + a4] = a1

										a0 = mem64[stack + frame.tot_ch]
										a1 = a0
										a1 <<= 2
										a2 = mem64[ctx + StepAnalyticCtx.ps_chain]
										mem32[a2 + a1] = a4:32
										a0 += 1
										mem64[stack + frame.tot_ch] = a0

										a1 = a4
										a1 <<= 2
										a2 = mem64[ctx + StepAnalyticCtx.ps_bhev]
										a2 = mem32[a2 + a1]         // next_u
										a5 = mem64[ctx + StepAnalyticCtx.p_c2]
										if a2 == a5 then
											break
										end
										a2 <<= 2
										a3 = mem64[ctx + StepAnalyticCtx.ps_vout]
										a4 = mem32[a3 + a2]
										movi @a5, 0xFFFFFFFF
										if a4 == a5 then
											t0 = 0
											mem64[stack + frame.ok] = t0
											break
										end
									until a4 ~= a4

									t0 = mem64[stack + frame.ok]
									if t0 == 0 then
										break
									end

									a2 = mem64[stack + frame.lcnt]
									a3 = a2
									a3 <<= 2
									a4 = mem64[ctx + StepAnalyticCtx.ps_lstart]
									a4 = mem32[a4 + a3]
									a5 = mem64[stack + frame.tot_ch]
									a5 -= a4
									if a5 <u 3 then
										t0 = 0
										mem64[stack + frame.ok] = t0
										break
									end
									a4 = mem64[ctx + StepAnalyticCtx.ps_llen]
									mem32[a4 + a3] = a5:32
									a2 += 1
									mem64[stack + frame.lcnt] = a2
								end

								t0 = mem64[stack + frame.k]
								t0 += 1
								mem64[stack + frame.k] = t0
								t1 = mem64[stack + frame.bhe_cnt]
							end
						end

						// Clear touched entries in vout back to 0xFFFFFFFF
						t0 = 0
						t1 = mem64[stack + frame.bhe_cnt]
						a2 = mem64[ctx + StepAnalyticCtx.ps_bheu]
						a3 = mem64[ctx + StepAnalyticCtx.ps_vout]
						movi @a4, 0xFFFFFFFF
						while t0 <u t1 do
							a0 = t0
							a0 <<= 2
							a1 = mem32[a2 + a0]
							a1 <<= 2
							mem32[a3 + a1] = a4:32
							t0 += 1
						end

						t0 = mem64[stack + frame.ok]
						if t0 == 0 then
							break
						end

						// Build plane 2D basis: a_dir = N_R, v6 = P[bhe_u[0]], u_dir = norm(P[bhe_v[0]] - v6), v_dir = a_dir x u_dir
						a0 = cur
						a0 <<= 2
						a1 = mem64[ctx + StepAnalyticCtx.ps_rseed]
						a0 = mem32[a1 + a0]
						a0 <<= 5
						a1 = mem64[ctx + StepAnalyticCtx.ps_trin]
						a0 += a1
						t0 = mem64[a0 + 0]
						mem64[ctx + StepAnalyticCtx.a_dir + 0] = t0
						t0 = mem64[a0 + 8]
						mem64[ctx + StepAnalyticCtx.a_dir + 8] = t0
						t0 = mem64[a0 + 16]
						mem64[ctx + StepAnalyticCtx.a_dir + 16] = t0

						a0 = mem64[ctx + StepAnalyticCtx.ps_bheu]
						a1 = mem32[a0 + 0]
						mem64[ctx + StepAnalyticCtx.p_c5] = a1      // origin canon_vi for PLANE CP
						a1 <<= 2
						a0 = mem64[ctx + StepAnalyticCtx.ps_rep]
						a1 = mem32[a0 + a1]
						a0 = mp
						a2 = ctx
						a2 += StepAnalyticCtx.v6
						invoke _step_load_vert

						a0 = mem64[ctx + StepAnalyticCtx.ps_bhev]
						a1 = mem32[a0 + 0]
						a1 <<= 2
						a0 = mem64[ctx + StepAnalyticCtx.ps_rep]
						a1 = mem32[a0 + a1]
						a0 = mp
						a2 = ctx
						a2 += StepAnalyticCtx.v7
						invoke _step_load_vert

						a0 = ctx
						a0 += StepAnalyticCtx.v2
						a1 = ctx
						a1 += StepAnalyticCtx.v7
						a2 = ctx
						a2 += StepAnalyticCtx.v6
						invoke fm.vec3_sub
						a0 = ctx
						a0 += StepAnalyticCtx.v2
						a1 = ctx
						a1 += StepAnalyticCtx.u_dir
						invoke fm.vec3_norm
						a0 := r0
						movi @a1, F64_STEP_EPS
						invoke fm.cmp_gt
						if r0 == 0 then
							t0 = 0
							mem64[stack + frame.ok] = t0
							break
						end

						a0 = ctx
						a0 += StepAnalyticCtx.a_dir
						a1 = ctx
						a1 += StepAnalyticCtx.u_dir
						a2 = ctx
						a2 += StepAnalyticCtx.v_dir
						invoke fm.vec3_cross

						// Compute signed 2D area for each loop & find outer_l (max area)
						movi @t0, F64_STEP_NINF
						mem64[stack + frame.max_a] = t0
						t0 = 0
						mem64[stack + frame.outer_l] = t0
						mem64[stack + frame.j] = t0
						t1 = mem64[stack + frame.lcnt]
						while t0 <u t1 do
							a0 = t0
							a0 <<= 2
							a1 = mem64[ctx + StepAnalyticCtx.ps_lstart]
							a2 = mem32[a1 + a0]
							mem64[stack + frame.bfs_r] = a2
							a1 = mem64[ctx + StepAnalyticCtx.ps_llen]
							a3 = mem32[a1 + a0]
							a2 += a3
							mem64[stack + frame.bfs_w] = a2

							t0 = 0
							mem64[ctx + StepAnalyticCtx.p_s0] = t0      // area2 accum
							a0 = mem64[stack + frame.bfs_r]
							while a0 <u a2 do
								a1 = a0
								a1 <<= 2
								a2 = mem64[ctx + StepAnalyticCtx.ps_chain]
								a1 = mem32[a2 + a1]                     // bhe idx
								a1 <<= 2
								mem64[stack + frame.k] = a1

								a2 = mem64[ctx + StepAnalyticCtx.ps_bheu]
								a1 = mem32[a2 + a1]
								a1 <<= 2
								a2 = mem64[ctx + StepAnalyticCtx.ps_rep]
								a1 = mem32[a2 + a1]
								a0 = mp
								a2 = ctx
								a2 += StepAnalyticCtx.v0
								invoke _step_load_vert
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v0
								a2 = ctx
								a2 += StepAnalyticCtx.v6
								invoke fm.vec3_sub

								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.u_dir
								invoke fm.vec3_dot
								mem64[ctx + StepAnalyticCtx.p_s1] = r0  // xu
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v_dir
								invoke fm.vec3_dot
								mem64[ctx + StepAnalyticCtx.p_s2] = r0  // yu

								a1 = mem64[stack + frame.k]
								a2 = mem64[ctx + StepAnalyticCtx.ps_bhev]
								a1 = mem32[a2 + a1]
								a1 <<= 2
								a2 = mem64[ctx + StepAnalyticCtx.ps_rep]
								a1 = mem32[a2 + a1]
								a0 = mp
								a2 = ctx
								a2 += StepAnalyticCtx.v1
								invoke _step_load_vert
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v1
								a2 = ctx
								a2 += StepAnalyticCtx.v6
								invoke fm.vec3_sub

								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.u_dir
								invoke fm.vec3_dot
								mem64[ctx + StepAnalyticCtx.p_s3] = r0  // xv
								a0 = ctx
								a0 += StepAnalyticCtx.v2
								a1 = ctx
								a1 += StepAnalyticCtx.v_dir
								invoke fm.vec3_dot
								// xu*yv - xv*yu
								a1 := r0
								a0 = mem64[ctx + StepAnalyticCtx.p_s1]
								invoke fm.mul
								mem64[ctx + StepAnalyticCtx.p_s1] = r0
								a0 = mem64[ctx + StepAnalyticCtx.p_s3]
								a1 = mem64[ctx + StepAnalyticCtx.p_s2]
								invoke fm.mul
								a1 := r0
								a0 = mem64[ctx + StepAnalyticCtx.p_s1]
								invoke fm.sub
								a1 := r0
								a0 = mem64[ctx + StepAnalyticCtx.p_s0]
								invoke fm.add
								mem64[ctx + StepAnalyticCtx.p_s0] = r0

								a0 = mem64[stack + frame.bfs_r]
								a0 += 1
								mem64[stack + frame.bfs_r] = a0
								a2 = mem64[stack + frame.bfs_w]
							end

							t0 = mem64[stack + frame.j]
							t1 = t0
							t1 <<= 3
							a0 = mem64[ctx + StepAnalyticCtx.ps_larea]
							a1 = mem64[ctx + StepAnalyticCtx.p_s0]
							mem64[a0 + t1] = a1

							a0 = a1
							a1 = mem64[stack + frame.max_a]
							invoke fm.cmp_gt
							if r0 ~= 0 then
								a1 = mem64[ctx + StepAnalyticCtx.p_s0]
								mem64[stack + frame.max_a] = a1
								t0 = mem64[stack + frame.j]
								mem64[stack + frame.outer_l] = t0
							end

							t0 = mem64[stack + frame.j]
							t0 += 1
							mem64[stack + frame.j] = t0
							t1 = mem64[stack + frame.lcnt]
						end

						// Verify outer loop area > area_eps and every hole loop area < -area_eps
						a0 = mem64[stack + frame.max_a]
						a1 = mem64[stack + frame.area_eps]
						invoke fm.cmp_gt
						if r0 == 0 then
							t0 = 0
							mem64[stack + frame.ok] = t0
							break
						end

						a0 = mem64[stack + frame.area_eps]
						invoke fm.neg
						mem64[ctx + StepAnalyticCtx.p_s0] = r0          // -area_eps
						t0 = 0
						mem64[stack + frame.j] = t0
						t1 = mem64[stack + frame.lcnt]
						while t0 <u t1 do
							a0 = mem64[stack + frame.outer_l]
							if t0 ~= a0 then
								a1 = t0
								a1 <<= 3
								a2 = mem64[ctx + StepAnalyticCtx.ps_larea]
								a0 = mem64[a2 + a1]
								a1 = mem64[ctx + StepAnalyticCtx.p_s0]
								invoke fm.cmp_lt
								if r0 == 0 then
									t0 = 0
									mem64[stack + frame.ok] = t0
									break
								end
							end
							t0 = mem64[stack + frame.j]
							t0 += 1
							mem64[stack + frame.j] = t0
							t1 = mem64[stack + frame.lcnt]
						end
						t0 = mem64[stack + frame.ok]
						if t0 == 0 then
							break
						end

						// Emit FACE_OUTER_BOUND (slot 0) and inner FACE_BOUNDs (slots 1..lcnt-1)
						t0 = 1
						mem64[ctx + StepAnalyticCtx.p_c4] = t0          // next hole fb slot
						t0 = 0
						mem64[stack + frame.j] = t0
						t1 = mem64[stack + frame.lcnt]
						while t0 <u t1 do
							a0 = t0
							a0 <<= 2
							a1 = mem64[ctx + StepAnalyticCtx.ps_lstart]
							a2 = mem32[a1 + a0]
							mem64[stack + frame.bfs_r] = a2
							a1 = mem64[ctx + StepAnalyticCtx.ps_llen]
							a3 = mem32[a1 + a0]
							mem64[ctx + StepAnalyticCtx.p_c2] = a3      // llen
							a2 += a3
							mem64[stack + frame.bfs_w] = a2

							t0 = 0
							mem64[stack + frame.k] = t0
							a0 = mem64[stack + frame.bfs_r]
							while a0 <u a2 do
								a1 = a0
								a1 <<= 2
								a2 = mem64[ctx + StepAnalyticCtx.ps_chain]
								a1 = mem32[a2 + a1]
								a1 <<= 2
								a2 = mem64[ctx + StepAnalyticCtx.ps_bheu]
								a3 = mem32[a2 + a1]                     // u
								a2 = mem64[ctx + StepAnalyticCtx.ps_bhev]
								a4 = mem32[a2 + a1]                     // v

								if a3 <u a4 then
									a1 = a3
									a2 = a4
									a3 = 1
								else
									a1 = a4
									a2 = a3
									a3 = 0
								end
								mem64[ctx + StepAnalyticCtx.p_c3] = a3  // sense
								a0 = ctx
								invoke _step_poly_edge_get
								if r0 == 0 then
									t0 = 0
									mem64[stack + frame.ok] = t0
									break
								end
								a2 := r0
								a0 = ctx
								a1 = ctx
								a1 += StepAnalyticCtx.stage_nid
								a3 = mem64[ctx + StepAnalyticCtx.p_c3]
								invoke _step_emit_oe
								a1 := r0
								t0 = mem64[stack + frame.k]
								t1 = t0
								t1 <<= 2
								a0 = mem64[ctx + StepAnalyticCtx.ps_oebuf]
								mem32[a0 + t1] = a1:32
								t0 += 1
								mem64[stack + frame.k] = t0

								a0 = mem64[stack + frame.bfs_r]
								a0 += 1
								mem64[stack + frame.bfs_r] = a0
								a2 = mem64[stack + frame.bfs_w]
							end

							t0 = mem64[stack + frame.ok]
							if t0 == 0 then
								break
							end

							t0 = mem64[stack + frame.j]
							a0 = mem64[stack + frame.outer_l]
							if t0 == a0 then
								a4 = 1
							else
								a4 = 0
							end
							a0 = ctx
							a1 = ctx
							a1 += StepAnalyticCtx.stage_nid
							a2 = mem64[ctx + StepAnalyticCtx.ps_oebuf]
							a3 = mem64[ctx + StepAnalyticCtx.p_c2]
							invoke _step_emit_loop_bound
							a3 := r0

							t0 = mem64[stack + frame.j]
							a0 = mem64[stack + frame.outer_l]
							a1 = mem64[ctx + StepAnalyticCtx.ps_fbbuf]
							if t0 == a0 then
								mem32[a1 + 0] = a3:32
							else
								t1 = mem64[ctx + StepAnalyticCtx.p_c4]
								a2 = t1
								a2 <<= 2
								mem32[a1 + a2] = a3:32
								t1 += 1
								mem64[ctx + StepAnalyticCtx.p_c4] = t1
							end

							t0 = mem64[stack + frame.j]
							t0 += 1
							mem64[stack + frame.j] = t0
							t1 = mem64[stack + frame.lcnt]
						end

						t0 = mem64[stack + frame.ok]
						if t0 == 0 then
							break
						end

						// Emit PLANE + ADVANCED_FACE for region R = cur
						a0 = ctx
						a1 = ctx
						a1 += StepAnalyticCtx.stage_nid
						a2 = ctx
						a2 += StepAnalyticCtx.a_dir
						invoke _step_emit_dir
						mem64[ctx + StepAnalyticCtx.p_c2] = r0          // zdir

						a0 = ctx
						a1 = ctx
						a1 += StepAnalyticCtx.stage_nid
						a2 = ctx
						a2 += StepAnalyticCtx.u_dir
						invoke _step_emit_dir
						a4 := r0                                        // xdir

						t0 = mem64[ctx + StepAnalyticCtx.p_c5]
						t0 <<= 2
						t1 = mem64[ctx + StepAnalyticCtx.ps_cp]
						a2 = mem32[t1 + t0]
						a0 = ctx
						a1 = ctx
						a1 += StepAnalyticCtx.stage_nid
						a3 = mem64[ctx + StepAnalyticCtx.p_c2]
						invoke _step_emit_ax2
						a3 := r0

						a0 = ctx
						a1 = ctx
						a1 += StepAnalyticCtx.stage_nid
						a2 = STEP_SURF_PLANE
						a4 = 0
						a5 = 0
						invoke _step_emit_surf
						a4 := r0

						a0 = ctx
						a1 = ctx
						a1 += StepAnalyticCtx.stage_nid
						a2 = mem64[ctx + StepAnalyticCtx.ps_fbbuf]
						a3 = mem64[stack + frame.lcnt]
						a5 = 1
						invoke _step_emit_adv_face
						a1 := r0
						t0 = cur
						t0 <<= 2
						a0 = mem64[ctx + StepAnalyticCtx.ps_af]
						mem32[a0 + t0] = a1:32

						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
						t1 = mem64[ctx + StepAnalyticCtx.ps_nregs]
					end
				end

				// ---- Step D6: Strictly verify every emitted EDGE_CURVE has 1x .T. and 1x .F. ----
				t0 = mem64[stack + frame.ok]
				if t0 ~= 0 then
					t0 = 0
					t1 = mem64[ctx + StepAnalyticCtx.ps_becap]
					a0 = mem64[ctx + StepAnalyticCtx.ps_beht]
					movi @a3, 0x00010001
					while t0 <u t1 do
						a1 = t0
						a1 <<= 4
						a1 += a0
						a2 = mem32[a1 + StepEdgeSlot.lo_plus1]
						if a2 ~= 0 then
							a2 = mem32[a1 + StepEdgeSlot.use_flags]
							if a2 ~= a3 then
								a1 = 0
								mem64[stack + frame.ok] = a1
								break
							end
						end
						t0 += 1
					end
				end

				// ---- Step D7: Emit CLOSED_SHELL + MANIFOLD_SOLID_BREP ----
				t0 = mem64[stack + frame.ok]
				if t0 ~= 0 then
					a0 = ctx
					a1 = ctx
					a1 += StepAnalyticCtx.stage_nid
					a2 = mem64[ctx + StepAnalyticCtx.ps_af]
					a3 = mem64[ctx + StepAnalyticCtx.ps_nregs]
					a4 = mem64[ctx + StepAnalyticCtx.part_idx]
					invoke _step_emit_shell_msb
					mem64[stack + frame.msb] = r0
				end

				a0 = mem64[ctx + StepAnalyticCtx.ps_slab]
				a1 = mem64[ctx + StepAnalyticCtx.ps_slabsz]
				invoke vm.free
			end

			r0 = mem64[stack + frame.msb]
		end
		ret
	end

// _step_is_closed_manifold(arg0=*EditMesh mp, arg1=*StepAnalyticCtx ctx) -> ret0=1|0
// Verifies closed 2-manifold topology in the staging buffer (ctx + 4096):
//   - vcnt >= 4 and tcnt >= 4
//   - every triangle vertex index < vcnt and non-degenerate (i0!=i1, i1!=i2, i2!=i0)
//   - every directed half-edge (u, v) appears at most once
//   - every directed half-edge (u, v) has its exact twin (v, u) present (0 boundary edges)
align 4
_step_is_closed_manifold:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(vc: u64, tc: u64, i: u64, k: u64, i0: u64, i1: u64, i2: u64, ok: u64), align 16
			let mp @ abi.s0, tbl @ abi.s1, mask @ abi.s2, cur @ abi.s3, u_p1 @ abi.s4
			mp = a0
			movi @tbl, 4096
			tbl += a1
			t0 = 0
			mem64[stack + frame.ok] = t0

			t0 = mem32[mp + abi0.EditMesh.vert_count]
			t1 = mem32[mp + abi0.EditMesh.tri_count]
			mem64[stack + frame.vc] = t0
			mem64[stack + frame.tc] = t1
			if t0 >=u 4 then
				if t1 >=u 4 then
					a0 = t1
					t0 = 6
					a0 *= t0
					invoke _step_next_pow2
					cur = r0
					mask = r0
					mask -= 1

					// Clear u_plus1 sentinels across [0..cap-1]
					t0 = 0
					a0 = 0
					while t0 <u cur do
						t1 = t0
						t1 <<= 4
						t1 += tbl
						mem32[t1 + StepHalfEdgeSlot.u_plus1] = a0:32
						t0 += 1
					end

					t0 = 1
					mem64[stack + frame.ok] = t0

					// Pass 1: validate triangles & insert all directed half-edges (reject duplicates)
					t0 = 0
					mem64[stack + frame.i] = t0
					t1 = mem64[stack + frame.tc]
					while t0 <u t1 do
						a0 = t0
						a0 <<= 2
						a1 = mem64[mp + abi0.EditMesh.tris_i0]
						a2 = mem32[a1 + a0]
						mem64[stack + frame.i0] = a2
						a1 = mem64[mp + abi0.EditMesh.tris_i1]
						a3 = mem32[a1 + a0]
						mem64[stack + frame.i1] = a3
						a1 = mem64[mp + abi0.EditMesh.tris_i2]
						a1 = mem32[a1 + a0]
						mem64[stack + frame.i2] = a1

						a0 = mem64[stack + frame.vc]
						if a2 >=u a0 then
							t0 = 0
							mem64[stack + frame.ok] = t0
							break
						elseif a3 >=u a0 then
							t0 = 0
							mem64[stack + frame.ok] = t0
							break
						elseif a1 >=u a0 then
							t0 = 0
							mem64[stack + frame.ok] = t0
							break
						elseif a2 == a3 then
							t0 = 0
							mem64[stack + frame.ok] = t0
							break
						elseif a3 == a1 then
							t0 = 0
							mem64[stack + frame.ok] = t0
							break
						elseif a1 == a2 then
							t0 = 0
							mem64[stack + frame.ok] = t0
							break
						end

						t0 = 0
						mem64[stack + frame.k] = t0
						while t0 <u 3 do
							if t0 == 0 then
								a0 = mem64[stack + frame.i0]
								a1 = mem64[stack + frame.i1]
							elseif t0 == 1 then
								a0 = mem64[stack + frame.i1]
								a1 = mem64[stack + frame.i2]
							else
								a0 = mem64[stack + frame.i2]
								a1 = mem64[stack + frame.i0]
							end

							cur = a0
							movi @t0, STEP_HASH_K0
							cur *= t0
							t0 = a1
							movi @t1, STEP_HASH_K1
							t0 *= t1
							cur ^= t0
							t0 = cur
							t0 >>= 33
							cur ^= t0
							cur &= mask

							u_p1 = a0
							u_p1 += 1
							repeat
								t0 = cur
								t0 <<= 4
								t0 += tbl
								t1 = mem32[t0 + StepHalfEdgeSlot.u_plus1]
								if t1 == 0 then
									mem32[t0 + StepHalfEdgeSlot.u_plus1] = u_p1:32
									mem32[t0 + StepHalfEdgeSlot.v_vi] = a1:32
									t1 = mem64[stack + frame.i]
									mem32[t0 + StepHalfEdgeSlot.tri_idx] = t1:32
									break
								end
								if t1 == u_p1 then
									t1 = mem32[t0 + StepHalfEdgeSlot.v_vi]
									if t1 == a1 then
										// Duplicate directed half-edge -> non-manifold
										t0 = 0
										mem64[stack + frame.ok] = t0
										break
									end
								end
								cur += 1
								cur &= mask
							until cur ~= cur

							t0 = mem64[stack + frame.ok]
							if t0 == 0 then
								break
							end
							t0 = mem64[stack + frame.k]
							t0 += 1
							mem64[stack + frame.k] = t0
						end

						t0 = mem64[stack + frame.ok]
						if t0 == 0 then
							break
						end
						t0 = mem64[stack + frame.i]
						t0 += 1
						mem64[stack + frame.i] = t0
						t1 = mem64[stack + frame.tc]
					end

					// Pass 2: verify every directed half-edge (u, v) has its exact twin (v, u)
					t0 = mem64[stack + frame.ok]
					if t0 ~= 0 then
						t0 = 0
						mem64[stack + frame.i] = t0
						t1 = mem64[stack + frame.tc]
						while t0 <u t1 do
							a0 = t0
							a0 <<= 2
							a1 = mem64[mp + abi0.EditMesh.tris_i0]
							a2 = mem32[a1 + a0]
							mem64[stack + frame.i0] = a2
							a1 = mem64[mp + abi0.EditMesh.tris_i1]
							a2 = mem32[a1 + a0]
							mem64[stack + frame.i1] = a2
							a1 = mem64[mp + abi0.EditMesh.tris_i2]
							a2 = mem32[a1 + a0]
							mem64[stack + frame.i2] = a2

							t0 = 0
							mem64[stack + frame.k] = t0
							while t0 <u 3 do
								if t0 == 0 then
									a2 = mem64[stack + frame.i1]
									a3 = mem64[stack + frame.i0]
								elseif t0 == 1 then
									a2 = mem64[stack + frame.i2]
									a3 = mem64[stack + frame.i1]
								else
									a2 = mem64[stack + frame.i0]
									a3 = mem64[stack + frame.i2]
								end
								a0 = tbl
								a1 = mask
								invoke _step_poly_he_lookup
								if r0 == 0 then
									t0 = 0
									mem64[stack + frame.ok] = t0
									break
								end
								t0 = mem64[stack + frame.k]
								t0 += 1
								mem64[stack + frame.k] = t0
							end

							t0 = mem64[stack + frame.ok]
							if t0 == 0 then
								break
							end
							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
							t1 = mem64[stack + frame.tc]
						end
					end
				end
			end

			r0 = mem64[stack + frame.ok]
		end
		ret
	end

// _step_emit_part_analytic(arg0=*EditMesh mp, arg1=part_idx, arg2=*ByteBuf outb, arg3=*u64 nid) -> ret0=msb_id (0 on fallback)
// Atomic staging dispatcher: tries Sphere -> Torus -> Revolved (Cyl/Pipe/Frustum/Cone) -> Coplanar Polyhedron.
// Commits staged entities to outb and *nid ONLY on full validation + zero staging overflow; otherwise leaves outb/*nid untouched.
align 4
_step_emit_part_analytic:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(part_idx: u64, alloc_sz: u64, stage_cap: u64, i: u64), align 16
			let mp @ abi.s0, outb @ abi.s1, nid @ abi.s2, ctx @ abi.s3, msb @ abi.s4
			mp = a0
			mem64[stack + frame.part_idx] = a1
			outb = a2
			nid = a3
			msb = 0

			t0 = mem32[mp + abi0.EditMesh.vert_count]
			t1 = mem32[mp + abi0.EditMesh.tri_count]
			if t0 >=u 4 then
				if t1 >=u 4 then
					// stage_cap = max(65536, (vc + tc) * 512), page-aligned
					a0 = t0
					a0 += t1
					a0 <<= 9
					movi @a1, 65536
					if a0 <u a1 then
						a0 = a1
					end
					a0 += 4095
					movi @a1, 0xFFFFFFFFFFFFF000
					a0 &= a1
					mem64[stack + frame.stage_cap] = a0
					movi @a1, 4096
					a0 += a1
					mem64[stack + frame.alloc_sz] = a0

					invoke vm.alloc_rw
					if r0 ~= 0 then
						ctx = r0
						mem64[ctx + StepAnalyticCtx.mp] = mp
						t0 = mem64[stack + frame.part_idx]
						mem64[ctx + StepAnalyticCtx.part_idx] = t0
						t0 = mem32[mp + abi0.EditMesh.vert_count]
						t1 = mem32[mp + abi0.EditMesh.tri_count]
						mem64[ctx + StepAnalyticCtx.vc] = t0
						mem64[ctx + StepAnalyticCtx.tc] = t1

						// Init stage_bb at ctx + 4096
						a0 = ctx
						movi @a1, 4096
						a1 += ctx
						a2 = mem64[stack + frame.stage_cap]
						invoke bb.init

						// Compute AABB diagonal for scale-invariant tolerances (using ctx.p_rbot..p_hmax)
						movi @t0, F64_STEP_INF
						movi @t1, F64_STEP_NINF
						mem64[ctx + StepAnalyticCtx.p_rbot] = t0    // xmin
						mem64[ctx + StepAnalyticCtx.p_rin] = t0     // ymin
						mem64[ctx + StepAnalyticCtx.p_hmin] = t0    // zmin
						mem64[ctx + StepAnalyticCtx.p_rtop] = t1    // xmax
						mem64[ctx + StepAnalyticCtx.p_rout] = t1    // ymax
						mem64[ctx + StepAnalyticCtx.p_hmax] = t1    // zmax

						t0 = 0
						mem64[stack + frame.i] = t0
						t1 = mem64[ctx + StepAnalyticCtx.vc]
						while t0 <u t1 do
							a0 = mp
							a1 = t0
							a2 = ctx
							a2 += StepAnalyticCtx.v0
							invoke _step_load_vert

							a0 = mem64[ctx + StepAnalyticCtx.v0 + 0]
							a1 = mem64[ctx + StepAnalyticCtx.p_rbot]
							invoke fm.min
							mem64[ctx + StepAnalyticCtx.p_rbot] = r0
							a0 = mem64[ctx + StepAnalyticCtx.v0 + 0]
							a1 = mem64[ctx + StepAnalyticCtx.p_rtop]
							invoke fm.max
							mem64[ctx + StepAnalyticCtx.p_rtop] = r0

							a0 = mem64[ctx + StepAnalyticCtx.v0 + 8]
							a1 = mem64[ctx + StepAnalyticCtx.p_rin]
							invoke fm.min
							mem64[ctx + StepAnalyticCtx.p_rin] = r0
							a0 = mem64[ctx + StepAnalyticCtx.v0 + 8]
							a1 = mem64[ctx + StepAnalyticCtx.p_rout]
							invoke fm.max
							mem64[ctx + StepAnalyticCtx.p_rout] = r0

							a0 = mem64[ctx + StepAnalyticCtx.v0 + 16]
							a1 = mem64[ctx + StepAnalyticCtx.p_hmin]
							invoke fm.min
							mem64[ctx + StepAnalyticCtx.p_hmin] = r0
							a0 = mem64[ctx + StepAnalyticCtx.v0 + 16]
							a1 = mem64[ctx + StepAnalyticCtx.p_hmax]
							invoke fm.max
							mem64[ctx + StepAnalyticCtx.p_hmax] = r0

							t0 = mem64[stack + frame.i]
							t0 += 1
							mem64[stack + frame.i] = t0
							t1 = mem64[ctx + StepAnalyticCtx.vc]
						end

						a0 = mem64[ctx + StepAnalyticCtx.p_rtop]
						a1 = mem64[ctx + StepAnalyticCtx.p_rbot]
						invoke fm.sub
						a0 := r0
						a1 = r0
						invoke fm.mul
						mem64[ctx + StepAnalyticCtx.diag] = r0

						a0 = mem64[ctx + StepAnalyticCtx.p_rout]
						a1 = mem64[ctx + StepAnalyticCtx.p_rin]
						invoke fm.sub
						a0 := r0
						a1 = r0
						invoke fm.mul
						a1 := r0
						a0 = mem64[ctx + StepAnalyticCtx.diag]
						invoke fm.add
						mem64[ctx + StepAnalyticCtx.diag] = r0

						a0 = mem64[ctx + StepAnalyticCtx.p_hmax]
						a1 = mem64[ctx + StepAnalyticCtx.p_hmin]
						invoke fm.sub
						a0 := r0
						a1 = r0
						invoke fm.mul
						a1 := r0
						a0 = mem64[ctx + StepAnalyticCtx.diag]
						invoke fm.add
						a0 := r0
						invoke fm.sqrt
						mem64[ctx + StepAnalyticCtx.diag] = r0

						a0 := r0
						movi @a1, F64_STEP_1E9
						invoke fm.cmp_gt
						if r0 ~= 0 then
							// Reject open / non-manifold meshes before analytic solid lifting
							a0 = mp
							a1 = ctx
							invoke _step_is_closed_manifold
						end
						if r0 ~= 0 then
							// A: Exact Sphere
							a0 = ctx
							invoke bb.reset
							t0 = mem64[nid]
							mem64[ctx + StepAnalyticCtx.stage_nid] = t0
							a0 = ctx
							invoke _step_try_sphere
							msb = r0

							// B: Exact Torus
							if msb == 0 then
								a0 = ctx
								invoke bb.reset
								t0 = mem64[nid]
								mem64[ctx + StepAnalyticCtx.stage_nid] = t0
								a0 = ctx
								invoke _step_try_torus
								msb = r0
							end

							// C: Exact Cylinder / Hollow Pipe / Tapered Frustum / Pointed Cone
							if msb == 0 then
								a0 = ctx
								invoke bb.reset
								t0 = mem64[nid]
								mem64[ctx + StepAnalyticCtx.stage_nid] = t0
								a0 = ctx
								invoke _step_try_revolved
								msb = r0
							end

							// D: Exact Coplanar Polyhedron Merging (PLANE + FACE_OUTER_BOUND / FACE_BOUND)
							if msb == 0 then
								a0 = ctx
								invoke bb.reset
								t0 = mem64[nid]
								mem64[ctx + StepAnalyticCtx.stage_nid] = t0
								a0 = ctx
								invoke _step_try_polyhedron
								msb = r0
							end

							// Atomic commit if lifted cleanly with zero staging errors
							if msb ~= 0 then
								a0 = ctx
								invoke bb.error
								if r0 ~= 0 then
									msb = 0
								else
									a0 = ctx
									invoke bb.len
									a2 := r0
									a0 = outb
									movi @a1, 4096
									a1 += ctx
									invoke bb.push_bytes
									t0 = mem64[ctx + StepAnalyticCtx.stage_nid]
									mem64[nid] = t0
								end
							end
						end

						a0 = ctx
						a1 = mem64[stack + frame.alloc_sz]
						invoke vm.free
					end
				end
			end

			r0 = msb
		end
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

							// Emit each non-empty mesh as MANIFOLD_SOLID_BREP (analytic B-Rep with atomic staging fallback to faceted)
							t0 = 0
							mem64[stack + frame.i] = t0
							while t0 <u cnt do
								t1 = t0
								t1 <<= 3
								a0 = mem64[arr + t1]
								a1 = t0
								a2 = outb
								addr_stack @a3, frame.next_id
								invoke _step_emit_part_analytic
								if r0 == 0 then
									t0 = mem64[stack + frame.i]
									t1 = t0
									t1 <<= 3
									a0 = mem64[arr + t1]
									a1 = t0
									a2 = outb
									addr_stack @a3, frame.next_id
									invoke _step_emit_part
								end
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
