// src/l6_io/codec/blend.asm — Layer 6: Native Blender 5.4.0 Alpha (.blend 504.13, v1 17B + LargeBHead8 & v0 12B)
//                             Source-Verified DNA Scene/Collection/Object/Mesh/Material/AttributeStorage Writer & Reader
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,edit_mesh}.asm, std/{mem,ds/bytebuf,os/vm}.asm
// Regions: rodata, text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64)
//
// Source-verified directly against Blender 5.4.0 Alpha (blender/source/blender/makesdna/, blenkernel/ & blenloader/):
//   - v1 Header (17 B): "BLENDER17-01v0504" + 32-byte LargeBHead8 { code:u32, sdna_nr:u32, old:u64, len:i64, nr:i64 }
//   - v0 Header (12 B): "BLENDER-v..." + 24-byte SmallBHead8 or 20-byte BHead4
//   - Native BHead scene hierarchy: GLOB (FileGlobal) -> SC (Scene) ->
//     DATA (embedded master Collection, ID_FLAG_EMBEDDED_DATA | COLLECTION_IS_MASTER) ->
//     DATA (CollectionObject list owned by SC) -> MA (Material) -> OB (Object) -> ME (Mesh) +
//     DATA (Material**, AttributeStorage {Attribute[], name strings, AttributeArray, position/.edge_verts/.corner_vert/.corner_edge},
//     legacy CustomData layers, int[] poly_offset_indices) -> DNA1 (SDNA) -> ENDB
//   - On-disk SDNA member names match makesdna static names (dna_rename_defs.h & DNA_attribute_types.h):
//     ListBase.{*first,*last}, AttributeStorage.{*dna_attributes,dna_attributes_num,_pad[4],*runtime},
//     Attribute.{*name,data_type,domain,storage_type,_pad[4],*data},
//     AttributeArray.{*data,*sharing_info,size,is_single,_pad[7]},
//     Mesh.{totvert,totedge,totpoly,totloop,*poly_offset_indices,attribute_storage,vdata,ldata},
//     Object.size[3], Library.name[1024], ID.name[258] (MAX_ID_NAME=258 in Blender 5.4).

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/edit_mesh.asm" as em
import "std/mem.hydro" as mem
import "std/ds/bytebuf.asm" as bb
import "std/os/vm.asm" as vm

BLEND_FMT_V0          = 0
BLEND_FMT_V1          = 1
BLEND_VERSION_504     = 504
BLEND_MINVER_500      = 500
BLEND_SUBVER_13       = 13

// Little-endian 4-char BHead codes (MAKE_ID2(c, d) = (d << 8) | c)
BLEND_CODE_GLOB       = 0x424F4C47          // "GLOB"
BLEND_CODE_SC         = 0x00004353          // "SC\0\0" (ID_SCE)
BLEND_CODE_GR         = 0x00005247          // "GR\0\0" (ID_GR, Collection)
BLEND_CODE_OB         = 0x0000424F          // "OB\0\0" (ID_OB, Object)
BLEND_CODE_ME         = 0x0000454D          // "ME\0\0" (ID_ME, Mesh)
BLEND_CODE_MA         = 0x0000414D          // "MA\0\0" (ID_MA, Material)
BLEND_CODE_DATA       = 0x41544144          // "DATA"
BLEND_CODE_DNA1       = 0x31414E44          // "DNA1"
BLEND_CODE_ENDB       = 0x42444E45          // "ENDB"

// Blender 5.4.0 DNA_ID.h, DNA_collection_types.h, DNA_object_types.h, DNA_customdata_types.h & BKE_attribute_enums.hh
ID_FLAG_EMBEDDED_DATA = 0x0400              // 1 << 10 (DNA_ID.h:796)
COLLECTION_IS_MASTER  = 0x20                // 1 << 5  (DNA_collection_types.h:71)
OB_MESH               = 1
CD_PROP_INT32         = 11
CD_PROP_FLOAT3        = 48
MAX_ID_NAME           = 258
MAX_CD_LAYER_NAME     = 68
ATTR_STORAGE_ARRAY    = 0                   // bke::AttrStorageType::Array  (BKE_attribute_enums.hh:21)
ATTR_TYPE_INT32       = 3                   // bke::AttrType::Int32         (BKE_attribute_enums.hh:30)
ATTR_TYPE_INT32_2D    = 4                   // bke::AttrType::Int32_2D      (BKE_attribute_enums.hh:31)
ATTR_TYPE_FLOAT3      = 7                   // bke::AttrType::Float3        (BKE_attribute_enums.hh:34)
ATTR_DOMAIN_POINT     = 0                   // bke::AttrDomain::Point       (BKE_attribute_enums.hh:45)
ATTR_DOMAIN_EDGE      = 1                   // bke::AttrDomain::Edge        (BKE_attribute_enums.hh:47)
ATTR_DOMAIN_CORNER    = 3                   // bke::AttrDomain::Corner      (BKE_attribute_enums.hh:51)

// Deterministic old_ptr address map for pointer-linked BHead blocks
PTR_GLOB              = 0x0000100000001000
PTR_SC                = 0x0000100000002000
PTR_GR                = 0x0000100000003000
PTR_MESH_BASE         = 0x0000100000010000
PTR_MESH_STRIDE       = 0x1000
assert PTR_MESH_STRIDE == 0x1000
PTR_OFF_COB           = 0x000
PTR_OFF_MA            = 0x100
PTR_OFF_OB            = 0x200
PTR_OFF_ME            = 0x300
PTR_OFF_MAT_ARR       = 0x400
PTR_OFF_VLAYER        = 0x500
PTR_OFF_POS           = 0x600
PTR_OFF_CLAYER        = 0x700
PTR_OFF_CORNER        = 0x800
PTR_OFF_FACEOFF       = 0x900
PTR_OFF_ATTRS         = 0xA00
PTR_OFF_NAME_POS      = 0xA80
PTR_OFF_ARR_POS       = 0xAC0
PTR_OFF_NAME_EDGE     = 0xB00
PTR_OFF_ARR_EDGE      = 0xB40
PTR_OFF_EDGE_VERTS    = 0xB80
PTR_OFF_NAME_CV       = 0xC00
PTR_OFF_ARR_CV        = 0xC40
PTR_OFF_NAME_CE       = 0xC80
PTR_OFF_ARR_CE        = 0xCC0
PTR_OFF_CORNER_EDGE   = 0xD00

// IEEE-754 constants for sRGB <-> Linear PBR conversion & identity transforms
BLEND_F32_ONE         = 0x3F800000          // 1.0f
BLEND_F64_255         = 0x406FE00000000000  // 255.0
BLEND_F64_65535       = 0x40EFFFE000000000  // 65535.0
BLEND_F64_SRGB_TH     = 0x3FA4B5DCC63F1412  // 0.04045
BLEND_F64_LIN_TH      = 0x3F69A5C37387B719  // 0.0031308
BLEND_F64_SLOPE       = 0x4029D70A3D70A3D7  // 12.92
BLEND_F64_SRGB_A      = 0x3FAC28F5C28F5C29  // 0.055
BLEND_F64_SRGB_A1     = 0x3FF0E147AE147AE1  // 1.055
BLEND_F64_GAMMA       = 0x4003333333333333  // 2.4
BLEND_F64_INV_GAMMA   = 0x3FDAAAAAAAAAAAAB  // 1.0 / 2.4

// SDNA struct indices emitted in our DNA1 block (index 0 MUST be Link / SDNA_RAW_DATA_STRUCT_INDEX)
enum SdnaIndex
	LINK = 0
	LISTBASE
	ID
	LIBRARY
	FILEGLOBAL
	CUSTOMDATA_LAYER
	CUSTOMDATA
	ATTRIBUTE_ARRAY
	ATTRIBUTE
	ATTRIBUTE_STORAGE
	MATERIAL
	MESH
	OBJECT
	COLLECTION_OBJECT
	COLLECTION
	SCENE
	VEC3F
	MINT_PROP
end
SDNA_STRUCT_COUNT     = 18

// ---- Parsed .blend File Header (32 B) ----
struct BlendHeaderInfo, layout=c
	format_ver:   u32                       // +0   0 = v0 (12B), 1 = v1 (17B)
	file_version: u32                       // +4   e.g. 504 (Blender 5.4)
	ptr_size:     u32                       // +8   4 or 8
	header_size:  u32                       // +12  12 or 17
	bhead_size:   u32                       // +16  20 (BHead4), 24 (SmallBHead8), 32 (LargeBHead8)
	little_end:   u32                       // +20  1 = little-endian, 0 = big-endian
	sdna_structs: u32                       // +24  parsed STRC count (if scanned)
	block_count:  u32                       // +28  total BHead blocks before ENDB
end
assert BlendHeaderInfo.SIZE == 32

// ---- LargeBHead8 (32 B, exact Blender 5.4.0 layout!) ----
struct LargeBHead8, layout=c
	code:    u32                            // +0
	sdna_nr: u32                            // +4
	old_ptr: u64                            // +8
	len:     u64                            // +16  i64 byte length
	nr:      u64                            // +24  i64 struct count
end
assert LargeBHead8.SIZE == 32

// ---- Internal Decoded BHead View (40 B) ----
struct BHeadView, layout=c
	code:    u32                            // +0
	sdna_nr: u32                            // +4
	old_ptr: u64                            // +8
	len:     u64                            // +16
	nr:      u64                            // +24
	payload: u64                            // +32  *u8 into file buffer
end
assert BHeadView.SIZE == 40

// ---- Source-Verified Blender 5.4.0 Native DNA Struct Layouts ----

struct BlendListBase, layout=c
	first: u64                              // +0   void *first
	last:  u64                              // +8   void *last
end
assert BlendListBase.SIZE == 16

struct BlendID, layout=c
	next:    u64                            // +0   void *next
	prev:    u64                            // +8   void *prev
	name:    u8[258]                        // +16  char name[258] (MAX_ID_NAME = 258 in 5.4)
	flag:    u16                            // +274 short flag
	tag:     u32                            // +276 int tag
	us:      u32                            // +280 int us
	icon_id: u32                            // +284 int icon_id
end
assert BlendID.SIZE == 288

struct BlendFileGlobal, layout=c
	subvstr:       u8[4]                    // +0   char subvstr[4] ("0013")
	subversion:    u16                      // +4   short subversion (13)
	minversion:    u16                      // +6   short minversion (500)
	minsubversion: u16                      // +8   short minsubversion (0)
	_pad:          u8[6]                    // +10  char _pad[6]
	curscene:      u64                      // +16  Scene *curscene
	fileflags:     u32                      // +24  int fileflags
	globalf:       u32                      // +28  int globalf
end
assert BlendFileGlobal.SIZE == 32

struct BlendCustomDataLayer, layout=c
	type:       u32                         // +0   int type (CD_PROP_FLOAT3=48, CD_PROP_INT32=11)
	offset:     u32                         // +4   int offset
	flag:       u32                         // +8   int flag
	active:     u32                         // +12  int active
	active_rnd: u32                         // +16  int active_rnd
	uid:        u32                         // +20  int uid
	name:       u8[68]                      // +24  char name[68] (MAX_CUSTOMDATA_LAYER_NAME = 68)
	_pad1:      u8[4]                       // +92  char _pad1[4]
	data:       u64                         // +96  void *data
end
assert BlendCustomDataLayer.SIZE == 104

struct BlendCustomData, layout=c
	layers:   u64                           // +0   CustomDataLayer *layers
	totlayer: u32                           // +8   int totlayer
	maxlayer: u32                           // +12  int maxlayer
	totsize:  u32                           // +16  int totsize
	_pad0:    u32                           // +20  int _pad0
end
assert BlendCustomData.SIZE == 24

// Exact DNA_attribute_types.h:23-36 struct AttributeArray (32 B)
struct BlendAttributeArray, layout=c
	data:         u64                       // +0   void *data
	sharing_info: u64                       // +8   const ImplicitSharingInfoHandle *sharing_info
	size:         u64                       // +16  int64_t size
	is_single:    u8                        // +24  int8_t is_single
	_pad:         u8[7]                     // +25  char _pad[7]
end
assert BlendAttributeArray.SIZE == 32

// Exact DNA_attribute_types.h:45-57 struct Attribute (24 B)
struct BlendAttribute, layout=c
	name:         u64                       // +0   const char *name
	data_type:    u16                       // +8   int16_t data_type (bke::AttrType)
	domain:       u8                        // +10  int8_t domain (bke::AttrDomain)
	storage_type: u8                        // +11  int8_t storage_type (bke::AttrStorageType)
	_pad:         u8[4]                     // +12  char _pad[4]
	data:         u64                       // +16  void *data (AttributeArray*)
end
assert BlendAttribute.SIZE == 24

// Exact DNA_attribute_types.h:63-76 struct AttributeStorage (24 B)
struct BlendAttributeStorage, layout=c
	dna_attributes:     u64                 // +0   Attribute *dna_attributes
	dna_attributes_num: u32                 // +8   int dna_attributes_num
	_pad:               u8[4]               // +12  char _pad[4]
	runtime:            u64                 // +16  AttributeStorageRuntime *runtime
end
assert BlendAttributeStorage.SIZE == 24

struct BlendMaterial, layout=c
	id:        u8[288]                      // +0   ID id
	r:         u32                          // +288 float r (linear)
	g:         u32                          // +292 float g (linear)
	b:         u32                          // +296 float b (linear)
	a:         u32                          // +300 float a (linear)
	roughness: u32                          // +304 float roughness
	metallic:  u32                          // +308 float metallic
end
assert BlendMaterial.SIZE == 312

struct BlendMesh, layout=c
	id:                  u8[288]            // +0   ID id
	mat:                 u64                // +288 Material **mat
	totvert:             u32                // +296 int totvert (C++ verts_num)
	totedge:             u32                // +300 int totedge (C++ edges_num)
	totpoly:             u32                // +304 int totpoly (C++ faces_num)
	totloop:             u32                // +308 int totloop (C++ corners_num)
	poly_offset_indices: u64                // +312 int *poly_offset_indices (C++ face_offset_indices)
	attribute_storage:   u8[24]             // +320 AttributeStorage attribute_storage
	vdata:               u8[24]             // +344 CustomData vdata (C++ vert_data)
	ldata:               u8[24]             // +368 CustomData ldata (C++ corner_data)
	totcol:              u16                // +392 short totcol
	_pad:                u8[6]              // +394 char _pad[6]
end
assert BlendMesh.SIZE == 400

struct BlendObject, layout=c
	id:        u8[288]                      // +0   ID id
	type:      u16                          // +288 short type (OB_MESH = 1)
	_pad0:     u8[6]                        // +290 char _pad0[6]
	data:      u64                          // +296 ID *data
	mat:       u64                          // +304 Material **mat
	totcol:    u32                          // +312 int totcol
	actcol:    u32                          // +316 int actcol
	loc:       u32[3]                       // +320 float loc[3]
	size:      u32[3]                       // +332 float size[3] (C++ scale[3])
	rot:       u32[3]                       // +344 float rot[3]
	_pad1:     u8[4]                        // +356 char _pad1[4]
	parentinv: u32[16]                      // +360 float parentinv[4][4]
	constinv:  u32[16]                      // +424 float constinv[4][4]
end
assert BlendObject.SIZE == 488

struct BlendCollectionObject, layout=c
	next: u64                               // +0   CollectionObject *next
	prev: u64                               // +8   CollectionObject *prev
	ob:   u64                               // +16  Object *ob
end
assert BlendCollectionObject.SIZE == 24

struct BlendCollection, layout=c
	id:       u8[288]                       // +0   ID id
	owner_id: u64                           // +288 ID *owner_id
	gobject:  u8[16]                        // +296 ListBase gobject
	flag:     u8                            // +312 uchar flag (COLLECTION_IS_MASTER = 1 << 5)
	_pad:     u8[7]                         // +313 char _pad[7]
end
assert BlendCollection.SIZE == 320

struct BlendScene, layout=c
	id:                u8[288]              // +0   ID id
	master_collection: u64                  // +288 Collection *master_collection
end
assert BlendScene.SIZE == 296

// ---- Public Contracts ----

// blend_write_meshes(arg0=**EditMesh meshes, arg1=mcnt, arg2=*bb.ByteBuf out_bb) -> ret0=REGI_OK|err
contract write_meshes
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

// blend_parse_header(arg0=*u8 data, arg1=len, arg2=*BlendHeaderInfo out_info) -> ret0=REGI_OK|err
contract parse_header
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

// blend_read_meshes(arg0=*u8 data, arg1=len, arg2=*EditMesh out_meshes, arg3=max_meshes, arg4=*BlendHeaderInfo opt_info) -> ret0=mesh_count_or_neg_err
contract read_meshes
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

// ---- Private Helper Contracts ----

contract _blend_push_bhead
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract _blend_fmt_id_name
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 128
	stack_net 0
end

contract _blend_srgb_u8_to_lin_f32
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

contract _blend_lin_f32_to_srgb_u8
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

contract _blend_unorm_to_f32
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract _blend_f32_to_unorm
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

contract _blend_build_edges
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 256
	stack_net 0
end

contract _blend_read_bhead
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract _blend_parse_dna1_strc
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract _blend_find_id_old_ptr
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

contract _blend_find_data_old_ptr
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile_gp, flags
	stack_max 192
	stack_net 0
end

region rodata

s_blend_hdr_v1:
	byte "BLENDER17-01v0504"                // exact 17 B Blender 5.4.0 v1 header!

s_blend_magic:
	byte "BLENDER"

s_subv_0013:
	byte "0013"

s_id_scene:
	byte "SCScene", 0

s_id_coll:
	byte "GRCollection", 0

s_pfx_ma:
	byte "MAMat_"

s_pfx_ob:
	byte "OBPart_"

s_pfx_me:
	byte "MEPart_"

s_cd_position:
	byte "position", 0

s_cd_edge_verts:
	byte ".edge_verts", 0

s_cd_corner_vert:
	byte ".corner_vert", 0

s_cd_corner_edge:
	byte ".corner_edge", 0

	// Exact 4-byte aligned self-describing Blender 5.4.0 SDNA schema (NAME / TYPE / TLEN / STRC)
	// Verified against Blender 5.4.0 DNA_genfile.h, dna_genfile.cc & DNA_attribute_types.h:
	//   - Types 0..12 match builtin_sdna_types / eSDNA_Type indices exactly (char..int8_t)
	//   - Struct 0 = Link (SDNA_RAW_DATA_STRUCT_INDEX)
	//   - ListBase has 2 pointer fields & TLEN=16 -> pointer_size = 8
	//   - AttributeArray, Attribute, AttributeStorage embedded in Mesh.attribute_storage
	//   - Every struct's member sizes sum EXACTLY to TLEN[type] (sdna_struct_size_check)
s_sdna_blob:
	byte "SDNA"

	// NAME: 75 field names (616 B, exact multiple of 4)
	byte "NAME"
	dword 75
	byte "*next", 0                         // 0
	byte "*prev", 0                         // 1
	byte "*first", 0                        // 2
	byte "*last", 0                         // 3
	byte "name[258]", 0                     // 4
	byte "flag", 0                          // 5
	byte "tag", 0                           // 6
	byte "us", 0                            // 7
	byte "icon_id", 0                       // 8
	byte "id", 0                            // 9
	byte "name[1024]", 0                    // 10
	byte "_pad[6]", 0                       // 11
	byte "subvstr[4]", 0                    // 12
	byte "subversion", 0                    // 13
	byte "minversion", 0                    // 14
	byte "minsubversion", 0                 // 15
	byte "*curscene", 0                     // 16
	byte "fileflags", 0                     // 17
	byte "globalf", 0                       // 18
	byte "type", 0                          // 19
	byte "offset", 0                        // 20
	byte "active", 0                        // 21
	byte "active_rnd", 0                    // 22
	byte "uid", 0                           // 23
	byte "name[68]", 0                      // 24
	byte "_pad1[4]", 0                      // 25
	byte "*data", 0                         // 26
	byte "*layers", 0                       // 27
	byte "totlayer", 0                      // 28
	byte "maxlayer", 0                      // 29
	byte "totsize", 0                       // 30
	byte "_pad0", 0                         // 31
	byte "r", 0                             // 32
	byte "g", 0                             // 33
	byte "b", 0                             // 34
	byte "a", 0                             // 35
	byte "roughness", 0                     // 36
	byte "metallic", 0                      // 37
	byte "**mat", 0                         // 38
	byte "totvert", 0                       // 39
	byte "totedge", 0                       // 40
	byte "totpoly", 0                       // 41
	byte "totloop", 0                       // 42
	byte "*poly_offset_indices", 0          // 43
	byte "vdata", 0                         // 44
	byte "ldata", 0                         // 45
	byte "totcol", 0                        // 46
	byte "_pad0[6]", 0                      // 47
	byte "actcol", 0                        // 48
	byte "loc[3]", 0                        // 49
	byte "size[3]", 0                       // 50
	byte "rot[3]", 0                        // 51
	byte "parentinv[4][4]", 0               // 52
	byte "constinv[4][4]", 0                // 53
	byte "*ob", 0                           // 54
	byte "*owner_id", 0                     // 55
	byte "gobject", 0                       // 56
	byte "*master_collection", 0            // 57
	byte "x", 0                             // 58
	byte "y", 0                             // 59
	byte "z", 0                             // 60
	byte "i", 0                             // 61
	byte "*sharing_info", 0                 // 62
	byte "size", 0                          // 63
	byte "is_single", 0                     // 64
	byte "_pad[7]", 0                       // 65
	byte "*name", 0                         // 66
	byte "data_type", 0                     // 67
	byte "domain", 0                        // 68
	byte "storage_type", 0                  // 69
	byte "_pad[4]", 0                       // 70
	byte "*dna_attributes", 0               // 71
	byte "dna_attributes_num", 0            // 72
	byte "*runtime", 0                      // 73
	byte "attribute_storage", 0             // 74

	// TYPE: 31 types (13 builtins matching eSDNA_Type 0..12 + 18 structs; 260 B, exact multiple of 4)
	byte "TYPE"
	dword 31
	byte "char", 0                          // 0   SDNA_TYPE_CHAR
	byte "uchar", 0                         // 1   SDNA_TYPE_UCHAR
	byte "short", 0                         // 2   SDNA_TYPE_SHORT
	byte "ushort", 0                        // 3   SDNA_TYPE_USHORT
	byte "int", 0                           // 4   SDNA_TYPE_INT
	byte "long", 0                          // 5   SDNA_TYPE_LONG
	byte "ulong", 0                         // 6   SDNA_TYPE_ULONG
	byte "float", 0                         // 7   SDNA_TYPE_FLOAT
	byte "double", 0                        // 8   SDNA_TYPE_DOUBLE
	byte "int64_t", 0                       // 9   SDNA_TYPE_INT64
	byte "uint64_t", 0                      // 10  SDNA_TYPE_UINT64
	byte "void", 0                          // 11  SDNA_TYPE_VOID
	byte "int8_t", 0                        // 12  SDNA_TYPE_INT8
	byte "Link", 0                          // 13  (STRC 0)
	byte "ListBase", 0                      // 14  (STRC 1)
	byte "ID", 0                            // 15  (STRC 2)
	byte "Library", 0                       // 16  (STRC 3)
	byte "FileGlobal", 0                    // 17  (STRC 4)
	byte "CustomDataLayer", 0               // 18  (STRC 5)
	byte "CustomData", 0                    // 19  (STRC 6)
	byte "AttributeArray", 0                // 20  (STRC 7)
	byte "Attribute", 0                     // 21  (STRC 8)
	byte "AttributeStorage", 0              // 22  (STRC 9)
	byte "Material", 0                      // 23  (STRC 10)
	byte "Mesh", 0                          // 24  (STRC 11)
	byte "Object", 0                        // 25  (STRC 12)
	byte "CollectionObject", 0              // 26  (STRC 13)
	byte "Collection", 0                    // 27  (STRC 14)
	byte "Scene", 0                         // 28  (STRC 15)
	byte "vec3f", 0                         // 29  (STRC 16)
	byte "MIntProperty", 0                  // 30  (STRC 17)

	// TLEN: 31 x u16 = 62 B + 2 pad B = 64 B (multiple of 4)
	byte "TLEN"
	word 1, 1, 2, 2, 4, 4, 4, 4, 8, 8, 8, 0, 1
	word 16, 16, 288, 1320, 32, 104, 24, 32, 24, 24, 312, 400, 488, 24, 320, 296, 12, 4
	word 0                                  // 2 pad bytes -> 64 B (4-byte aligned)

	// STRC: 18 structs (each entry = 2 + 2*fields words = multiple of 4 B)
	byte "STRC"
	dword 18
	// 0: Link (type 13, 2 fields, 16 B)
	word 13, 2, 13, 0, 13, 1
	// 1: ListBase (type 14, 2 fields, 16 B)
	word 14, 2, 11, 2, 11, 3
	// 2: ID (type 15, 7 fields, 288 B)
	word 15, 7, 11, 0, 11, 1, 0, 4, 2, 5, 4, 6, 4, 7, 4, 8
	// 3: Library (type 16, 4 fields, 1320 B)
	word 16, 4, 15, 9, 0, 10, 3, 5, 0, 11
	// 4: FileGlobal (type 17, 8 fields, 32 B)
	word 17, 8, 0, 12, 2, 13, 2, 14, 2, 15, 0, 11, 28, 16, 4, 17, 4, 18
	// 5: CustomDataLayer (type 18, 9 fields, 104 B)
	word 18, 9, 4, 19, 4, 20, 4, 5, 4, 21, 4, 22, 4, 23, 0, 24, 0, 25, 11, 26
	// 6: CustomData (type 19, 5 fields, 24 B)
	word 19, 5, 18, 27, 4, 28, 4, 29, 4, 30, 4, 31
	// 7: AttributeArray (type 20, 5 fields, 32 B)
	word 20, 5, 11, 26, 11, 62, 9, 63, 12, 64, 0, 65
	// 8: Attribute (type 21, 6 fields, 24 B)
	word 21, 6, 0, 66, 2, 67, 12, 68, 12, 69, 0, 70, 11, 26
	// 9: AttributeStorage (type 22, 4 fields, 24 B)
	word 22, 4, 21, 71, 4, 72, 0, 70, 11, 73
	// 10: Material (type 23, 7 fields, 312 B)
	word 23, 7, 15, 9, 7, 32, 7, 33, 7, 34, 7, 35, 7, 36, 7, 37
	// 11: Mesh (type 24, 12 fields, 400 B)
	word 24, 12, 15, 9, 23, 38, 4, 39, 4, 40, 4, 41, 4, 42, 4, 43, 22, 74, 19, 44, 19, 45, 2, 46, 0, 11
	// 12: Object (type 25, 13 fields, 488 B)
	word 25, 13, 15, 9, 2, 19, 0, 47, 15, 26, 23, 38, 4, 46, 4, 48, 7, 49, 7, 50, 7, 51, 0, 25, 7, 52, 7, 53
	// 13: CollectionObject (type 26, 3 fields, 24 B)
	word 26, 3, 26, 0, 26, 1, 25, 54
	// 14: Collection (type 27, 5 fields, 320 B)
	word 27, 5, 15, 9, 15, 55, 14, 56, 1, 5, 0, 65
	// 15: Scene (type 28, 2 fields, 296 B)
	word 28, 2, 15, 9, 27, 57
	// 16: vec3f (type 29, 3 fields, 12 B)
	word 29, 3, 7, 58, 7, 59, 7, 60
	// 17: MIntProperty (type 30, 1 field, 4 B)
	word 30, 1, 4, 61
s_sdna_blob_end:
end

region text

// ============================================================================
// Private Helpers
// ============================================================================

// _blend_push_bhead(arg0=*ByteBuf outb, arg1=code, arg2=sdna_nr, arg3=old_ptr, arg4=len, arg5=nr)
align 4
_blend_push_bhead:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let t0 @ abi.t0

		frame save abi.lr, locals(bh: u8[32]), align 16
			addr_stack @t0, frame.bh
			mem32[t0 + LargeBHead8.code] = a1:32
			mem32[t0 + LargeBHead8.sdna_nr] = a2:32
			mem64[t0 + LargeBHead8.old_ptr] = a3
			mem64[t0 + LargeBHead8.len] = a4
			mem64[t0 + LargeBHead8.nr] = a5

			a1 = t0
			a2 = LargeBHead8.SIZE
			invoke bb.push_bytes
		end
		ret
	end

// _blend_fmt_id_name(arg0=*u8 dst, arg1=*u8 prefix, arg2=prefix_len, arg3=idx)
// Writes prefix + decimal idx + '\0' into dst (caller guarantees dst has >= prefix_len + 21 bytes).
align 4
_blend_fmt_id_name:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(digs: u8[24]), align 16
			let dst @ abi.s0, plen @ abi.s1, val @ abi.s2
			dst = a0
			plen = a2
			val = a3

			// Copy prefix
			invoke mem.copy

			// Extract decimal digits in reverse
			addr_stack @a0, frame.digs
			a1 = 0
			if val == 0 then
				t0 = '0'
				mem8[a0] = t0
				a1 = 1
			else
				while val >u 0 do
					// Exact Hacker's Delight div/mod 10 for u64 < 2^62
					a2 = val
					a2 >>= 1
					t0 = val
					t0 >>= 2
					a2 += t0
					t0 = a2
					t0 >>= 4
					a2 += t0
					t0 = a2
					t0 >>= 8
					a2 += t0
					t0 = a2
					t0 >>= 16
					a2 += t0
					t0 = a2
					t0 >>= 32
					a2 += t0
					a2 >>= 3
					t0 = 10
					t1 = a2
					t1 *= t0
					t0 = val
					t0 -= t1
					if t0 >=u 10 then
						a2 += 1
						t0 -= 10
					end
					t0 += '0'
					mem8[a0 + a1] = t0
					a1 += 1
					val = a2
				end
			end

			// Copy digits forward after prefix and NUL-terminate
			a2 = dst
			a2 += plen
			t0 = 0
			while a1 >u 0 do
				a1 -= 1
				t1 = mem8[a0 + a1]
				mem8[a2 + t0] = t1
				t0 += 1
			end
			t1 = 0
			mem8[a2 + t0] = t1
		end
		ret
	end

// _blend_srgb_u8_to_lin_f32(arg0=u8_val) -> ret0=f32_bits (IEC 61966-2-1)
align 4
_blend_srgb_u8_to_lin_f32:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, align 16
			let c @ abi.s0
			a0 &= 0xFF
			if a0 == 0 then
				r0 = 0
			elseif a0 == 255 then
				movi @r0, BLEND_F32_ONE
			else
				invoke fm.from_i64
				a0 := r0
				movi @a1, BLEND_F64_255
				invoke fm.div
				c = r0

				a0 = c
				movi @a1, BLEND_F64_SRGB_TH
				invoke fm.cmp_le
				if r0 ~= 0 then
					a0 = c
					movi @a1, BLEND_F64_SLOPE
					invoke fm.div
				else
					a0 = c
					movi @a1, BLEND_F64_SRGB_A
					invoke fm.add
					a0 := r0
					movi @a1, BLEND_F64_SRGB_A1
					invoke fm.div
					a0 := r0
					invoke fm.log
					a0 := r0
					movi @a1, BLEND_F64_GAMMA
					invoke fm.mul
					a0 := r0
					invoke fm.exp
				end
				a0 := r0
				invoke fm.to_f32
			end
		end
		ret
	end

// _blend_f32_to_unorm(arg0=f32_bits, arg1=scale_f64, arg2=max_u64) -> ret0=u64(0..max_u64)
align 4
_blend_f32_to_unorm:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, abi.s1, align 16
			let sc @ abi.s0, mx @ abi.s1
			sc = a1
			mx = a2

			invoke fm.from_f32
			a0 := r0
			a1 = fm.F64_ZERO
			invoke fm.max
			a0 := r0
			movi @a1, fm.F64_ONE
			invoke fm.min
			a0 := r0
			a1 = sc
			invoke fm.mul
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.add
			a0 := r0
			invoke fm.to_i64_trunc
			if r0 <s 0 then
				r0 = 0
			elseif r0 >u mx then
				r0 = mx
			end
		end
		ret
	end

// _blend_lin_f32_to_srgb_u8(arg0=f32_bits) -> ret0=u64(0..255)
align 4
_blend_lin_f32_to_srgb_u8:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, align 16
			let x @ abi.s0
			invoke fm.from_f32
			a0 := r0
			a1 = fm.F64_ZERO
			invoke fm.max
			a0 := r0
			movi @a1, fm.F64_ONE
			invoke fm.min
			x = r0

			a0 = x
			movi @a1, BLEND_F64_LIN_TH
			invoke fm.cmp_le
			if r0 ~= 0 then
				a0 = x
				movi @a1, BLEND_F64_SLOPE
				invoke fm.mul
			else
				a0 = x
				invoke fm.log
				a0 := r0
				movi @a1, BLEND_F64_INV_GAMMA
				invoke fm.mul
				a0 := r0
				invoke fm.exp
				a0 := r0
				movi @a1, BLEND_F64_SRGB_A1
				invoke fm.mul
				a0 := r0
				movi @a1, BLEND_F64_SRGB_A
				invoke fm.sub
			end

			a0 := r0
			movi @a1, BLEND_F64_255
			invoke fm.mul
			a0 := r0
			movi @a1, fm.F64_HALF
			invoke fm.add
			a0 := r0
			invoke fm.to_i64_trunc
			if r0 <s 0 then
				r0 = 0
			elseif r0 >u 255 then
				r0 = 255
			end
		end
		ret
	end

// _blend_unorm_to_f32(arg0=val_u64, arg1=denom_f64) -> ret0=f32_bits
align 4
_blend_unorm_to_f32:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0

		frame save abi.lr, abi.s0, align 16
			let denom @ abi.s0
			denom = a1
			if a0 == 0 then
				r0 = 0
			else
				invoke fm.from_i64
				a0 := r0
				a1 = denom
				invoke fm.div
				a0 := r0
				invoke fm.to_f32
			end
		end
		ret
	end

// _blend_build_edges(arg0=*EditMesh mp, arg1=*u64 out_ev_ptr, arg2=*u64 out_ce_ptr, arg3=*u64 out_alloc_sz) -> ret0=ec_or_neg_err
// Deduplicates all triangle edges in O(tc) via an open-addressed power-of-2 hash table (load <= 0.5).
// Allocates a single vm.alloc_rw buffer: [edge_verts: u32[2][3*tc], corner_edges: u32[3*tc], ht_keys: u64[cap], ht_vals: u32[cap]].
// Caller frees *out_ev_ptr with size *out_alloc_sz via vm.free when *out_alloc_sz > 0.
align 4
_blend_build_edges:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, abi.s5, locals(mp_p: u64, o_ev: u64, o_ce: u64, o_sz: u64, tc: u64, mask: u64, htk: u64, htv: u64, fi: u64, j: u64, v0: u64, v1: u64, v2: u64, alloc_sz: u64), align 16
			let base @ abi.s0, ce @ abi.s1, ec @ abi.s2, key @ abi.s3, va @ abi.s4, vb @ abi.s5
			mem64[stack + frame.mp_p] = a0
			mem64[stack + frame.o_ev] = a1
			mem64[stack + frame.o_ce] = a2
			mem64[stack + frame.o_sz] = a3
			t0 = 0
			mem64[a1 + 0] = t0
			mem64[a2 + 0] = t0
			mem64[a3 + 0] = t0

			t0 = mem32[a0 + abi0.EditMesh.tri_count]
			mem64[stack + frame.tc] = t0
			if t0 == 0 then
				r0 = 0
			else
				// cap = next_pow2(tc * 6), min 16
				a1 = 6
				a1 *= t0
				a2 = 16
				while a2 <u a1 do
					a2 <<= 1
				end
				t1 = a2
				t1 -= 1
				mem64[stack + frame.mask] = t1

				// Layout offsets: ev=0, ce=tc*24, htk=align8(tc*36), htv=htk+cap*8, total=htv+cap*4
				a3 = 24
				a3 *= t0
				ce = a3                             // temporarily holds ce_off
				a4 = 36
				a4 *= t0
				a4 += 7
				a4 &= -8
				mem64[stack + frame.htk] = a4       // temporarily holds k_off
				a5 = a2
				a5 <<= 3
				a5 += a4
				mem64[stack + frame.htv] = a5       // temporarily holds v_off
				t1 = a2
				t1 <<= 2
				a0 = a5
				a0 += t1
				mem64[stack + frame.alloc_sz] = a0
				invoke vm.alloc_rw
				if r0 == 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					base = r0
					ce += base
					t0 = mem64[stack + frame.htk]
					t0 += base
					mem64[stack + frame.htk] = t0
					t0 = mem64[stack + frame.htv]
					t0 += base
					mem64[stack + frame.htv] = t0

					ec = 0
					t0 = 0
					mem64[stack + frame.fi] = t0
					t1 = mem64[stack + frame.tc]
					while t0 <u t1 do
						a0 = mem64[stack + frame.mp_p]
						a1 = t0
						a1 <<= 2
						a2 = mem64[a0 + abi0.EditMesh.tris_i0]
						a2 = mem32[a2 + a1]
						mem64[stack + frame.v0] = a2
						a2 = mem64[a0 + abi0.EditMesh.tris_i1]
						a2 = mem32[a2 + a1]
						mem64[stack + frame.v1] = a2
						a2 = mem64[a0 + abi0.EditMesh.tris_i2]
						a2 = mem32[a2 + a1]
						mem64[stack + frame.v2] = a2

						t0 = 0
						mem64[stack + frame.j] = t0
						while t0 <u 3 do
							if t0 == 0 then
								va = mem64[stack + frame.v0]
								vb = mem64[stack + frame.v1]
							elseif t0 == 1 then
								va = mem64[stack + frame.v1]
								vb = mem64[stack + frame.v2]
							else
								va = mem64[stack + frame.v2]
								vb = mem64[stack + frame.v0]
							end
							if va >u vb then
								t1 = va
								va = vb
								vb = t1
							end
							key = va
							key <<= 32
							key |= vb
							key += 1

							// Fibonacci hash: ((key * 0x9E3779B97F4A7C15) >> 32) & mask
							movi @a0, 0x9E3779B97F4A7C15
							a0 *= key
							a0 >>= 32
							a1 = mem64[stack + frame.mask]
							a0 &= a1

							a2 = mem64[stack + frame.htk]
							a3 = mem64[stack + frame.htv]
							a5 = 0
							repeat
								a4 = a0
								a4 <<= 3
								t1 = mem64[a2 + a4]
								if t1 == 0 then
									mem64[a2 + a4] = key
									a4 = a0
									a4 <<= 2
									mem32[a3 + a4] = ec:32
									a5 = ec
									a5 <<= 3
									a5 += base
									mem32[a5 + 0] = va:32
									mem32[a5 + 4] = vb:32
									a5 = ec
									ec += 1
									break
								elseif t1 == key then
									a4 = a0
									a4 <<= 2
									a5 = mem32[a3 + a4]
									break
								end
								a0 += 1
								a0 &= a1
							until a2 == 0

							// corner_edges[fi * 3 + j] = eidx (in a5)
							t0 = mem64[stack + frame.fi]
							a0 = 3
							t0 *= a0
							t1 = mem64[stack + frame.j]
							t0 += t1
							t0 <<= 2
							mem32[ce + t0] = a5:32

							t0 = mem64[stack + frame.j]
							t0 += 1
							mem64[stack + frame.j] = t0
						end

						t0 = mem64[stack + frame.fi]
						t0 += 1
						mem64[stack + frame.fi] = t0
						t1 = mem64[stack + frame.tc]
					end

					a1 = mem64[stack + frame.o_ev]
					mem64[a1 + 0] = base
					a2 = mem64[stack + frame.o_ce]
					mem64[a2 + 0] = ce
					a3 = mem64[stack + frame.o_sz]
					t0 = mem64[stack + frame.alloc_sz]
					mem64[a3 + 0] = t0
					r0 = ec
				end
			end
		end
		ret
	end

// _blend_parse_dna1_strc(arg0=*u8 pp, arg1=dnalen) -> ret0=sdna_structs_or_0
// Structurally walks SDNA -> NAME -> TYPE -> TLEN -> STRC with strict bounds checks (zero raw scan).
align 4
_blend_parse_dna1_strc:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		a5 = 0
		if a1 >=u 16 then
			t0 = mem32[a0 + 0]
			movi @t1, 0x414E4453                    // "SDNA"
			if t0 == t1 then
				a2 = 4                              // pos = 4
				t0 = mem32[a0 + a2]
				movi @t1, 0x454D414E                // "NAME"
				if t0 == t1 then
					a2 += 4
					a3 = mem32[a0 + a2]             // n_names
					a2 += 4
					if a3 <=u a1 then
						// Skip n_names NUL-terminated strings
						a4 = 1                      // ok = 1
						while a3 >u 0 do
							repeat
								if a2 >=u a1 then
									a4 = 0
									break
								end
								t0 = mem8[a0 + a2]
								a2 += 1
								if t0 == 0 then
									break
								end
							until a4 == 0
							if a4 == 0 then
								break
							end
							a3 -= 1
						end
						// 4-byte align
						a2 += 3
						a2 &= -4

						// TYPE section
						if a4 ~= 0 then
							if a2 <=u a1 then
								t0 = a1
								t0 -= a2
								if t0 >=u 8 then
									t0 = mem32[a0 + a2]
									movi @t1, 0x45505954 // "TYPE"
									if t0 == t1 then
										a2 += 4
										a3 = mem32[a0 + a2] // n_types
										a2 += 4
										if a3 <=u a1 then
											a4 = a3 // a4 = n_types (preserved across string skip!)
											a5 = 1
											while a3 >u 0 do
												repeat
													if a2 >=u a1 then
														a5 = 0
														break
													end
													t0 = mem8[a0 + a2]
													a2 += 1
													if t0 == 0 then
														break
													end
												until a5 == 0
												if a5 == 0 then
													break
												end
												a3 -= 1
											end
											if a5 ~= 0 then
												a5 = 0
												a2 += 3
												a2 &= -4
												// TLEN section
												if a2 <=u a1 then
													t0 = a1
													t0 -= a2
													if t0 >=u 4 then
														t0 = mem32[a0 + a2]
														movi @t1, 0x4E454C54 // "TLEN"
														if t0 == t1 then
															a2 += 4
															a4 <<= 1 // n_types * 2
															t0 = a1
															t0 -= a2
															if a4 <=u t0 then
																a2 += a4
																a2 += 3
																a2 &= -4
																// STRC section
																if a2 <=u a1 then
																	t0 = a1
																	t0 -= a2
																	if t0 >=u 8 then
																		t0 = mem32[a0 + a2]
																		movi @t1, 0x43525453 // "STRC"
																		if t0 == t1 then
																			a2 += 4
																			a5 = mem32[a0 + a2]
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
		end
		r0 = a5
		ret
	end

// _blend_read_bhead(arg0=*u8 dp, arg1=dlen, arg2=off, arg3=bhead_size, arg4=*BHeadView out_v) -> ret0=next_off_or_neg_err
align 4
_blend_read_bhead:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		if a2 >u a1 then
			r0 = abi0.REGI_ERR_INVAL
		else
			t0 = a1
			t0 -= a2
			if a3 >u t0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				t0 = a0
				t0 += a2

				// code (u32 at +0)
				t1 = mem32[t0 + 0]
				mem32[a4 + BHeadView.code] = t1:32

				if a3 == 32 then
					// LargeBHead8: code:0, sdna_nr:4, old:8(8B), len:16(8B), nr:24(8B)
					t1 = mem32[t0 + LargeBHead8.sdna_nr]
					mem32[a4 + BHeadView.sdna_nr] = t1:32
					t1 = mem64[t0 + LargeBHead8.old_ptr]
					mem64[a4 + BHeadView.old_ptr] = t1
					t1 = mem64[t0 + LargeBHead8.len]
					mem64[a4 + BHeadView.len] = t1
					t1 = mem64[t0 + LargeBHead8.nr]
					mem64[a4 + BHeadView.nr] = t1
				elseif a3 == 20 then
					// BHead4: code:0, len:4(4B), old:8(4B), sdna_nr:12(4B), nr:16(4B)
					t1 = mem32[t0 + 12]
					mem32[a4 + BHeadView.sdna_nr] = t1:32
					t1 = mem32[t0 + 8]
					mem64[a4 + BHeadView.old_ptr] = t1
					t1 = mem32[t0 + 4]
					mem64[a4 + BHeadView.len] = t1
					t1 = mem32[t0 + 16]
					mem64[a4 + BHeadView.nr] = t1
				else
					// SmallBHead8: code:0, len:4(4B), old:8(8B), sdna_nr:16(4B), nr:20(4B)
					t1 = mem32[t0 + 16]
					mem32[a4 + BHeadView.sdna_nr] = t1:32
					t1 = mem64[t0 + 8]
					mem64[a4 + BHeadView.old_ptr] = t1
					t1 = mem32[t0 + 4]
					mem64[a4 + BHeadView.len] = t1
					t1 = mem32[t0 + 20]
					mem64[a4 + BHeadView.nr] = t1
				end

				// Advance past BHead -> payload pointer (overflow-safe)
				a2 += a3
				t0 = a0
				t0 += a2
				mem64[a4 + BHeadView.payload] = t0

				t1 = mem64[a4 + BHeadView.len]
				t0 = a1
				t0 -= a2
				if t1 >u t0 then
					r0 = abi0.REGI_ERR_INVAL
				else
					// Also reject negative i32 lengths on v0 headers (bit 31 set)
					if a3 <u 32 then
						t0 = t1
						t0 >>= 31
						if t0 ~= 0 then
							r0 = abi0.REGI_ERR_INVAL
						else
							r0 = a2
							r0 += t1
						end
					else
						r0 = a2
						r0 += t1
					end
				end
			end
		end
		ret
	end

// _blend_find_id_old_ptr(arg0=*u8 dp, arg1=dlen, arg2=*BlendHeaderInfo hinfo, arg3=code_or_0, arg4=target_old_ptr, arg5=*BHeadView out_v) -> ret0=1|0
// Searches top-level ID blocks (e.g. MA) across the entire BHead stream until ENDB.
align 4
_blend_find_id_old_ptr:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, abi.s5, locals(out_v: u64, found: u64), align 16
			let dp @ abi.s0, dlen @ abi.s1, bhsz @ abi.s2, want_code @ abi.s3, want_ptr @ abi.s4, off @ abi.s5
			dp = a0
			dlen = a1
			bhsz = mem32[a2 + BlendHeaderInfo.bhead_size]
			off = mem32[a2 + BlendHeaderInfo.header_size]
			want_code = a3
			want_ptr = a4
			mem64[stack + frame.out_v] = a5
			t0 = 0
			mem64[stack + frame.found] = t0

			if want_ptr ~= 0 then
				repeat
					a0 = dp
					a1 = dlen
					a2 = off
					a3 = bhsz
					a4 = mem64[stack + frame.out_v]
					invoke _blend_read_bhead
					if r0 <s 0 then
						break
					end
					off = r0

					a4 = mem64[stack + frame.out_v]
					t0 = mem32[a4 + BHeadView.code]
					movi @t1, BLEND_CODE_ENDB
					if t0 == t1 then
						break
					end

					t1 = mem64[a4 + BHeadView.old_ptr]
					if t1 == want_ptr then
						if want_code == 0 then
							t0 = 1
							mem64[stack + frame.found] = t0
							break
						elseif t0 == want_code then
							t0 = 1
							mem64[stack + frame.found] = t0
							break
						end
					end
				until dp == 0
			end

			r0 = mem64[stack + frame.found]
		end
		ret
	end

// _blend_find_data_old_ptr(arg0=*u8 dp, arg1=dlen, arg2=bhead_size, arg3=me_end_off, arg4=target_old_ptr, arg5=*BHeadView out_v) -> ret0=1|0
// ID-scoped DATA block search: scans ONLY contiguous DATA BHeads immediately following the owning ID block,
// stopping at the first non-DATA BHead so reused DATA old_ptrs across IDs never cross-contaminate.
align 4
_blend_find_data_old_ptr:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(out_v: u64, found: u64), align 16
			let dp @ abi.s0, dlen @ abi.s1, bhsz @ abi.s2, off @ abi.s3, want_ptr @ abi.s4
			dp = a0
			dlen = a1
			bhsz = a2
			off = a3
			want_ptr = a4
			mem64[stack + frame.out_v] = a5
			t0 = 0
			mem64[stack + frame.found] = t0

			if want_ptr ~= 0 then
				repeat
					a0 = dp
					a1 = dlen
					a2 = off
					a3 = bhsz
					a4 = mem64[stack + frame.out_v]
					invoke _blend_read_bhead
					if r0 <s 0 then
						break
					end
					off = r0

					a4 = mem64[stack + frame.out_v]
					t0 = mem32[a4 + BHeadView.code]
					movi @t1, BLEND_CODE_DATA
					if t0 ~= t1 then
						break
					end

					t1 = mem64[a4 + BHeadView.old_ptr]
					if t1 == want_ptr then
						t0 = 1
						mem64[stack + frame.found] = t0
						break
					end
				until dp == 0
			end

			r0 = mem64[stack + frame.found]
		end
		ret
	end

// ============================================================================
// 1. Native Blender 5.4.0 (504.13 v1 + LargeBHead8 + Native DNA) Writer
// ============================================================================

align 4
write_meshes:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(rec: u8[512], tmp12: u8[16], mi: u64, vi: u64, vc: u64, tc: u64, ec: u64, ev_ptr: u64, ce_ptr: u64, e_sz: u64, n_attr: u64, base_p: u64, errv: i64), align 16
			let mlist @ abi.s0, mcnt @ abi.s1, outb @ abi.s2, mp @ abi.s3, rbuf @ abi.s4
			mlist = a0
			mcnt = a1
			outb = a2
			addr_stack @rbuf, frame.rec
			t0 = abi0.REGI_OK
			mem64[stack + frame.errv] = t0

			if outb == 0 then
				t0 = abi0.REGI_ERR_INVAL
				mem64[stack + frame.errv] = t0
			elseif mcnt >u 0 then
				if mlist == 0 then
					t0 = abi0.REGI_ERR_INVAL
					mem64[stack + frame.errv] = t0
				end
			end

			// Pre-validate all input meshes before emitting any bytes
			t0 = mem64[stack + frame.errv]
			if t0 == abi0.REGI_OK then
				t0 = 0
				mem64[stack + frame.mi] = t0
				while t0 <u mcnt do
					t1 = t0
					t1 <<= 3
					mp = mem64[mlist + t1]
					if mp == 0 then
						t0 = abi0.REGI_ERR_INVAL
						mem64[stack + frame.errv] = t0
						break
					end
					a0 = mem32[mp + abi0.EditMesh.vert_count]
					a1 = mem32[mp + abi0.EditMesh.tri_count]
					if a0 >u 0 then
						t0 = mem64[mp + abi0.EditMesh.verts_x]
						t1 = mem64[mp + abi0.EditMesh.verts_y]
						a2 = mem64[mp + abi0.EditMesh.verts_z]
						if t0 == 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.errv] = t0
							break
						elseif t1 == 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.errv] = t0
							break
						elseif a2 == 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.errv] = t0
							break
						end
					end
					if a1 >u 0 then
						t0 = mem64[mp + abi0.EditMesh.tris_i0]
						t1 = mem64[mp + abi0.EditMesh.tris_i1]
						a2 = mem64[mp + abi0.EditMesh.tris_i2]
						if t0 == 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.errv] = t0
							break
						elseif t1 == 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.errv] = t0
							break
						elseif a2 == 0 then
							t0 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.errv] = t0
							break
						end
					end
					t0 = mem64[stack + frame.mi]
					t0 += 1
					mem64[stack + frame.mi] = t0
				end
			end

			t0 = mem64[stack + frame.errv]
			if t0 == abi0.REGI_OK then
				// 1. Emit 17-byte v1 Header: "BLENDER17-01v0504"
				a0 = outb
				addr @a1, s_blend_hdr_v1
				a2 = 17
				invoke bb.push_bytes

				// 2. Emit GLOB block (FileGlobal, 32 B, subversion=13, curscene=PTR_SC)
				a0 = rbuf
				a1 = BlendFileGlobal.SIZE
				invoke mem.zero
				a0 = rbuf
				addr @a1, s_subv_0013
				a2 = 4
				invoke mem.copy
				t0 = BLEND_SUBVER_13
				mem16[rbuf + BlendFileGlobal.subversion] = t0
				t0 = BLEND_MINVER_500
				mem16[rbuf + BlendFileGlobal.minversion] = t0
				movi @t0, PTR_SC
				mem64[rbuf + BlendFileGlobal.curscene] = t0

				a0 = outb
				movi @a1, BLEND_CODE_GLOB
				a2 = SdnaIndex.FILEGLOBAL
				movi @a3, PTR_GLOB
				a4 = BlendFileGlobal.SIZE
				a5 = 1
				invoke _blend_push_bhead
				a0 = outb
				a1 = rbuf
				a2 = BlendFileGlobal.SIZE
				invoke bb.push_bytes

				// 3. Emit SC block (Scene, 296 B, ID "SCScene", master_collection=PTR_GR)
				a0 = rbuf
				movi @a1, BlendScene.SIZE
				invoke mem.zero
				a0 = rbuf
				a0 += BlendID.name
				addr @a1, s_id_scene
				a2 = 8
				invoke mem.copy
				t0 = 1
				mem32[rbuf + BlendID.us] = t0:32
				movi @t0, PTR_GR
				mem64[rbuf + BlendScene.master_collection] = t0

				a0 = outb
				movi @a1, BLEND_CODE_SC
				a2 = SdnaIndex.SCENE
				movi @a3, PTR_SC
				movi @a4, BlendScene.SIZE
				a5 = 1
				invoke _blend_push_bhead
				a0 = outb
				a1 = rbuf
				movi @a2, BlendScene.SIZE
				invoke bb.push_bytes

				// 4. Emit embedded master_collection DATA block owned by SC
				//    Verified against scene.cc:1346 (write_embedded_id_struct -> BLO_CODE_DATA),
				//    DNA_ID.h:796 (ID_FLAG_EMBEDDED_DATA = 1 << 10), DNA_collection_types.h:71 (COLLECTION_IS_MASTER = 1 << 5)
				a0 = rbuf
				movi @a1, BlendCollection.SIZE
				invoke mem.zero
				a0 = rbuf
				a0 += BlendID.name
				addr @a1, s_id_coll
				a2 = 13
				invoke mem.copy
				movi @t0, ID_FLAG_EMBEDDED_DATA
				mem16[rbuf + BlendID.flag] = t0
				t0 = 1
				mem32[rbuf + BlendID.us] = t0:32
				movi @t0, PTR_SC
				mem64[rbuf + BlendCollection.owner_id] = t0
				t0 = COLLECTION_IS_MASTER
				mem8[rbuf + BlendCollection.flag] = t0
				if mcnt >u 0 then
					movi @t0, PTR_MESH_BASE
					mem64[rbuf + BlendCollection.gobject + BlendListBase.first] = t0
					t1 = mcnt
					t1 -= 1
					t1 <<= 12
					t1 += t0
					mem64[rbuf + BlendCollection.gobject + BlendListBase.last] = t1
				end

				a0 = outb
				movi @a1, BLEND_CODE_DATA
				a2 = SdnaIndex.COLLECTION
				movi @a3, PTR_GR
				movi @a4, BlendCollection.SIZE
				a5 = 1
				invoke _blend_push_bhead
				a0 = outb
				a1 = rbuf
				movi @a2, BlendCollection.SIZE
				invoke bb.push_bytes

				// 5. Emit linked CollectionObject DATA list (1 per Object)
				t0 = 0
				mem64[stack + frame.mi] = t0
				while t0 <u mcnt do
					a0 = rbuf
					a1 = BlendCollectionObject.SIZE
					invoke mem.zero

					t0 = mem64[stack + frame.mi]
					movi @t1, PTR_MESH_STRIDE
					a0 = t0
					a0 *= t1
					movi @a1, PTR_MESH_BASE
					a0 += a1
					mem64[stack + frame.base_p] = a0

					// prev = (mi > 0) ? base_p - STRIDE : 0
					if t0 >u 0 then
						a2 = a0
						a2 -= t1
						mem64[rbuf + BlendCollectionObject.prev] = a2
					end
					// next = (mi + 1 < mcnt) ? base_p + STRIDE : 0
					a2 = t0
					a2 += 1
					if a2 <u mcnt then
						a2 = a0
						a2 += t1
						mem64[rbuf + BlendCollectionObject.next] = a2
					end
					// ob = base_p + PTR_OFF_OB
					a2 = a0
					a2 += PTR_OFF_OB
					mem64[rbuf + BlendCollectionObject.ob] = a2

					a0 = outb
					movi @a1, BLEND_CODE_DATA
					a2 = SdnaIndex.COLLECTION_OBJECT
					a3 = mem64[stack + frame.base_p]
					a4 = BlendCollectionObject.SIZE
					a5 = 1
					invoke _blend_push_bhead
					a0 = outb
					a1 = rbuf
					a2 = BlendCollectionObject.SIZE
					invoke bb.push_bytes

					t0 = mem64[stack + frame.mi]
					t0 += 1
					mem64[stack + frame.mi] = t0
				end

				// 6. Emit each mesh's MA + OB + ME + DATA(Material**, position, .corner_vert, face_offset_indices)
				t0 = 0
				mem64[stack + frame.mi] = t0
				while t0 <u mcnt do
					t1 = t0
					t1 <<= 3
					mp = mem64[mlist + t1]
					a0 = mem32[mp + abi0.EditMesh.vert_count]
					mem64[stack + frame.vc] = a0
					a1 = mem32[mp + abi0.EditMesh.tri_count]
					mem64[stack + frame.tc] = a1

					movi @t1, PTR_MESH_STRIDE
					a0 = t0
					a0 *= t1
					movi @a1, PTR_MESH_BASE
					a0 += a1
					mem64[stack + frame.base_p] = a0

					// 6a. MA block (Material, 312 B)
					a0 = rbuf
					movi @a1, BlendMaterial.SIZE
					invoke mem.zero
					a0 = rbuf
					a0 += BlendID.name
					addr @a1, s_pfx_ma
					a2 = 6
					a3 = mem64[stack + frame.mi]
					invoke _blend_fmt_id_name
					t0 = 1
					mem32[rbuf + BlendID.us] = t0:32

					// Linear RGB from sRGB RGBA8, linear Alpha, metallic, roughness
					a0 = mem32[mp + abi0.EditMesh.mat_rgba]
					invoke _blend_srgb_u8_to_lin_f32
					mem32[rbuf + BlendMaterial.r] = r0:32

					a0 = mem32[mp + abi0.EditMesh.mat_rgba]
					a0 >>= 8
					invoke _blend_srgb_u8_to_lin_f32
					mem32[rbuf + BlendMaterial.g] = r0:32

					a0 = mem32[mp + abi0.EditMesh.mat_rgba]
					a0 >>= 16
					invoke _blend_srgb_u8_to_lin_f32
					mem32[rbuf + BlendMaterial.b] = r0:32

					a0 = mem32[mp + abi0.EditMesh.mat_rgba]
					a0 >>= 24
					a0 &= 0xFF
					if a0 == 255 then
						movi @r0, BLEND_F32_ONE
					else
						movi @a1, BLEND_F64_255
						invoke _blend_unorm_to_f32
					end
					mem32[rbuf + BlendMaterial.a] = r0:32

					a0 = mem32[mp + abi0.EditMesh.mat_mr]
					a0 &= 0xFFFF
					movi @a1, BLEND_F64_65535
					invoke _blend_unorm_to_f32
					mem32[rbuf + BlendMaterial.metallic] = r0:32

					a0 = mem32[mp + abi0.EditMesh.mat_mr]
					a0 >>= 16
					a0 &= 0xFFFF
					movi @a1, BLEND_F64_65535
					invoke _blend_unorm_to_f32
					mem32[rbuf + BlendMaterial.roughness] = r0:32

					a0 = outb
					movi @a1, BLEND_CODE_MA
					a2 = SdnaIndex.MATERIAL
					a3 = mem64[stack + frame.base_p]
					a3 += PTR_OFF_MA
					movi @a4, BlendMaterial.SIZE
					a5 = 1
					invoke _blend_push_bhead
					a0 = outb
					a1 = rbuf
					movi @a2, BlendMaterial.SIZE
					invoke bb.push_bytes

					// 6b. OB block (Object, 488 B, type=OB_MESH, data=PTR_ME, scale=(1,1,1), identity mats)
					a0 = rbuf
					movi @a1, BlendObject.SIZE
					invoke mem.zero
					a0 = rbuf
					a0 += BlendID.name
					addr @a1, s_pfx_ob
					a2 = 7
					a3 = mem64[stack + frame.mi]
					invoke _blend_fmt_id_name
					t0 = 1
					mem32[rbuf + BlendID.us] = t0:32
					t0 = OB_MESH
					mem16[rbuf + BlendObject.type] = t0
					t0 = mem64[stack + frame.base_p]
					t0 += PTR_OFF_ME
					mem64[rbuf + BlendObject.data] = t0
					movi @t0, BLEND_F32_ONE
					mem32[rbuf + BlendObject.size + 0] = t0:32
					mem32[rbuf + BlendObject.size + 4] = t0:32
					mem32[rbuf + BlendObject.size + 8] = t0:32
					// Identity parentinv & constinv (diagonal indices 0, 5, 10, 15 -> byte offsets 0, 20, 40, 60)
					mem32[rbuf + BlendObject.parentinv + 0] = t0:32
					mem32[rbuf + BlendObject.parentinv + 20] = t0:32
					mem32[rbuf + BlendObject.parentinv + 40] = t0:32
					mem32[rbuf + BlendObject.parentinv + 60] = t0:32
					mem32[rbuf + BlendObject.constinv + 0] = t0:32
					mem32[rbuf + BlendObject.constinv + 20] = t0:32
					mem32[rbuf + BlendObject.constinv + 40] = t0:32
					mem32[rbuf + BlendObject.constinv + 60] = t0:32

					a0 = outb
					movi @a1, BLEND_CODE_OB
					a2 = SdnaIndex.OBJECT
					a3 = mem64[stack + frame.base_p]
					a3 += PTR_OFF_OB
					movi @a4, BlendObject.SIZE
					a5 = 1
					invoke _blend_push_bhead
					a0 = outb
					a1 = rbuf
					movi @a2, BlendObject.SIZE
					invoke bb.push_bytes

					// 6c. Build unique edges & corner_edge mapping for Blender 5.4.0 AttributeStorage
					a0 = mp
					addr_stack @a1, frame.ev_ptr
					addr_stack @a2, frame.ce_ptr
					addr_stack @a3, frame.e_sz
					invoke _blend_build_edges
					if r0 <s 0 then
						mem64[stack + frame.errv] = r0
						break
					end
					mem64[stack + frame.ec] = r0

					// Compute AttributeStorage attribute count (position, .edge_verts, .corner_vert, .corner_edge)
					t0 = 0
					a0 = mem64[stack + frame.vc]
					if a0 >u 0 then
						t0 += 1
					end
					a0 = mem64[stack + frame.ec]
					if a0 >u 0 then
						t0 += 1
					end
					a0 = mem64[stack + frame.tc]
					if a0 >u 0 then
						t0 += 2
					end
					mem64[stack + frame.n_attr] = t0

					// ME block (Mesh, 400 B)
					a0 = rbuf
					movi @a1, BlendMesh.SIZE
					invoke mem.zero
					a0 = rbuf
					a0 += BlendID.name
					addr @a1, s_pfx_me
					a2 = 7
					a3 = mem64[stack + frame.mi]
					invoke _blend_fmt_id_name
					t0 = 1
					mem32[rbuf + BlendID.us] = t0:32
					t0 = mem64[stack + frame.base_p]
					t0 += PTR_OFF_MAT_ARR
					mem64[rbuf + BlendMesh.mat] = t0
					t0 = 1
					mem16[rbuf + BlendMesh.totcol] = t0

					t0 = mem64[stack + frame.vc]
					mem32[rbuf + BlendMesh.totvert] = t0:32
					if t0 >u 0 then
						t1 = mem64[stack + frame.base_p]
						t1 += PTR_OFF_VLAYER
						mem64[rbuf + BlendMesh.vdata + BlendCustomData.layers] = t1
						t1 = 1
						mem32[rbuf + BlendMesh.vdata + BlendCustomData.totlayer] = t1:32
						mem32[rbuf + BlendMesh.vdata + BlendCustomData.maxlayer] = t1:32
					end

					t0 = mem64[stack + frame.ec]
					mem32[rbuf + BlendMesh.totedge] = t0:32

					t0 = mem64[stack + frame.tc]
					mem32[rbuf + BlendMesh.totpoly] = t0:32
					a0 = 3
					t1 = t0
					t1 *= a0
					mem32[rbuf + BlendMesh.totloop] = t1:32
					if t0 >u 0 then
						t1 = mem64[stack + frame.base_p]
						t1 += PTR_OFF_FACEOFF
						mem64[rbuf + BlendMesh.poly_offset_indices] = t1
						t1 = mem64[stack + frame.base_p]
						t1 += PTR_OFF_CLAYER
						mem64[rbuf + BlendMesh.ldata + BlendCustomData.layers] = t1
						t1 = 1
						mem32[rbuf + BlendMesh.ldata + BlendCustomData.totlayer] = t1:32
						mem32[rbuf + BlendMesh.ldata + BlendCustomData.maxlayer] = t1:32
					end

					t0 = mem64[stack + frame.n_attr]
					if t0 >u 0 then
						t1 = mem64[stack + frame.base_p]
						t1 += PTR_OFF_ATTRS
						mem64[rbuf + BlendMesh.attribute_storage + BlendAttributeStorage.dna_attributes] = t1
						mem32[rbuf + BlendMesh.attribute_storage + BlendAttributeStorage.dna_attributes_num] = t0:32
					end

					a0 = outb
					movi @a1, BLEND_CODE_ME
					a2 = SdnaIndex.MESH
					a3 = mem64[stack + frame.base_p]
					a3 += PTR_OFF_ME
					movi @a4, BlendMesh.SIZE
					a5 = 1
					invoke _blend_push_bhead
					a0 = outb
					a1 = rbuf
					movi @a2, BlendMesh.SIZE
					invoke bb.push_bytes

					// 6d. DATA block: Material*[1] pointer array (8 B, raw data sdna_nr=0)
					t0 = mem64[stack + frame.base_p]
					t0 += PTR_OFF_MA
					mem64[rbuf + 0] = t0
					a0 = outb
					movi @a1, BLEND_CODE_DATA
					a2 = SdnaIndex.LINK
					a3 = mem64[stack + frame.base_p]
					a3 += PTR_OFF_MAT_ARR
					a4 = 8
					a5 = 1
					invoke _blend_push_bhead
					a0 = outb
					a1 = rbuf
					a2 = 8
					invoke bb.push_bytes

					// 6e. Vertex CustomDataLayer "position" (CD_PROP_FLOAT3) + vec3f[vc]
					t0 = mem64[stack + frame.vc]
					if t0 >u 0 then
						a0 = rbuf
						a1 = BlendCustomDataLayer.SIZE
						invoke mem.zero
						t0 = CD_PROP_FLOAT3
						mem32[rbuf + BlendCustomDataLayer.type] = t0:32
						a0 = rbuf
						a0 += BlendCustomDataLayer.name
						addr @a1, s_cd_position
						a2 = 9
						invoke mem.copy
						t0 = mem64[stack + frame.base_p]
						t0 += PTR_OFF_POS
						mem64[rbuf + BlendCustomDataLayer.data] = t0

						a0 = outb
						movi @a1, BLEND_CODE_DATA
						a2 = SdnaIndex.CUSTOMDATA_LAYER
						a3 = mem64[stack + frame.base_p]
						a3 += PTR_OFF_VLAYER
						a4 = BlendCustomDataLayer.SIZE
						a5 = 1
						invoke _blend_push_bhead
						a0 = outb
						a1 = rbuf
						a2 = BlendCustomDataLayer.SIZE
						invoke bb.push_bytes

						// DATA block: vec3f[vc] (vc * 12 B)
						t0 = mem64[stack + frame.vc]
						a4 = 12
						a4 *= t0
						a0 = outb
						movi @a1, BLEND_CODE_DATA
						a2 = SdnaIndex.VEC3F
						a3 = mem64[stack + frame.base_p]
						a3 += PTR_OFF_POS
						a5 = t0
						invoke _blend_push_bhead

						t0 = 0
						mem64[stack + frame.vi] = t0
						t1 = mem64[stack + frame.vc]
						while t0 <u t1 do
							t0 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_x]
							a0 = mem64[a0 + t0]
							invoke fm.to_f32
							addr_stack @a2, frame.tmp12
							mem32[a2 + 0] = r0:32

							t0 = mem64[stack + frame.vi]
							t0 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_y]
							a0 = mem64[a0 + t0]
							invoke fm.to_f32
							addr_stack @a2, frame.tmp12
							mem32[a2 + 4] = r0:32

							t0 = mem64[stack + frame.vi]
							t0 <<= 3
							a0 = mem64[mp + abi0.EditMesh.verts_z]
							a0 = mem64[a0 + t0]
							invoke fm.to_f32
							addr_stack @a2, frame.tmp12
							mem32[a2 + 8] = r0:32

							a0 = outb
							addr_stack @a1, frame.tmp12
							a2 = 12
							invoke bb.push_bytes

							t0 = mem64[stack + frame.vi]
							t0 += 1
							mem64[stack + frame.vi] = t0
							t1 = mem64[stack + frame.vc]
						end
					end

					// 6f. Corner CustomDataLayer ".corner_vert" (CD_PROP_INT32) + MIntProperty[tc*3] + int[tc+1] face_offset_indices
					t0 = mem64[stack + frame.tc]
					if t0 >u 0 then
						a0 = rbuf
						a1 = BlendCustomDataLayer.SIZE
						invoke mem.zero
						t0 = CD_PROP_INT32
						mem32[rbuf + BlendCustomDataLayer.type] = t0:32
						a0 = rbuf
						a0 += BlendCustomDataLayer.name
						addr @a1, s_cd_corner_vert
						a2 = 13
						invoke mem.copy
						t0 = mem64[stack + frame.base_p]
						t0 += PTR_OFF_CORNER
						mem64[rbuf + BlendCustomDataLayer.data] = t0

						a0 = outb
						movi @a1, BLEND_CODE_DATA
						a2 = SdnaIndex.CUSTOMDATA_LAYER
						a3 = mem64[stack + frame.base_p]
						a3 += PTR_OFF_CLAYER
						a4 = BlendCustomDataLayer.SIZE
						a5 = 1
						invoke _blend_push_bhead
						a0 = outb
						a1 = rbuf
						a2 = BlendCustomDataLayer.SIZE
						invoke bb.push_bytes

						// DATA block: MIntProperty[tc * 3] (tc * 12 B)
						t0 = mem64[stack + frame.tc]
						a5 = 3
						a5 *= t0
						a4 = a5
						a4 <<= 2
						a0 = outb
						movi @a1, BLEND_CODE_DATA
						a2 = SdnaIndex.MINT_PROP
						a3 = mem64[stack + frame.base_p]
						a3 += PTR_OFF_CORNER
						invoke _blend_push_bhead

						t0 = 0
						mem64[stack + frame.vi] = t0
						t1 = mem64[stack + frame.tc]
						while t0 <u t1 do
							t0 <<= 2
							addr_stack @a2, frame.tmp12
							a0 = mem64[mp + abi0.EditMesh.tris_i0]
							a1 = mem32[a0 + t0]
							mem32[a2 + 0] = a1:32
							a0 = mem64[mp + abi0.EditMesh.tris_i1]
							a1 = mem32[a0 + t0]
							mem32[a2 + 4] = a1:32
							a0 = mem64[mp + abi0.EditMesh.tris_i2]
							a1 = mem32[a0 + t0]
							mem32[a2 + 8] = a1:32

							a0 = outb
							addr_stack @a1, frame.tmp12
							a2 = 12
							invoke bb.push_bytes

							t0 = mem64[stack + frame.vi]
							t0 += 1
							mem64[stack + frame.vi] = t0
							t1 = mem64[stack + frame.tc]
						end

						// DATA block: int[tc + 1] poly_offset_indices (0, 3, 6, ..., tc*3; raw data sdna_nr=0)
						t0 = mem64[stack + frame.tc]
						t0 += 1
						a4 = t0
						a4 <<= 2
						a0 = outb
						movi @a1, BLEND_CODE_DATA
						a2 = SdnaIndex.LINK
						a3 = mem64[stack + frame.base_p]
						a3 += PTR_OFF_FACEOFF
						a5 = 1
						invoke _blend_push_bhead

						t0 = 0
						mem64[stack + frame.vi] = t0
						t1 = mem64[stack + frame.tc]
						while t0 <=u t1 do
							a0 = 3
							a1 = t0
							a1 *= a0
							addr_stack @a2, frame.tmp12
							mem32[a2 + 0] = a1:32
							a0 = outb
							a1 = a2
							a2 = 4
							invoke bb.push_bytes

							t0 = mem64[stack + frame.vi]
							t0 += 1
							mem64[stack + frame.vi] = t0
							t1 = mem64[stack + frame.tc]
						end
					end

					// 6g. Blender 5.4.0 Mesh.attribute_storage DATA blocks (Attribute[], names, AttributeArray, .edge_verts, .corner_edge)
					t0 = mem64[stack + frame.n_attr]
					if t0 >u 0 then
						// Build Attribute[n_attr] in rbuf (max 4 * 24 = 96 B)
						a0 = rbuf
						a1 = BlendAttribute.SIZE
						a1 *= t0
						invoke mem.zero

						a2 = rbuf
						t0 = mem64[stack + frame.vc]
						if t0 >u 0 then
							t1 = mem64[stack + frame.base_p]
							t1 += PTR_OFF_NAME_POS
							mem64[a2 + BlendAttribute.name] = t1
							t1 = ATTR_TYPE_FLOAT3
							mem16[a2 + BlendAttribute.data_type] = t1
							t1 = ATTR_DOMAIN_POINT
							mem8[a2 + BlendAttribute.domain] = t1
							t1 = ATTR_STORAGE_ARRAY
							mem8[a2 + BlendAttribute.storage_type] = t1
							t1 = mem64[stack + frame.base_p]
							t1 += PTR_OFF_ARR_POS
							mem64[a2 + BlendAttribute.data] = t1
							a2 += BlendAttribute.SIZE
						end
						t0 = mem64[stack + frame.ec]
						if t0 >u 0 then
							t1 = mem64[stack + frame.base_p]
							t1 += PTR_OFF_NAME_EDGE
							mem64[a2 + BlendAttribute.name] = t1
							t1 = ATTR_TYPE_INT32_2D
							mem16[a2 + BlendAttribute.data_type] = t1
							t1 = ATTR_DOMAIN_EDGE
							mem8[a2 + BlendAttribute.domain] = t1
							t1 = ATTR_STORAGE_ARRAY
							mem8[a2 + BlendAttribute.storage_type] = t1
							t1 = mem64[stack + frame.base_p]
							t1 += PTR_OFF_ARR_EDGE
							mem64[a2 + BlendAttribute.data] = t1
							a2 += BlendAttribute.SIZE
						end
						t0 = mem64[stack + frame.tc]
						if t0 >u 0 then
							t1 = mem64[stack + frame.base_p]
							t1 += PTR_OFF_NAME_CV
							mem64[a2 + BlendAttribute.name] = t1
							t1 = ATTR_TYPE_INT32
							mem16[a2 + BlendAttribute.data_type] = t1
							t1 = ATTR_DOMAIN_CORNER
							mem8[a2 + BlendAttribute.domain] = t1
							t1 = ATTR_STORAGE_ARRAY
							mem8[a2 + BlendAttribute.storage_type] = t1
							t1 = mem64[stack + frame.base_p]
							t1 += PTR_OFF_ARR_CV
							mem64[a2 + BlendAttribute.data] = t1
							a2 += BlendAttribute.SIZE

							t1 = mem64[stack + frame.base_p]
							t1 += PTR_OFF_NAME_CE
							mem64[a2 + BlendAttribute.name] = t1
							t1 = ATTR_TYPE_INT32
							mem16[a2 + BlendAttribute.data_type] = t1
							t1 = ATTR_DOMAIN_CORNER
							mem8[a2 + BlendAttribute.domain] = t1
							t1 = ATTR_STORAGE_ARRAY
							mem8[a2 + BlendAttribute.storage_type] = t1
							t1 = mem64[stack + frame.base_p]
							t1 += PTR_OFF_ARR_CE
							mem64[a2 + BlendAttribute.data] = t1
						end

						// Emit DATA(Attribute[n_attr])
						a5 = mem64[stack + frame.n_attr]
						a4 = BlendAttribute.SIZE
						a4 *= a5
						a0 = outb
						movi @a1, BLEND_CODE_DATA
						a2 = SdnaIndex.ATTRIBUTE
						a3 = mem64[stack + frame.base_p]
						a3 += PTR_OFF_ATTRS
						invoke _blend_push_bhead
						a0 = outb
						a1 = rbuf
						a2 = BlendAttribute.SIZE
						t0 = mem64[stack + frame.n_attr]
						a2 *= t0
						invoke bb.push_bytes

						// Attribute 1: "position" (Point, Float3 -> PTR_OFF_POS)
						t0 = mem64[stack + frame.vc]
						if t0 >u 0 then
							a0 = outb
							movi @a1, BLEND_CODE_DATA
							a2 = SdnaIndex.LINK
							a3 = mem64[stack + frame.base_p]
							a3 += PTR_OFF_NAME_POS
							a4 = 9
							a5 = 1
							invoke _blend_push_bhead
							a0 = outb
							addr @a1, s_cd_position
							a2 = 9
							invoke bb.push_bytes

							a0 = rbuf
							a1 = BlendAttributeArray.SIZE
							invoke mem.zero
							t0 = mem64[stack + frame.base_p]
							t0 += PTR_OFF_POS
							mem64[rbuf + BlendAttributeArray.data] = t0
							t0 = mem64[stack + frame.vc]
							mem64[rbuf + BlendAttributeArray.size] = t0
							a0 = outb
							movi @a1, BLEND_CODE_DATA
							a2 = SdnaIndex.ATTRIBUTE_ARRAY
							a3 = mem64[stack + frame.base_p]
							a3 += PTR_OFF_ARR_POS
							a4 = BlendAttributeArray.SIZE
							a5 = 1
							invoke _blend_push_bhead
							a0 = outb
							a1 = rbuf
							a2 = BlendAttributeArray.SIZE
							invoke bb.push_bytes
						end

						// Attribute 2: ".edge_verts" (Edge, Int32_2D -> PTR_OFF_EDGE_VERTS)
						t0 = mem64[stack + frame.ec]
						if t0 >u 0 then
							a0 = outb
							movi @a1, BLEND_CODE_DATA
							a2 = SdnaIndex.LINK
							a3 = mem64[stack + frame.base_p]
							a3 += PTR_OFF_NAME_EDGE
							a4 = 12
							a5 = 1
							invoke _blend_push_bhead
							a0 = outb
							addr @a1, s_cd_edge_verts
							a2 = 12
							invoke bb.push_bytes

							// DATA: int32[2][ec] raw array (ec * 8 B)
							a4 = mem64[stack + frame.ec]
							a4 <<= 3
							a0 = outb
							movi @a1, BLEND_CODE_DATA
							a2 = SdnaIndex.LINK
							a3 = mem64[stack + frame.base_p]
							a3 += PTR_OFF_EDGE_VERTS
							a5 = 1
							invoke _blend_push_bhead
							a0 = outb
							a1 = mem64[stack + frame.ev_ptr]
							a2 = mem64[stack + frame.ec]
							a2 <<= 3
							invoke bb.push_bytes

							a0 = rbuf
							a1 = BlendAttributeArray.SIZE
							invoke mem.zero
							t0 = mem64[stack + frame.base_p]
							t0 += PTR_OFF_EDGE_VERTS
							mem64[rbuf + BlendAttributeArray.data] = t0
							t0 = mem64[stack + frame.ec]
							mem64[rbuf + BlendAttributeArray.size] = t0
							a0 = outb
							movi @a1, BLEND_CODE_DATA
							a2 = SdnaIndex.ATTRIBUTE_ARRAY
							a3 = mem64[stack + frame.base_p]
							a3 += PTR_OFF_ARR_EDGE
							a4 = BlendAttributeArray.SIZE
							a5 = 1
							invoke _blend_push_bhead
							a0 = outb
							a1 = rbuf
							a2 = BlendAttributeArray.SIZE
							invoke bb.push_bytes
						end

						// Attributes 3 & 4: ".corner_vert" (-> PTR_OFF_CORNER) and ".corner_edge" (-> PTR_OFF_CORNER_EDGE)
						t0 = mem64[stack + frame.tc]
						if t0 >u 0 then
							// ".corner_vert" name + AttributeArray
							a0 = outb
							movi @a1, BLEND_CODE_DATA
							a2 = SdnaIndex.LINK
							a3 = mem64[stack + frame.base_p]
							a3 += PTR_OFF_NAME_CV
							a4 = 13
							a5 = 1
							invoke _blend_push_bhead
							a0 = outb
							addr @a1, s_cd_corner_vert
							a2 = 13
							invoke bb.push_bytes

							a0 = rbuf
							a1 = BlendAttributeArray.SIZE
							invoke mem.zero
							t0 = mem64[stack + frame.base_p]
							t0 += PTR_OFF_CORNER
							mem64[rbuf + BlendAttributeArray.data] = t0
							t0 = mem64[stack + frame.tc]
							t1 = 3
							t0 *= t1
							mem64[rbuf + BlendAttributeArray.size] = t0
							a0 = outb
							movi @a1, BLEND_CODE_DATA
							a2 = SdnaIndex.ATTRIBUTE_ARRAY
							a3 = mem64[stack + frame.base_p]
							a3 += PTR_OFF_ARR_CV
							a4 = BlendAttributeArray.SIZE
							a5 = 1
							invoke _blend_push_bhead
							a0 = outb
							a1 = rbuf
							a2 = BlendAttributeArray.SIZE
							invoke bb.push_bytes

							// ".corner_edge" name + int32[tc*3] data + AttributeArray
							a0 = outb
							movi @a1, BLEND_CODE_DATA
							a2 = SdnaIndex.LINK
							a3 = mem64[stack + frame.base_p]
							a3 += PTR_OFF_NAME_CE
							a4 = 13
							a5 = 1
							invoke _blend_push_bhead
							a0 = outb
							addr @a1, s_cd_corner_edge
							a2 = 13
							invoke bb.push_bytes

							a4 = mem64[stack + frame.tc]
							t0 = 12
							a4 *= t0
							a0 = outb
							movi @a1, BLEND_CODE_DATA
							a2 = SdnaIndex.LINK
							a3 = mem64[stack + frame.base_p]
							a3 += PTR_OFF_CORNER_EDGE
							a5 = 1
							invoke _blend_push_bhead
							a0 = outb
							a1 = mem64[stack + frame.ce_ptr]
							a2 = mem64[stack + frame.tc]
							t0 = 12
							a2 *= t0
							invoke bb.push_bytes

							a0 = rbuf
							a1 = BlendAttributeArray.SIZE
							invoke mem.zero
							t0 = mem64[stack + frame.base_p]
							t0 += PTR_OFF_CORNER_EDGE
							mem64[rbuf + BlendAttributeArray.data] = t0
							t0 = mem64[stack + frame.tc]
							t1 = 3
							t0 *= t1
							mem64[rbuf + BlendAttributeArray.size] = t0
							a0 = outb
							movi @a1, BLEND_CODE_DATA
							a2 = SdnaIndex.ATTRIBUTE_ARRAY
							a3 = mem64[stack + frame.base_p]
							a3 += PTR_OFF_ARR_CE
							a4 = BlendAttributeArray.SIZE
							a5 = 1
							invoke _blend_push_bhead
							a0 = outb
							a1 = rbuf
							a2 = BlendAttributeArray.SIZE
							invoke bb.push_bytes
						end
					end

					// Release edge deduplication scratch buffer
					a1 = mem64[stack + frame.e_sz]
					if a1 >u 0 then
						a0 = mem64[stack + frame.ev_ptr]
						invoke vm.free
					end

					t0 = mem64[stack + frame.mi]
					t0 += 1
					mem64[stack + frame.mi] = t0
				end

				t0 = mem64[stack + frame.errv]
				if t0 == abi0.REGI_OK then
					// 7. Emit DNA1 (Self-Describing Blender 5.4.0 SDNA block)
					a0 = outb
					movi @a1, BLEND_CODE_DNA1
					a2 = 0
					a3 = 0
					addr @t0, s_sdna_blob
					addr @a4, s_sdna_blob_end
					a4 -= t0
					a5 = 1
					invoke _blend_push_bhead
					a0 = outb
					addr @a1, s_sdna_blob
					addr @a2, s_sdna_blob_end
					a2 -= a1
					invoke bb.push_bytes

					// 8. Emit ENDB terminator block (len=0, nr=0)
					a0 = outb
					movi @a1, BLEND_CODE_ENDB
					a2 = 0
					a3 = 0
					a4 = 0
					a5 = 0
					invoke _blend_push_bhead

					a0 = outb
					invoke bb.error
					if r0 ~= 0 then
						t0 = abi0.REGI_ERR_CAP
						mem64[stack + frame.errv] = t0
					end
				end
			end
			r0 = mem64[stack + frame.errv]
		end
		ret
	end

// ============================================================================
// 2. .blend Header Parser (Strict v1 17-byte "BLENDER17-01v0504" & v0 12-byte "BLENDER-v305")
// ============================================================================

align 4
parse_header:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, align 16
			let dp @ abi.s0, dlen @ abi.s1, outp @ abi.s2
			dp = a0
			dlen = a1
			outp = a2

			if dp == 0 then
				r0 = abi0.REGI_ERR_INVAL
			elseif outp == 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				a0 = outp
				a1 = BlendHeaderInfo.SIZE
				invoke mem.zero

				if dlen <u 12 then
					r0 = abi0.REGI_ERR_INVAL
				else
					a0 = dp
					addr @a1, s_blend_magic
					a2 = 7
					invoke mem.eq
					if r0 == 0 then
						r0 = abi0.REGI_ERR_INVAL
					else
						// Byte 7: '-' or '_' -> v0 12-byte header; otherwise must match exact v1 17-byte format
						t0 = mem8[dp + 7]
						if t0 == '-' then
							// Validate dp[8] in {'v','V'} and dp[9..11] all ASCII digits '0'..'9'
							r0 = abi0.REGI_ERR_INVAL
							t1 = mem8[dp + 8]
							a2 = 2
							if t1 == 'v' then
								a2 = 1
							elseif t1 == 'V' then
								a2 = 0
							end
							if a2 <=u 1 then
								a3 = mem8[dp + 9]
								a3 -= '0'
								a1 = mem8[dp + 10]
								a1 -= '0'
								t0 = mem8[dp + 11]
								t0 -= '0'
								if a3 <u 10 then
									if a1 <u 10 then
										if t0 <u 10 then
											t1 = 100
											a3 *= t1
											t1 = 10
											a1 *= t1
											a3 += a1
											a3 += t0
											t1 = 0
											mem32[outp + BlendHeaderInfo.format_ver] = t1:32
											t1 = 8
											mem32[outp + BlendHeaderInfo.ptr_size] = t1:32
											t1 = 12
											mem32[outp + BlendHeaderInfo.header_size] = t1:32
											t1 = 24
											mem32[outp + BlendHeaderInfo.bhead_size] = t1:32
											mem32[outp + BlendHeaderInfo.little_end] = a2:32
											mem32[outp + BlendHeaderInfo.file_version] = a3:32
											r0 = abi0.REGI_OK
										end
									end
								end
							end
						elseif t0 == '_' then
							r0 = abi0.REGI_ERR_INVAL
							t1 = mem8[dp + 8]
							a2 = 2
							if t1 == 'v' then
								a2 = 1
							elseif t1 == 'V' then
								a2 = 0
							end
							if a2 <=u 1 then
								a3 = mem8[dp + 9]
								a3 -= '0'
								a1 = mem8[dp + 10]
								a1 -= '0'
								t0 = mem8[dp + 11]
								t0 -= '0'
								if a3 <u 10 then
									if a1 <u 10 then
										if t0 <u 10 then
											t1 = 100
											a3 *= t1
											t1 = 10
											a1 *= t1
											a3 += a1
											a3 += t0
											t1 = 0
											mem32[outp + BlendHeaderInfo.format_ver] = t1:32
											t1 = 4
											mem32[outp + BlendHeaderInfo.ptr_size] = t1:32
											t1 = 12
											mem32[outp + BlendHeaderInfo.header_size] = t1:32
											t1 = 20
											mem32[outp + BlendHeaderInfo.bhead_size] = t1:32
											mem32[outp + BlendHeaderInfo.little_end] = a2:32
											mem32[outp + BlendHeaderInfo.file_version] = a3:32
											r0 = abi0.REGI_OK
										end
									end
								end
							end
						else
							// Strict v1 17-byte header: "BLENDER" + "17" + '-' + "01" + ('v'|'V') + 4 ASCII digits
							r0 = abi0.REGI_ERR_INVAL
							if dlen >=u 17 then
								if t0 == '1' then
									t1 = mem8[dp + 8]
									if t1 == '7' then
										t1 = mem8[dp + 9]
										if t1 == '-' then
											t1 = mem8[dp + 10]
											if t1 == '0' then
												t1 = mem8[dp + 11]
												if t1 == '1' then
													t1 = mem8[dp + 12]
													a2 = 2
													if t1 == 'v' then
														a2 = 1
													elseif t1 == 'V' then
														a2 = 0
													end
													if a2 <=u 1 then
														a3 = mem8[dp + 13]
														a3 -= '0'
														a1 = mem8[dp + 14]
														a1 -= '0'
														t0 = mem8[dp + 15]
														t0 -= '0'
														t1 = mem8[dp + 16]
														t1 -= '0'
														if a3 <u 10 then
															if a1 <u 10 then
																if t0 <u 10 then
																	if t1 <u 10 then
																		mem32[outp + BlendHeaderInfo.little_end] = a2:32
																		movi @a2, 1000
																		a3 *= a2
																		a2 = 100
																		a1 *= a2
																		a3 += a1
																		a2 = 10
																		t0 *= a2
																		a3 += t0
																		a3 += t1
																		t1 = 1
																		mem32[outp + BlendHeaderInfo.format_ver] = t1:32
																		t1 = 8
																		mem32[outp + BlendHeaderInfo.ptr_size] = t1:32
																		t1 = 17
																		mem32[outp + BlendHeaderInfo.header_size] = t1:32
																		t1 = 32
																		mem32[outp + BlendHeaderInfo.bhead_size] = t1:32
																		mem32[outp + BlendHeaderInfo.file_version] = a3:32
																		r0 = abi0.REGI_OK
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

// ============================================================================
// 3. Blender 5.4.0 Native DNA Round-Trip Reader (old_ptr Linkage + Full P0 Fuzz Hardening)
// ============================================================================

align 4
read_meshes:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, abi.s5, locals(hinfo: u8[32], bv: u8[40], sv: u8[40], cv: u8[40], fv: u8[40], max_m: u64, opt_p: u64, off: u64, me_end: u64, pos_ptr: u64, cv_ptr: u64, pos_as: u64, cv_as: u64, mcnt: u64, cur_m: u64, bcnt: u64, vc: u64, fc: u64, cc: u64, idx: u64, k: u64, c_start: u64, c_end: u64, rgba_p: u64, mr_p: u64, err: i64), align 16
			let dp @ abi.s0, dlen @ abi.s1, outm @ abi.s2, bhsz @ abi.s3, pp @ abi.s4, ptr_tmp @ abi.s5
			dp = a0
			dlen = a1
			outm = a2
			mem64[stack + frame.max_m] = a3
			mem64[stack + frame.opt_p] = a4
			t0 = 0
			mem64[stack + frame.mcnt] = t0
			mem64[stack + frame.cur_m] = t0
			mem64[stack + frame.bcnt] = t0
			mem64[stack + frame.err] = t0

			if dp == 0 then
				a2 = abi0.REGI_ERR_INVAL
				mem64[stack + frame.err] = a2
			else
				a1 = mem64[stack + frame.max_m]
				if a1 >u 0 then
					if outm == 0 then
						a2 = abi0.REGI_ERR_INVAL
						mem64[stack + frame.err] = a2
					end
				end
			end

			// Parse header & reject big-endian ('V') files
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				a0 = dp
				a1 = dlen
				addr_stack @a2, frame.hinfo
				invoke parse_header
				if r0 ~= 0 then
					mem64[stack + frame.err] = r0
				else
					addr_stack @a2, frame.hinfo
					t0 = mem32[a2 + BlendHeaderInfo.little_end]
					if t0 ~= 1 then
						a2 = abi0.REGI_ERR_UNSUP
						mem64[stack + frame.err] = a2
					end
				end
			end

			// ---- PASS 1: Strict Overflow-Safe BHead Stream Validation + Structural DNA1 STRC Walk ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				addr_stack @t0, frame.hinfo
				bhsz = mem32[t0 + BlendHeaderInfo.bhead_size]
				t1 = mem32[t0 + BlendHeaderInfo.header_size]
				mem64[stack + frame.off] = t1

				repeat
					a0 = dp
					a1 = dlen
					a2 = mem64[stack + frame.off]
					a3 = bhsz
					addr_stack @a4, frame.bv
					invoke _blend_read_bhead
					if r0 <s 0 then
						mem64[stack + frame.err] = r0
						break
					end
					mem64[stack + frame.off] = r0

					addr_stack @a4, frame.bv
					t0 = mem32[a4 + BHeadView.code]
					movi @t1, BLEND_CODE_ENDB
					if t0 == t1 then
						break
					end

					t1 = mem64[stack + frame.bcnt]
					t1 += 1
					mem64[stack + frame.bcnt] = t1

					movi @t1, BLEND_CODE_DNA1
					if t0 == t1 then
						a0 = mem64[a4 + BHeadView.payload]
						a1 = mem64[a4 + BHeadView.len]
						invoke _blend_parse_dna1_strc
						addr_stack @t0, frame.hinfo
						mem32[t0 + BlendHeaderInfo.sdna_structs] = r0:32
					end
				until dp == 0

				addr_stack @a0, frame.hinfo
				t0 = mem64[stack + frame.bcnt]
				mem32[a0 + BlendHeaderInfo.block_count] = t0:32
			end

			// ---- PASS 2: Reconstruct Each ME Block via Native old_ptr Linkage ----
			t0 = mem64[stack + frame.err]
			if t0 == 0 then
				addr_stack @t0, frame.hinfo
				t1 = mem32[t0 + BlendHeaderInfo.header_size]
				mem64[stack + frame.off] = t1

				repeat
					a0 = dp
					a1 = dlen
					a2 = mem64[stack + frame.off]
					a3 = bhsz
					addr_stack @a4, frame.bv
					invoke _blend_read_bhead
					if r0 <s 0 then
						mem64[stack + frame.err] = r0
						break
					end
					mem64[stack + frame.off] = r0

					addr_stack @a4, frame.bv
					t0 = mem32[a4 + BHeadView.code]
					movi @t1, BLEND_CODE_ENDB
					if t0 == t1 then
						break
					end

					movi @t1, BLEND_CODE_ME
					if t0 == t1 then
						a0 = mem64[a4 + BHeadView.len]
						movi @t1, BlendMesh.SIZE
						if a0 <u t1 then
							a2 = abi0.REGI_ERR_INVAL
							mem64[stack + frame.err] = a2
							break
						end

						a0 = mem64[stack + frame.mcnt]
						a1 = mem64[stack + frame.max_m]
						if a0 <u a1 then
							pp = mem64[a4 + BHeadView.payload]

							// Validate non-negative counts & dynamic file-size OOM bounds
							t0 = mem32[pp + BlendMesh.totvert]
							mem64[stack + frame.vc] = t0
							t1 = t0
							t1 >>= 31
							if t1 ~= 0 then
								a2 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.err] = a2
								break
							end
							a2 = 12
							a3 = t0
							a3 *= a2
							if a3 >u dlen then
								a2 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.err] = a2
								break
							end

							t0 = mem32[pp + BlendMesh.totpoly]
							mem64[stack + frame.fc] = t0
							t1 = t0
							t1 >>= 31
							if t1 ~= 0 then
								a2 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.err] = a2
								break
							end
							a3 = t0
							a3 <<= 2
							if a3 >u dlen then
								a2 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.err] = a2
								break
							end

							t0 = mem32[pp + BlendMesh.totloop]
							mem64[stack + frame.cc] = t0
							t1 = t0
							t1 >>= 31
							if t1 ~= 0 then
								a2 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.err] = a2
								break
							end
							a3 = t0
							a3 <<= 2
							if a3 >u dlen then
								a2 = abi0.REGI_ERR_INVAL
								mem64[stack + frame.err] = a2
								break
							end

							// Initialize output EditMesh[mcnt]
							a0 = mem64[stack + frame.mcnt]
							t0 = abi0.EditMesh.SIZE
							a0 *= t0
							a0 += outm
							mem64[stack + frame.cur_m] = a0
							a1 = mem64[stack + frame.vc]
							if a1 <u 16 then
								a1 = 16
							end
							a2 = mem64[stack + frame.fc]
							if a2 <u 16 then
								a2 = 16
							end
							invoke em.init
							if r0 ~= 0 then
								mem64[stack + frame.err] = r0
								break
							end
							t0 = mem64[stack + frame.mcnt]
							t0 += 1
							mem64[stack + frame.mcnt] = t0

							// Save offset immediately after ME BHead for ID-scoped DATA lookups
							t0 = mem64[stack + frame.off]
							mem64[stack + frame.me_end] = t0

							// 2a. Resolve Material via ID-scoped ME.mat -> DATA(Material*[1]) -> global MA ID
							t0 = mem16[pp + BlendMesh.totcol]
							t1 = mem64[pp + BlendMesh.mat]
							if t0 >u 0 then
								if t1 ~= 0 then
									a0 = dp
									a1 = dlen
									a2 = bhsz
									a3 = mem64[stack + frame.me_end]
									a4 = t1
									addr_stack @a5, frame.sv
									invoke _blend_find_data_old_ptr
									if r0 ~= 0 then
										addr_stack @a5, frame.sv
										t0 = mem64[a5 + BHeadView.len]
										if t0 >=u 8 then
											t1 = mem64[a5 + BHeadView.payload]
											a4 = mem64[t1 + 0]
											if a4 ~= 0 then
												a0 = dp
												a1 = dlen
												addr_stack @a2, frame.hinfo
												movi @a3, BLEND_CODE_MA
												addr_stack @a5, frame.sv
												invoke _blend_find_id_old_ptr
												if r0 ~= 0 then
													addr_stack @a5, frame.sv
													t0 = mem64[a5 + BHeadView.len]
													movi @t1, BlendMaterial.SIZE
													if t0 >=u t1 then
														ptr_tmp = mem64[a5 + BHeadView.payload]

														a0 = mem32[ptr_tmp + BlendMaterial.r]
														invoke _blend_lin_f32_to_srgb_u8
														mem64[stack + frame.rgba_p] = r0

														a0 = mem32[ptr_tmp + BlendMaterial.g]
														invoke _blend_lin_f32_to_srgb_u8
														t0 = r0
														t0 <<= 8
														t1 = mem64[stack + frame.rgba_p]
														t1 |= t0
														mem64[stack + frame.rgba_p] = t1

														a0 = mem32[ptr_tmp + BlendMaterial.b]
														invoke _blend_lin_f32_to_srgb_u8
														t0 = r0
														t0 <<= 16
														t1 = mem64[stack + frame.rgba_p]
														t1 |= t0
														mem64[stack + frame.rgba_p] = t1

														a0 = mem32[ptr_tmp + BlendMaterial.a]
														movi @a1, BLEND_F64_255
														a2 = 255
														invoke _blend_f32_to_unorm
														t0 = r0
														t0 <<= 24
														t1 = mem64[stack + frame.rgba_p]
														t1 |= t0
														a0 = mem64[stack + frame.cur_m]
														mem32[a0 + abi0.EditMesh.mat_rgba] = t1:32

														a0 = mem32[ptr_tmp + BlendMaterial.metallic]
														movi @a1, BLEND_F64_65535
														movi @a2, 65535
														invoke _blend_f32_to_unorm
														mem64[stack + frame.mr_p] = r0

														a0 = mem32[ptr_tmp + BlendMaterial.roughness]
														movi @a1, BLEND_F64_65535
														movi @a2, 65535
														invoke _blend_f32_to_unorm
														t0 = r0
														t0 <<= 16
														t1 = mem64[stack + frame.mr_p]
														t1 |= t0
														a0 = mem64[stack + frame.cur_m]
														mem32[a0 + abi0.EditMesh.mat_mr] = t1:32
													end
												end
											end
										end
									end
								end
							end

							// 2a2. Primary Blender 5.4.0 AttributeStorage scan (ID-scoped DATA lookup)
							t0 = 0
							mem64[stack + frame.pos_ptr] = t0
							mem64[stack + frame.cv_ptr] = t0
							mem64[stack + frame.pos_as] = t0
							mem64[stack + frame.cv_as] = t0

							a4 = mem64[pp + BlendMesh.attribute_storage + BlendAttributeStorage.dna_attributes]
							t1 = mem32[pp + BlendMesh.attribute_storage + BlendAttributeStorage.dna_attributes_num]
							if a4 ~= 0 then
								if t1 == 0 then
									a2 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.err] = a2
									break
								end
								a0 = t1
								a0 >>= 16
								if a0 ~= 0 then
									a2 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.err] = a2
									break
								end

								a0 = dp
								a1 = dlen
								a2 = bhsz
								a3 = mem64[stack + frame.me_end]
								addr_stack @a5, frame.sv
								invoke _blend_find_data_old_ptr
								if r0 == 0 then
									a2 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.err] = a2
									break
								end

								addr_stack @a5, frame.sv
								t1 = mem32[pp + BlendMesh.attribute_storage + BlendAttributeStorage.dna_attributes_num]
								a0 = BlendAttribute.SIZE
								a0 *= t1
								a1 = mem64[a5 + BHeadView.len]
								if a0 >u a1 then
									a2 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.err] = a2
									break
								end

								// Walk Attribute[0..t1-1] for "position" and ".corner_vert"
								t0 = 0
								mem64[stack + frame.idx] = t0
								while t0 <u t1 do
									a0 = BlendAttribute.SIZE
									a0 *= t0
									addr_stack @a5, frame.sv
									a1 = mem64[a5 + BHeadView.payload]
									ptr_tmp = a1
									ptr_tmp += a0

									a0 = mem8[ptr_tmp + BlendAttribute.storage_type]
									if a0 == ATTR_STORAGE_ARRAY then
										a4 = mem64[ptr_tmp + BlendAttribute.name]
										a1 = mem64[ptr_tmp + BlendAttribute.data]
										if a4 ~= 0 then
											if a1 ~= 0 then
												a0 = dp
												a1 = dlen
												a2 = bhsz
												a3 = mem64[stack + frame.me_end]
												addr_stack @a5, frame.cv
												invoke _blend_find_data_old_ptr
												if r0 ~= 0 then
													a2 = mem16[ptr_tmp + BlendAttribute.data_type]
													a3 = mem8[ptr_tmp + BlendAttribute.domain]
													if a2 == ATTR_TYPE_FLOAT3 then
														if a3 == ATTR_DOMAIN_POINT then
															addr_stack @a5, frame.cv
															t0 = mem64[a5 + BHeadView.len]
															if t0 >=u 9 then
																a0 = mem64[a5 + BHeadView.payload]
																addr @a1, s_cd_position
																a2 = 9
																invoke mem.eq
																if r0 ~= 0 then
																	a0 = dp
																	a1 = dlen
																	a2 = bhsz
																	a3 = mem64[stack + frame.me_end]
																	a4 = mem64[ptr_tmp + BlendAttribute.data]
																	addr_stack @a5, frame.fv
																	invoke _blend_find_data_old_ptr
																	if r0 == 0 then
																		a2 = abi0.REGI_ERR_INVAL
																		mem64[stack + frame.err] = a2
																		break
																	end
																	addr_stack @a5, frame.fv
																	t0 = mem64[a5 + BHeadView.len]
																	if t0 <u BlendAttributeArray.SIZE then
																		a2 = abi0.REGI_ERR_INVAL
																		mem64[stack + frame.err] = a2
																		break
																	end
																	a1 = mem64[a5 + BHeadView.payload]
																	t0 = mem64[a1 + BlendAttributeArray.size]
																	t1 = mem64[stack + frame.vc]
																	if t0 <s 0 then
																		a2 = abi0.REGI_ERR_INVAL
																		mem64[stack + frame.err] = a2
																		break
																	elseif t0 <u t1 then
																		a2 = abi0.REGI_ERR_INVAL
																		mem64[stack + frame.err] = a2
																		break
																	end
																	t0 = mem64[a1 + BlendAttributeArray.data]
																	mem64[stack + frame.pos_ptr] = t0
																	t0 = 1
																	mem64[stack + frame.pos_as] = t0
																end
															end
														end
													elseif a2 == ATTR_TYPE_INT32 then
														if a3 == ATTR_DOMAIN_CORNER then
															addr_stack @a5, frame.cv
															t0 = mem64[a5 + BHeadView.len]
															if t0 >=u 13 then
																a0 = mem64[a5 + BHeadView.payload]
																addr @a1, s_cd_corner_vert
																a2 = 13
																invoke mem.eq
																if r0 ~= 0 then
																	a0 = dp
																	a1 = dlen
																	a2 = bhsz
																	a3 = mem64[stack + frame.me_end]
																	a4 = mem64[ptr_tmp + BlendAttribute.data]
																	addr_stack @a5, frame.fv
																	invoke _blend_find_data_old_ptr
																	if r0 == 0 then
																		a2 = abi0.REGI_ERR_INVAL
																		mem64[stack + frame.err] = a2
																		break
																	end
																	addr_stack @a5, frame.fv
																	t0 = mem64[a5 + BHeadView.len]
																	if t0 <u BlendAttributeArray.SIZE then
																		a2 = abi0.REGI_ERR_INVAL
																		mem64[stack + frame.err] = a2
																		break
																	end
																	a1 = mem64[a5 + BHeadView.payload]
																	t0 = mem64[a1 + BlendAttributeArray.size]
																	t1 = mem64[stack + frame.cc]
																	if t0 <s 0 then
																		a2 = abi0.REGI_ERR_INVAL
																		mem64[stack + frame.err] = a2
																		break
																	elseif t0 <u t1 then
																		a2 = abi0.REGI_ERR_INVAL
																		mem64[stack + frame.err] = a2
																		break
																	end
																	t0 = mem64[a1 + BlendAttributeArray.data]
																	mem64[stack + frame.cv_ptr] = t0
																	t0 = 1
																	mem64[stack + frame.cv_as] = t0
																end
															end
														end
													end
												end
											end
										end
									end

									t0 = mem64[stack + frame.idx]
									t0 += 1
									mem64[stack + frame.idx] = t0
									t1 = mem32[pp + BlendMesh.attribute_storage + BlendAttributeStorage.dna_attributes_num]
								end
								t0 = mem64[stack + frame.err]
								if t0 <s 0 then
									break
								end
							end

							// 2b. Resolve Vertex Positions (AttributeStorage primary -> CustomData vdata legacy fallback; ID-scoped)
							t0 = mem64[stack + frame.vc]
							if t0 >u 0 then
								ptr_tmp = mem64[stack + frame.pos_ptr]
								if ptr_tmp == 0 then
									a4 = mem64[pp + BlendMesh.vdata + BlendCustomData.layers]
									t1 = mem32[pp + BlendMesh.vdata + BlendCustomData.totlayer]
									if a4 == 0 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									elseif t1 == 0 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end
									a0 = t1
									a0 >>= 16
									if a0 ~= 0 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end

									a0 = dp
									a1 = dlen
									a2 = bhsz
									a3 = mem64[stack + frame.me_end]
									addr_stack @a5, frame.sv
									invoke _blend_find_data_old_ptr
									if r0 == 0 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end

									// Validate CustomDataLayer array byte size
									addr_stack @a5, frame.sv
									t1 = mem32[pp + BlendMesh.vdata + BlendCustomData.totlayer]
									a0 = BlendCustomDataLayer.SIZE
									a0 *= t1
									a1 = mem64[a5 + BHeadView.len]
									if a0 >u a1 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end

									// Scan vertex CustomDataLayers for CD_PROP_FLOAT3 + "position\0"
									t0 = 0
									mem64[stack + frame.idx] = t0
									while t0 <u t1 do
										a0 = BlendCustomDataLayer.SIZE
										a0 *= t0
										addr_stack @a5, frame.sv
										a1 = mem64[a5 + BHeadView.payload]
										a0 += a1
										a2 = mem32[a0 + BlendCustomDataLayer.type]
										if a2 == CD_PROP_FLOAT3 then
											a0 += BlendCustomDataLayer.name
											addr @a1, s_cd_position
											a2 = 9
											invoke mem.eq
											if r0 ~= 0 then
												t0 = mem64[stack + frame.idx]
												a0 = BlendCustomDataLayer.SIZE
												a0 *= t0
												addr_stack @a5, frame.sv
												a1 = mem64[a5 + BHeadView.payload]
												a0 += a1
												ptr_tmp = mem64[a0 + BlendCustomDataLayer.data]
												break
											end
										end
										t0 = mem64[stack + frame.idx]
										t0 += 1
										mem64[stack + frame.idx] = t0
										t1 = mem32[pp + BlendMesh.vdata + BlendCustomData.totlayer]
									end
								end

								if ptr_tmp == 0 then
									a2 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.err] = a2
									break
								end

								// Find vec3f[vc] DATA block (ID-scoped to this ME)
								a0 = dp
								a1 = dlen
								a2 = bhsz
								a3 = mem64[stack + frame.me_end]
								a4 = ptr_tmp
								addr_stack @a5, frame.sv
								invoke _blend_find_data_old_ptr
								if r0 == 0 then
									a2 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.err] = a2
									break
								end

								// Strict overflow-safe bounds
								addr_stack @a5, frame.sv
								t0 = mem64[stack + frame.pos_as]
								if t0 ~= 0 then
									// AttributeStorage raw/typed array: require vc * 12 <= blen
									t1 = mem64[stack + frame.vc]
									a0 = 12
									a0 *= t1
									a1 = mem64[a5 + BHeadView.len]
									if a0 >u a1 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end
								else
									// Legacy CustomData typed array: require bnr >= vc AND bnr * 12 <= blen
									t0 = mem64[a5 + BHeadView.nr]
									t1 = mem64[stack + frame.vc]
									if t0 <u t1 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end
									movi @a0, 0x0AAAAAAAAAAAAAAA
									if t0 >u a0 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end
									a0 = 12
									a0 *= t0
									a1 = mem64[a5 + BHeadView.len]
									if a0 >u a1 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end
								end

								// Decode vc vec3f vertices (f32 -> f64) into EditMesh
								ptr_tmp = mem64[a5 + BHeadView.payload]
								t0 = 0
								mem64[stack + frame.idx] = t0
								t1 = mem64[stack + frame.vc]
								while t0 <u t1 do
									a0 = 12
									a0 *= t0
									a0 += ptr_tmp
									a0 = mem32[a0 + 0]
									invoke fm.from_f32
									mem64[stack + frame.c_start] = r0

									t0 = mem64[stack + frame.idx]
									a0 = 12
									a0 *= t0
									a0 += ptr_tmp
									a0 = mem32[a0 + 4]
									invoke fm.from_f32
									mem64[stack + frame.c_end] = r0

									t0 = mem64[stack + frame.idx]
									a0 = 12
									a0 *= t0
									a0 += ptr_tmp
									a0 = mem32[a0 + 8]
									invoke fm.from_f32

									a3 = r0
									a2 = mem64[stack + frame.c_end]
									a1 = mem64[stack + frame.c_start]
									a0 = mem64[stack + frame.cur_m]
									invoke em.add_vertex
									if r0 <s 0 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end

									t0 = mem64[stack + frame.idx]
									t0 += 1
									mem64[stack + frame.idx] = t0
									t1 = mem64[stack + frame.vc]
								end
								t0 = mem64[stack + frame.err]
								if t0 <s 0 then
									break
								end
							end

							// 2c. Resolve Faces (AttributeStorage ".corner_vert" primary -> ldata fallback) + poly_offset_indices
							t0 = mem64[stack + frame.fc]
							if t0 >u 0 then
								ptr_tmp = mem64[stack + frame.cv_ptr]
								if ptr_tmp == 0 then
									a4 = mem64[pp + BlendMesh.ldata + BlendCustomData.layers]
									t1 = mem32[pp + BlendMesh.ldata + BlendCustomData.totlayer]
									if a4 == 0 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									elseif t1 == 0 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end
									a0 = t1
									a0 >>= 16
									if a0 ~= 0 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end

									a0 = dp
									a1 = dlen
									a2 = bhsz
									a3 = mem64[stack + frame.me_end]
									addr_stack @a5, frame.sv
									invoke _blend_find_data_old_ptr
									if r0 == 0 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end

									addr_stack @a5, frame.sv
									t1 = mem32[pp + BlendMesh.ldata + BlendCustomData.totlayer]
									a0 = BlendCustomDataLayer.SIZE
									a0 *= t1
									a1 = mem64[a5 + BHeadView.len]
									if a0 >u a1 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end

									// Scan corner CustomDataLayers for CD_PROP_INT32 + ".corner_vert\0"
									t0 = 0
									mem64[stack + frame.idx] = t0
									while t0 <u t1 do
										a0 = BlendCustomDataLayer.SIZE
										a0 *= t0
										addr_stack @a5, frame.sv
										a1 = mem64[a5 + BHeadView.payload]
										a0 += a1
										a2 = mem32[a0 + BlendCustomDataLayer.type]
										if a2 == CD_PROP_INT32 then
											a0 += BlendCustomDataLayer.name
											addr @a1, s_cd_corner_vert
											a2 = 13
											invoke mem.eq
											if r0 ~= 0 then
												t0 = mem64[stack + frame.idx]
												a0 = BlendCustomDataLayer.SIZE
												a0 *= t0
												addr_stack @a5, frame.sv
												a1 = mem64[a5 + BHeadView.payload]
												a0 += a1
												ptr_tmp = mem64[a0 + BlendCustomDataLayer.data]
												break
											end
										end
										t0 = mem64[stack + frame.idx]
										t0 += 1
										mem64[stack + frame.idx] = t0
										t1 = mem32[pp + BlendMesh.ldata + BlendCustomData.totlayer]
									end
								end

								if ptr_tmp == 0 then
									a2 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.err] = a2
									break
								end

								// Find corner_vert DATA block (ID-scoped) -> frame.cv
								a0 = dp
								a1 = dlen
								a2 = bhsz
								a3 = mem64[stack + frame.me_end]
								a4 = ptr_tmp
								addr_stack @a5, frame.cv
								invoke _blend_find_data_old_ptr
								if r0 == 0 then
									a2 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.err] = a2
									break
								end

								// Strict overflow-safe bounds
								addr_stack @a5, frame.cv
								t0 = mem64[stack + frame.cv_as]
								if t0 ~= 0 then
									t1 = mem64[stack + frame.cc]
									a0 = t1
									a0 <<= 2
									a1 = mem64[a5 + BHeadView.len]
									if a0 >u a1 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end
								else
									t0 = mem64[a5 + BHeadView.nr]
									t1 = mem64[stack + frame.cc]
									if t0 <u t1 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end
									a0 = t0
									a0 >>= 62
									if a0 ~= 0 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end
									a0 = t0
									a0 <<= 2
									a1 = mem64[a5 + BHeadView.len]
									if a0 >u a1 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end
								end

								// Find poly_offset_indices DATA block (ID-scoped) -> frame.fv
								a4 = mem64[pp + BlendMesh.poly_offset_indices]
								if a4 == 0 then
									a2 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.err] = a2
									break
								end
								a0 = dp
								a1 = dlen
								a2 = bhsz
								a3 = mem64[stack + frame.me_end]
								addr_stack @a5, frame.fv
								invoke _blend_find_data_old_ptr
								if r0 == 0 then
									a2 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.err] = a2
									break
								end

								// Validate (fc + 1) * 4 <= fv.len
								addr_stack @a5, frame.fv
								t0 = mem64[stack + frame.fc]
								t0 += 1
								t0 <<= 2
								a1 = mem64[a5 + BHeadView.len]
								if t0 >u a1 then
									a2 = abi0.REGI_ERR_INVAL
									mem64[stack + frame.err] = a2
									break
								end

								// Reconstruct triangles (with fan triangulation for any n-gon face)
								addr_stack @a5, frame.cv
								ptr_tmp = mem64[a5 + BHeadView.payload]
								t0 = 0
								mem64[stack + frame.idx] = t0
								t1 = mem64[stack + frame.fc]
								while t0 <u t1 do
									addr_stack @a5, frame.fv
									a0 = mem64[a5 + BHeadView.payload]
									a1 = t0
									a1 <<= 2
									a2 = mem32[a0 + a1]
									a1 += 4
									a3 = mem32[a0 + a1]
									mem64[stack + frame.c_start] = a2
									mem64[stack + frame.c_end] = a3

									// Validate 0 <= c_start <= c_end <= cc
									t1 = mem64[stack + frame.cc]
									if a2 >u a3 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									elseif a3 >u t1 then
										a2 = abi0.REGI_ERR_INVAL
										mem64[stack + frame.err] = a2
										break
									end

									a0 = a3
									a0 -= a2                // face corner count
									if a0 >=u 3 then
										t0 = 1
										mem64[stack + frame.k] = t0
										a0 -= 1             // limit = fsize - 1; loop k = 1 .. fsize - 2
										while t0 <u a0 do
											// Load corner indices i0=c[start], i1=c[start+k], i2=c[start+k+1]
											t1 = mem64[stack + frame.c_start]
											a1 = t1
											a1 <<= 2
											a1 = mem32[ptr_tmp + a1]

											a2 = t1
											a2 += t0
											a2 <<= 2
											a2 = mem32[ptr_tmp + a2]

											a3 = t1
											a3 += t0
											a3 += 1
											a3 <<= 2
											a3 = mem32[ptr_tmp + a3]

											// Strict vertex bounds check: i0, i1, i2 < vc
											a4 = mem64[stack + frame.vc]
											if a1 >=u a4 then
												a2 = abi0.REGI_ERR_INVAL
												mem64[stack + frame.err] = a2
												break
											elseif a2 >=u a4 then
												a2 = abi0.REGI_ERR_INVAL
												mem64[stack + frame.err] = a2
												break
											elseif a3 >=u a4 then
												a2 = abi0.REGI_ERR_INVAL
												mem64[stack + frame.err] = a2
												break
											end

											a0 = mem64[stack + frame.cur_m]
											a4 = 0
											invoke em.add_triangle
											if r0 <s 0 then
												a2 = abi0.REGI_ERR_INVAL
												mem64[stack + frame.err] = a2
												break
											end

											t0 = mem64[stack + frame.k]
											t0 += 1
											mem64[stack + frame.k] = t0
											a0 = mem64[stack + frame.c_end]
											t1 = mem64[stack + frame.c_start]
											a0 -= t1
											a0 -= 1
										end
										t0 = mem64[stack + frame.err]
										if t0 <s 0 then
											break
										end
									end

									t0 = mem64[stack + frame.idx]
									t0 += 1
									mem64[stack + frame.idx] = t0
									t1 = mem64[stack + frame.fc]
								end
								t0 = mem64[stack + frame.err]
								if t0 <s 0 then
									break
								end
							end
						end
					end
				until dp == 0

				a1 = mem64[stack + frame.opt_p]
				if a1 ~= 0 then
					a0 = a1
					addr_stack @a1, frame.hinfo
					a2 = BlendHeaderInfo.SIZE
					invoke mem.copy
				end
			end

			t0 = mem64[stack + frame.err]
			if t0 <s 0 then
				t1 = 0
				mem64[stack + frame.idx] = t1
				a1 = mem64[stack + frame.mcnt]
				while t1 <u a1 do
					a0 = t1
					a2 = abi0.EditMesh.SIZE
					a0 *= a2
					a0 += outm
					invoke em.free
					t1 = mem64[stack + frame.idx]
					t1 += 1
					mem64[stack + frame.idx] = t1
					a1 = mem64[stack + frame.mcnt]
				end
				r0 = mem64[stack + frame.err]
			else
				r0 = mem64[stack + frame.mcnt]
			end
		end
		ret
	end

end
