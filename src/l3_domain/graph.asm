// src/l3_domain/graph.asm — Layer 3: Unified Demand-Evaluated Acyclic Graph Engine (geo / shader / comp / tex)
// Dependencies: src/l0_abi/core.asm, src/l2_core/{f64_ops,eval_graph}.asm, std/mem.asm
// Regions: text (0 bytes emitted on import; 100% portable dual-arch sysv_x64 & aapcs64, zero recursion!)

import "l0_abi/core.asm" as abi0
import "l2_core/f64_ops.asm" as fm
import "l2_core/eval_graph.asm" as eg
import "l2_core/edit_mesh.asm" as em
import "std/mem.hydro" as mem
import "std/os/vm.asm" as vm

MAX_NODES     = 64
MAX_LINKS     = 128
EG_SCRATCH_SZ = 24576                 // 6 pages >= eg.EvalGraph.SIZE (22568 B)
F64_DIV_EPS   = 0x3D719799812DEA11    // +1e-12
F64_NDIV_EPS  = 0xBD719799812DEA11    // -1e-12
F64_INV_2P53  = 0x3CA0000000000000    // 2^-53
F64_PT_NINE   = 0x3FECCCCCCCCCCCCD    // 0.9

// Graph domains
enum Domain
	GEO
	SHADER
	COMP
	TEX
end

// Node opcodes
enum NodeOp
	CONST = 1
	INPUT
	ADD
	SUB
	MUL
	DIV
	MIN
	MAX
	SIN
	COS
	ABS
	CLAMP
	MIX
	OUTPUT
end

// Node descriptor (64 bytes = 1 cache line)
struct GraphNode, layout=c
	op:         u32                     // +0   GN_*
	eval_flag:  u32                     // +4   1 if evaluated in last demand pass
	in0:        i32                     // +8   producer node idx or -1
	in1:        i32                     // +12  producer node idx or -1
	in2:        i32                     // +16  producer node idx or -1
	_pad0:      u32                     // +20
	p0:         u64                     // +24  f64 inline param 0
	p1:         u64                     // +32  f64 inline param 1
	out_val:    u64                     // +40  cached f64 result
	eval_epoch: u64                     // +48  monotonic evaluation counter
	_reserved:  u64                     // +56..63
end
assert GraphNode.SIZE == 64

// Caller-owned NodeGraph (4,160 bytes)
struct NodeGraph, layout=c
	domain:     u32                     // +0   NG_DOM_*
	node_count: u32                     // +4
	epoch:      u64                     // +8
	_pad:       u64[6]                  // +16..63
	nodes:      u8[4096]                // +64  64 * 64 B GraphNode array
end
assert NodeGraph.SIZE == 4160

// ---- Contracts ----

contract init
	inputs    abi.arg0, abi.arg1
	outputs   none
	clobbers  abi.volatile_gp, flags
	stack_max 64
	stack_net 0
end

contract add_node
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.arg1, abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

contract link
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0
	clobbers  abi.t0, abi.t1, flags
	stack_max 0
	stack_net 0
end

// ng_eval_demand(arg0=*NodeGraph, arg1=out_node_idx, arg2=ext_input_f64, arg3=*eg.EvalGraph scratch)
//   -> (ret0=f64_bits, ret1=eval_count_or_err)
contract eval_demand
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

// ng_eval_batch_f64(arg0=*NodeGraph, arg1=out_node_idx, arg2=*u64 in_f64, arg3=*u64 out_f64, arg4=count, arg5=*eg.EvalGraph scratch) -> ret0=REGI_OK|err
contract eval_batch_f64
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

// _ng_compile_demand(arg0=*NodeGraph, arg1=out_idx, arg2=*eg.EvalGraph scratch, arg3=*u32 out_active_ord)
//   -> (ret0=active_count, ret1=REGI_OK|err)
contract _ng_compile_demand
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 1024
	stack_net 0
end

// _ng_exec_schedule(arg0=*NodeGraph, arg1=out_idx, arg2=ext_x, arg3=*u32 active_ord, arg4=active_count)
//   -> (ret0=val_f64, ret1=eval_count)
contract _ng_exec_schedule
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// _ng_exec_schedule_core(arg0=*NodeGraph, arg1=out_idx, arg2=ext_x_or_xyz_ptr, arg3=*u32 active_ord, arg4=active_count, arg5=is_xyz_mode)
//   -> (ret0=val_f64, ret1=eval_count)
contract _ng_exec_schedule_core
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   abi.ret0, abi.ret1
	clobbers  abi.volatile, flags
	stack_max 512
	stack_net 0
end

// _ng_splitmix_f64(arg0=*u64 rng_state) -> ret0=f64 in [0.0, 1.0)
contract _ng_splitmix_f64
	inputs    abi.arg0
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// eval_mesh_field(arg0=*NodeGraph g, arg1=*abi0.EditMesh mesh, arg2=axis_mode_u64) -> ret0=REGI_OK|err
// axis_mode: 0=X, 1=Y, 2=Z, 3=normal_displace (area-weighted outward vertex normal)
contract eval_mesh_field
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 2048
	stack_net 0
end

// geo_scatter_instances(arg0=*abi0.EditMesh surface, arg1=*abi0.EditMesh inst, arg2=count_u64, arg3=seed_u64, arg4=*abi0.EditMesh out_mesh) -> ret0=REGI_OK|err
contract geo_scatter_instances
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 1536
	stack_net 0
end

region text

// ng_init(arg0=*NodeGraph, arg1=domain)
align 4
init:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		frame save abi.lr, abi.s0, abi.s1, align 16
			let ng @ abi.s0, dom @ abi.s1
			ng = a0
			dom = a1
			movi @a1, NodeGraph.SIZE
			invoke mem.zero
			mem32[ng + NodeGraph.domain] = dom:32
		end
		ret
	end

// ng_add_node(arg0=*NodeGraph, arg1=op, arg2=p0_f64, arg3=p1_f64) -> ret0=node_idx or -1
align 4
add_node:
	do
		let ng @ abi.arg0, op @ abi.arg1, p0 @ abi.arg2, p1 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		t0 = mem32[ng + NodeGraph.node_count]
		if t0 >=u MAX_NODES then
			r0 = -1
		else
			t1 = t0
			t1 <<= 6                            // * 64 B
			t1 += ng
			mem32[t1 + NodeGraph.nodes + GraphNode.op] = op:32
			mem64[t1 + NodeGraph.nodes + GraphNode.p0] = p0
			mem64[t1 + NodeGraph.nodes + GraphNode.p1] = p1
			op = -1
			mem32[t1 + NodeGraph.nodes + GraphNode.in0] = op:32
			mem32[t1 + NodeGraph.nodes + GraphNode.in1] = op:32
			mem32[t1 + NodeGraph.nodes + GraphNode.in2] = op:32
			t1 = t0
			t1 += 1
			mem32[ng + NodeGraph.node_count] = t1:32
			r0 = t0
		end
		ret
	end

// ng_link(arg0=*NodeGraph, arg1=src_idx, arg2=dst_idx, arg3=dst_slot 0|1|2) -> ret0=REGI_OK|err
align 4
link:
	do
		let ng @ abi.arg0, src @ abi.arg1, dst @ abi.arg2, slot @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		t0 = mem32[ng + NodeGraph.node_count]
		if src >=u t0 then
			r0 = abi0.REGI_ERR_INVAL
		elseif dst >=u t0 then
			r0 = abi0.REGI_ERR_INVAL
		elseif src == dst then
			r0 = abi0.REGI_ERR_CYCLE
		elseif slot >u 2 then
			r0 = abi0.REGI_ERR_INVAL
		else
			t1 = dst
			t1 <<= 6
			t1 += ng
			if slot == 0 then
				mem32[t1 + NodeGraph.nodes + GraphNode.in0] = src:32
			elseif slot == 1 then
				mem32[t1 + NodeGraph.nodes + GraphNode.in1] = src:32
			else
				mem32[t1 + NodeGraph.nodes + GraphNode.in2] = src:32
			end
			r0 = abi0.REGI_OK
		end
		ret
	end

// _ng_compile_demand(arg0=*NodeGraph, arg1=out_idx, arg2=*eg.EvalGraph scratch, arg3=*u32 out_active_ord)
//   -> (ret0=active_count, ret1=REGI_OK|err)
// Marks ONLY ancestors reachable backward from out_idx, schedules via Kahn EvalGraph (rejecting cycles!),
// and compacts the reachable schedule into out_active_ord.
align 4
_ng_compile_demand:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(reach: u8[64], q: u32[64], ord: u32[64], out_i: u64, ncnt: u64, qh: u64, qt: u64, out_ord: u64, acnt: u64), align 16
			let ng @ abi.s0, g @ abi.s1, i @ abi.s2, np @ abi.s3
			ng = a0
			mem64[stack + frame.out_i] = a1
			g = a2
			mem64[stack + frame.out_ord] = a3

			t0 = mem32[ng + NodeGraph.node_count]
			mem64[stack + frame.ncnt] = t0
			if a1 >=u t0 then
				r0 = 0
				r1 = abi0.REGI_ERR_INVAL
			else
				// 1. Backward BFS from out_idx to mark reachable ancestors only!
				addr_stack @a0, frame.reach
				a1 = 64
				invoke mem.zero

				t0 = mem64[stack + frame.out_i]
				addr_stack @a0, frame.reach
				t1 = 1
				mem8[a0 + t0] = t1
				addr_stack @a0, frame.q
				mem32[a0] = t0:32
				t0 = 0
				mem64[stack + frame.qh] = t0
				t0 = 1
				mem64[stack + frame.qt] = t0

				t0 = mem64[stack + frame.qh]
				t1 = mem64[stack + frame.qt]
				while t0 <u t1 do
					addr_stack @a0, frame.q
					a1 = t0
					a1 <<= 2
					a1 = mem32[a0 + a1]
					t0 += 1
					mem64[stack + frame.qh] = t0

					np = a1
					np <<= 6
					np += ng
					np += NodeGraph.nodes

					// Check in0, in1, in2
					i = 0
					while i <u 3 do
						a0 = i
						a0 <<= 2
						a0 += np
						a1 = mem32[a0 + GraphNode.in0]
						if a1 <u MAX_NODES then
							addr_stack @a2, frame.reach
							t0 = mem8[a2 + a1]
							if t0 == 0 then
								t0 = 1
								mem8[a2 + a1] = t0
								t1 = mem64[stack + frame.qt]
								a0 = t1
								a0 <<= 2
								addr_stack @a2, frame.q
								mem32[a2 + a0] = a1:32
								t1 += 1
								mem64[stack + frame.qt] = t1
							end
						end
						i += 1
					end

					t0 = mem64[stack + frame.qh]
					t1 = mem64[stack + frame.qt]
				end

				// 2. Build EvalGraph over all nodes & run Kahn topological sort (catches cycles!)
				a0 = g
				invoke eg.init
				i = 0
				t1 = mem64[stack + frame.ncnt]
				while i <u t1 do
					// Clear eval_flag on every node
					np = i
					np <<= 6
					np += ng
					t0 = 0
					mem32[np + NodeGraph.nodes + GraphNode.eval_flag] = t0:32
					a0 = g
					a1 = i
					a2 = eg.DIRTY_NODE
					invoke eg.add_node
					i += 1
					t1 = mem64[stack + frame.ncnt]
				end

				i = 0
				t1 = mem64[stack + frame.ncnt]
				while i <u t1 do
					np = i
					np <<= 6
					np += ng
					np += NodeGraph.nodes

					a1 = mem32[np + GraphNode.in0]
					if a1 <u MAX_NODES then
						a0 = g
						a2 = i
						a3 = eg.DIRTY_NODE
						invoke eg.add_edge
					end
					a1 = mem32[np + GraphNode.in1]
					if a1 <u MAX_NODES then
						a0 = g
						a2 = i
						a3 = eg.DIRTY_NODE
						invoke eg.add_edge
					end
					a1 = mem32[np + GraphNode.in2]
					if a1 <u MAX_NODES then
						a0 = g
						a2 = i
						a3 = eg.DIRTY_NODE
						invoke eg.add_edge
					end
					i += 1
					t1 = mem64[stack + frame.ncnt]
				end

				a0 = g
				addr_stack @a1, frame.ord
				a2 = 0
				invoke eg.schedule
				if r1 ~= abi0.REGI_OK then
					r0 = 0
				else
					// Compact ONLY reachable nodes into out_active_ord in Kahn topological order
					t0 = 0
					mem64[stack + frame.acnt] = t0
					i = 0
					t1 = mem64[stack + frame.ncnt]
					while i <u t1 do
						a0 = i
						a0 <<= 2
						addr_stack @a1, frame.ord
						a2 = mem32[a1 + a0]
						addr_stack @a0, frame.reach
						t0 = mem8[a0 + a2]
						if t0 ~= 0 then
							t0 = mem64[stack + frame.acnt]
							a0 = t0
							a0 <<= 2
							a1 = mem64[stack + frame.out_ord]
							mem32[a1 + a0] = a2:32
							t0 += 1
							mem64[stack + frame.acnt] = t0
						end
						i += 1
						t1 = mem64[stack + frame.ncnt]
					end
					r0 = mem64[stack + frame.acnt]
					r1 = abi0.REGI_OK
				end
			end
		end
		ret
	end

// _ng_exec_schedule(arg0=*NodeGraph, arg1=out_idx, arg2=ext_x, arg3=*u32 active_ord, arg4=active_count)
//   -> (ret0=val_f64, ret1=eval_count)
align 4
_ng_exec_schedule:
	do
		let a5 @ abi.arg5
		a5 = 0
		tail_invoke _ng_exec_schedule_core
	end

// _ng_exec_schedule_core(arg0=*NodeGraph, arg1=out_idx, arg2=ext_x_or_xyz_ptr, arg3=*u32 active_ord, arg4=active_count, arg5=is_xyz_mode)
//   -> (ret0=val_f64, ret1=eval_count)
align 4
_ng_exec_schedule_core:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(out_i: u64, ext_x: u64, acnt: u64, xyz_m: u64, va: u64, vb: u64, vc: u64), align 16
			let ng @ abi.s0, aord @ abi.s1, i @ abi.s2, np @ abi.s3
			ng = a0
			mem64[stack + frame.out_i] = a1
			mem64[stack + frame.ext_x] = a2
			aord = a3
			mem64[stack + frame.acnt] = a4
			mem64[stack + frame.xyz_m] = a5

			i = 0
			t1 = mem64[stack + frame.acnt]
			while i <u t1 do
				a0 = i
				a0 <<= 2
				a2 = mem32[aord + a0]
				np = a2
				np <<= 6
				np += ng
				np += NodeGraph.nodes

				// Fetch in0, in1, in2 cached values (default 0.0)
				t0 = 0
				mem64[stack + frame.va] = t0
				mem64[stack + frame.vb] = t0
				mem64[stack + frame.vc] = t0
				a0 = mem32[np + GraphNode.in0]
				if a0 <u MAX_NODES then
					a0 <<= 6
					a0 += ng
					a0 = mem64[a0 + NodeGraph.nodes + GraphNode.out_val]
					mem64[stack + frame.va] = a0
				end
				a0 = mem32[np + GraphNode.in1]
				if a0 <u MAX_NODES then
					a0 <<= 6
					a0 += ng
					a0 = mem64[a0 + NodeGraph.nodes + GraphNode.out_val]
					mem64[stack + frame.vb] = a0
				end
				a0 = mem32[np + GraphNode.in2]
				if a0 <u MAX_NODES then
					a0 <<= 6
					a0 += ng
					a0 = mem64[a0 + NodeGraph.nodes + GraphNode.out_val]
					mem64[stack + frame.vc] = a0
				end

				t0 = mem32[np + GraphNode.op]
				match t0
					when NodeOp.CONST then
						r0 = mem64[np + GraphNode.p0]
					when NodeOp.INPUT then
						t1 = mem64[stack + frame.xyz_m]
						if t1 == 0 then
							r0 = mem64[stack + frame.ext_x]
						else
							// Mesh field INPUT binding: p0=0 -> x, p0=1 -> y, p0=2 -> z, p0=3 -> hypot(x,y)
							t0 = mem64[np + GraphNode.p0]
							t1 = mem64[stack + frame.ext_x]
							if t0 == 1 then
								r0 = mem64[t1 + 8]
							elseif t0 == 2 then
								r0 = mem64[t1 + 16]
							elseif t0 == 3 then
								a0 = mem64[t1 + 0]
								a1 = mem64[t1 + 8]
								invoke fm.hypot
							else
								movi @a0, 0x3FF0000000000000
								movi @a1, 0x4000000000000000
								movi @a2, 0x4008000000000000
								if t0 == a0 then
									r0 = mem64[t1 + 8]
								elseif t0 == a1 then
									r0 = mem64[t1 + 16]
								elseif t0 == a2 then
									a0 = mem64[t1 + 0]
									a1 = mem64[t1 + 8]
									invoke fm.hypot
								else
									r0 = mem64[t1 + 0]
								end
							end
						end
					when NodeOp.ADD then
						a0 = mem64[stack + frame.va]
						a1 = mem64[stack + frame.vb]
						invoke fm.add
					when NodeOp.SUB then
						a0 = mem64[stack + frame.va]
						a1 = mem64[stack + frame.vb]
						invoke fm.sub
					when NodeOp.MUL then
						a0 = mem64[stack + frame.va]
						a1 = mem64[stack + frame.vb]
						invoke fm.mul
					when NodeOp.DIV then
						// Guard |in1| < 1e-12: clamp denominator magnitude to 1e-12 with preserved sign!
						a0 = mem64[stack + frame.vb]
						invoke fm.abs
						a0 := r0
						movi @a1, F64_DIV_EPS
						invoke fm.cmp_lt
						if r0 ~= 0 then
							a0 = mem64[stack + frame.vb]
							a1 = 0
							invoke fm.cmp_lt
							if r0 ~= 0 then
								movi @t0, F64_NDIV_EPS
							else
								movi @t0, F64_DIV_EPS
							end
							mem64[stack + frame.vb] = t0
						end
						a0 = mem64[stack + frame.va]
						a1 = mem64[stack + frame.vb]
						invoke fm.div
					when NodeOp.MIN then
						a0 = mem64[stack + frame.va]
						a1 = mem64[stack + frame.vb]
						invoke fm.min
					when NodeOp.MAX then
						a0 = mem64[stack + frame.va]
						a1 = mem64[stack + frame.vb]
						invoke fm.max
					when NodeOp.SIN then
						a0 = mem64[stack + frame.va]
						invoke fm.sin
					when NodeOp.COS then
						a0 = mem64[stack + frame.va]
						invoke fm.cos
					when NodeOp.ABS then
						a0 = mem64[stack + frame.va]
						invoke fm.abs
					when NodeOp.CLAMP then
						a0 = mem64[stack + frame.va]
						a1 = mem64[np + GraphNode.p0]
						invoke fm.max
						a0 := r0
						a1 = mem64[np + GraphNode.p1]
						invoke fm.min
					when NodeOp.MIX then
						// va + vc * (vb - va)
						a0 = mem64[stack + frame.vb]
						a1 = mem64[stack + frame.va]
						invoke fm.sub
						a0 := r0
						a1 = mem64[stack + frame.vc]
						invoke fm.mul
						a0 := r0
						a1 = mem64[stack + frame.va]
						invoke fm.add
					else
						r0 = mem64[stack + frame.va]
				end

				mem64[np + GraphNode.out_val] = r0
				t0 = 1
				mem32[np + GraphNode.eval_flag] = t0:32
				i += 1
				t1 = mem64[stack + frame.acnt]
			end

			t0 = mem64[stack + frame.out_i]
			t0 <<= 6
			t0 += ng
			r0 = mem64[t0 + NodeGraph.nodes + GraphNode.out_val]
			r1 = mem64[stack + frame.acnt]
		end
		ret
	end

// ng_eval_demand(arg0=*NodeGraph, arg1=out_idx, arg2=ext_in_f64, arg3=*eg.EvalGraph scratch) -> (ret0=val_f64, ret1=eval_count_or_err)
align 4
eval_demand:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0, r1 @ abi.ret1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, locals(aord: u32[64]), align 16
			let ng @ abi.s0, out_i @ abi.s1, ext_x @ abi.s2
			ng = a0
			out_i = a1
			ext_x = a2

			a0 = ng
			a1 = out_i
			a2 = a3
			addr_stack @a3, frame.aord
			invoke _ng_compile_demand
			if r1 == abi0.REGI_OK then
				a4 = r0
				a0 = ng
				a1 = out_i
				a2 = ext_x
				addr_stack @a3, frame.aord
				invoke _ng_exec_schedule
			end
		end
		ret
	end

// ng_eval_batch_f64(arg0=*NodeGraph, arg1=out_idx, arg2=*u64 in_arr, arg3=*u64 out_arr, arg4=count, arg5=*eg.EvalGraph scratch) -> ret0=REGI_OK|err
// Compiles backward BFS + Kahn topological schedule ONCE per batch, then executes it N times!
align 4
eval_batch_f64:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(aord: u32[64], ngp: u64, out_i: u64, g_p: u64, cnt: u64, acnt: u64), align 16
			let in_p @ abi.s0, out_p @ abi.s1, i @ abi.s2, err @ abi.s3
			mem64[stack + frame.ngp] = a0
			mem64[stack + frame.out_i] = a1
			in_p = a2
			out_p = a3
			mem64[stack + frame.cnt] = a4
			mem64[stack + frame.g_p] = a5
			err = abi0.REGI_OK

			t0 = mem64[stack + frame.cnt]
			if t0 >u 0 then
				// Hoisted ONCE per batch: backward BFS + EvalGraph Kahn topological sort!
				a0 = mem64[stack + frame.ngp]
				a1 = mem64[stack + frame.out_i]
				a2 = mem64[stack + frame.g_p]
				addr_stack @a3, frame.aord
				invoke _ng_compile_demand
				if r1 ~= abi0.REGI_OK then
					err = r1
				else
					mem64[stack + frame.acnt] = r0
					i = 0
					t0 = mem64[stack + frame.cnt]
					while i <u t0 do
						a0 = mem64[stack + frame.ngp]
						a1 = mem64[stack + frame.out_i]
						a2 = i
						a2 <<= 3
						a2 = mem64[in_p + a2]
						addr_stack @a3, frame.aord
						a4 = mem64[stack + frame.acnt]
						invoke _ng_exec_schedule
						t0 = i
						t0 <<= 3
						mem64[out_p + t0] = r0
						i += 1
						t0 = mem64[stack + frame.cnt]
					end
				end
			end
			r0 = err
		end
		ret
	end

// _ng_splitmix_f64(arg0=*u64 rng_state) -> ret0=f64 in [0.0, 1.0)
align 4
_ng_splitmix_f64:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, align 16
			t0 = mem64[a0]
			movi @t1, 0x9E3779B97F4A7C15
			t0 += t1
			mem64[a0] = t0

			t1 = t0
			t1 >>= 30
			t0 ^= t1
			movi @t1, 0xBF58476D1CE4E5B9
			t0 *= t1

			t1 = t0
			t1 >>= 27
			t0 ^= t1
			movi @t1, 0x94D049BB133111EB
			t0 *= t1

			t1 = t0
			t1 >>= 31
			t0 ^= t1

			t0 >>= 11
			a0 = t0
			invoke fm.from_i64
			a0 := r0
			movi @a1, F64_INV_2P53
			invoke fm.mul
		end
		ret
	end

// eval_mesh_field(arg0=*NodeGraph g, arg1=*abi0.EditMesh mesh, arg2=axis_mode_u64) -> ret0=REGI_OK|err
// Compiles demand schedule ONCE, then evaluates per vertex with INPUT binding (p0: 0=x, 1=y, 2=z, 3=hypot(x,y))
// to displace every vertex along X (0), Y (1), Z (2), or its area-weighted outward vertex normal (3)!
align 4
eval_mesh_field:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0, r1 @ abi.ret1
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(aord: u32[64], xyz: u8[24], e1: u8[24], e2: u8[24], fn: u8[24], out_i: u64, acnt: u64, vcnt: u64, tcnt: u64, vx_p: u64, vy_p: u64, vz_p: u64, eg_p: u64, vn_p: u64, vn_sz: u64, t_a: u64, t_b: u64, t_c: u64, disp: u64, err: u64), align 16
			let ng @ abi.s0, mp @ abi.s1, mode @ abi.s2, idx @ abi.s3, tmp @ abi.s4
			ng = a0
			mp = a1
			mode = a2
			t0 = abi0.REGI_OK
			mem64[stack + frame.err] = t0

			t0 = 0
			if ng == 0 then
				t0 = 1
			elseif mp == 0 then
				t0 = 1
			elseif mode >u 3 then
				t0 = 1
			else
				t1 = mem32[ng + NodeGraph.node_count]
				if t1 == 0 then
					t0 = 1
				elseif t1 >u MAX_NODES then
					t0 = 1
				end
			end

			if t0 ~= 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				// Select output node: last NodeOp.OUTPUT if present, else node_count - 1
				t1 = mem32[ng + NodeGraph.node_count]
				a0 = t1
				a0 -= 1
				mem64[stack + frame.out_i] = a0
				idx = 0
				while idx <u t1 do
					t0 = idx
					t0 <<= 6
					t0 += ng
					a0 = mem32[t0 + NodeGraph.nodes + GraphNode.op]
					if a0 == NodeOp.OUTPUT then
						mem64[stack + frame.out_i] = idx
					end
					idx += 1
				end

				// Compile demand schedule ONCE via temporary EvalGraph workspace
				movi @a0, EG_SCRATCH_SZ
				invoke vm.alloc_rw
				if r0 == 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					mem64[stack + frame.eg_p] = r0
					a0 = ng
					a1 = mem64[stack + frame.out_i]
					a2 = mem64[stack + frame.eg_p]
					addr_stack @a3, frame.aord
					invoke _ng_compile_demand
					mem64[stack + frame.acnt] = r0
					mem64[stack + frame.err] = r1

					a0 = mem64[stack + frame.eg_p]
					movi @a1, EG_SCRATCH_SZ
					invoke vm.free

					t0 = mem64[stack + frame.err]
					if t0 ~= abi0.REGI_OK then
						r0 = t0
					else
						t0 = mem32[mp + abi0.EditMesh.vert_count]
						mem64[stack + frame.vcnt] = t0
						t1 = mem32[mp + abi0.EditMesh.tri_count]
						mem64[stack + frame.tcnt] = t1
						a0 = mem64[mp + abi0.EditMesh.verts_x]
						mem64[stack + frame.vx_p] = a0
						a0 = mem64[mp + abi0.EditMesh.verts_y]
						mem64[stack + frame.vy_p] = a0
						a0 = mem64[mp + abi0.EditMesh.verts_z]
						mem64[stack + frame.vz_p] = a0

						if t0 == 0 then
							r0 = abi0.REGI_OK
						elseif mode == 3 then
							// Normal displace: precompute area-weighted outward vertex normals
							t1 = 24
							t0 *= t1
							t0 += 4095
							movi @t1, 0xFFFFFFFFFFFFF000
							t0 &= t1
							mem64[stack + frame.vn_sz] = t0
							a0 = t0
							invoke vm.alloc_rw
							if r0 == 0 then
								r0 = abi0.REGI_ERR_OOM
							else
								mem64[stack + frame.vn_p] = r0
								a0 := r0
								a1 = mem64[stack + frame.vn_sz]
								invoke mem.zero

								// Accumulate area-weighted face normals fn = cross(p1 - p0, p2 - p0)
								idx = 0
								t0 = mem64[stack + frame.tcnt]
								while idx <u t0 do
									tmp = idx
									tmp <<= 2
									t1 = mem64[mp + abi0.EditMesh.tris_i0]
									a0 = mem32[t1 + tmp]
									mem64[stack + frame.t_a] = a0
									t1 = mem64[mp + abi0.EditMesh.tris_i1]
									a0 = mem32[t1 + tmp]
									mem64[stack + frame.t_b] = a0
									t1 = mem64[mp + abi0.EditMesh.tris_i2]
									a0 = mem32[t1 + tmp]
									mem64[stack + frame.t_c] = a0

									// e1 = p_b - p_a
									t0 = mem64[stack + frame.t_b]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vx_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e1
									mem64[a2 + 0] = r0

									t0 = mem64[stack + frame.t_b]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vy_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e1
									mem64[a2 + 8] = r0

									t0 = mem64[stack + frame.t_b]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vz_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e1
									mem64[a2 + 16] = r0

									// e2 = p_c - p_a
									t0 = mem64[stack + frame.t_c]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vx_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e2
									mem64[a2 + 0] = r0

									t0 = mem64[stack + frame.t_c]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vy_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e2
									mem64[a2 + 8] = r0

									t0 = mem64[stack + frame.t_c]
									t0 <<= 3
									t1 = mem64[stack + frame.t_a]
									t1 <<= 3
									a2 = mem64[stack + frame.vz_p]
									a0 = mem64[a2 + t0]
									a1 = mem64[a2 + t1]
									invoke fm.sub
									addr_stack @a2, frame.e2
									mem64[a2 + 16] = r0

									addr_stack @a0, frame.e1
									addr_stack @a1, frame.e2
									addr_stack @a2, frame.fn
									invoke fm.vec3_cross

									tmp = 0
									while tmp <u 3 do
										if tmp == 0 then
											t0 = mem64[stack + frame.t_a]
										elseif tmp == 1 then
											t0 = mem64[stack + frame.t_b]
										else
											t0 = mem64[stack + frame.t_c]
										end
										t1 = 24
										t0 *= t1
										t1 = mem64[stack + frame.vn_p]
										t0 += t1
										a0 = t0
										a1 = t0
										addr_stack @a2, frame.fn
										invoke fm.vec3_add
										tmp += 1
									end

									idx += 1
									t0 = mem64[stack + frame.tcnt]
								end

								// Normalize vertex normals & evaluate field per vertex
								idx = 0
								t0 = mem64[stack + frame.vcnt]
								while idx <u t0 do
									t1 = 24
									a0 = idx
									a0 *= t1
									t1 = mem64[stack + frame.vn_p]
									a0 += t1
									tmp = a0
									a1 = a0
									invoke fm.vec3_norm

									// Pack vertex (x, y, z)
									t0 = idx
									t0 <<= 3
									addr_stack @a2, frame.xyz
									t1 = mem64[stack + frame.vx_p]
									a0 = mem64[t1 + t0]
									mem64[a2 + 0] = a0
									t1 = mem64[stack + frame.vy_p]
									a0 = mem64[t1 + t0]
									mem64[a2 + 8] = a0
									t1 = mem64[stack + frame.vz_p]
									a0 = mem64[t1 + t0]
									mem64[a2 + 16] = a0

									a0 = ng
									a1 = mem64[stack + frame.out_i]
									addr_stack @a2, frame.xyz
									addr_stack @a3, frame.aord
									a4 = mem64[stack + frame.acnt]
									a5 = 1
									invoke _ng_exec_schedule_core
									mem64[stack + frame.disp] = r0

									// pos += disp * vn[idx]
									a0 = mem64[tmp + 0]
									a1 = mem64[stack + frame.disp]
									invoke fm.mul
									t0 = idx
									t0 <<= 3
									t1 = mem64[stack + frame.vx_p]
									a1 = mem64[t1 + t0]
									a0 := r0
									invoke fm.add
									t0 = idx
									t0 <<= 3
									t1 = mem64[stack + frame.vx_p]
									mem64[t1 + t0] = r0

									a0 = mem64[tmp + 8]
									a1 = mem64[stack + frame.disp]
									invoke fm.mul
									t0 = idx
									t0 <<= 3
									t1 = mem64[stack + frame.vy_p]
									a1 = mem64[t1 + t0]
									a0 := r0
									invoke fm.add
									t0 = idx
									t0 <<= 3
									t1 = mem64[stack + frame.vy_p]
									mem64[t1 + t0] = r0

									a0 = mem64[tmp + 16]
									a1 = mem64[stack + frame.disp]
									invoke fm.mul
									t0 = idx
									t0 <<= 3
									t1 = mem64[stack + frame.vz_p]
									a1 = mem64[t1 + t0]
									a0 := r0
									invoke fm.add
									t0 = idx
									t0 <<= 3
									t1 = mem64[stack + frame.vz_p]
									mem64[t1 + t0] = r0

									idx += 1
									t0 = mem64[stack + frame.vcnt]
								end

								a0 = mem64[stack + frame.vn_p]
								a1 = mem64[stack + frame.vn_sz]
								invoke vm.free
								r0 = abi0.REGI_OK
							end
						else
							// Axis displace (0=X, 1=Y, 2=Z)
							idx = 0
							t0 = mem64[stack + frame.vcnt]
							while idx <u t0 do
								tmp = idx
								tmp <<= 3
								addr_stack @a2, frame.xyz
								t1 = mem64[stack + frame.vx_p]
								a0 = mem64[t1 + tmp]
								mem64[a2 + 0] = a0
								t1 = mem64[stack + frame.vy_p]
								a0 = mem64[t1 + tmp]
								mem64[a2 + 8] = a0
								t1 = mem64[stack + frame.vz_p]
								a0 = mem64[t1 + tmp]
								mem64[a2 + 16] = a0

								a0 = ng
								a1 = mem64[stack + frame.out_i]
								addr_stack @a2, frame.xyz
								addr_stack @a3, frame.aord
								a4 = mem64[stack + frame.acnt]
								a5 = 1
								invoke _ng_exec_schedule_core

								if mode == 0 then
									t1 = mem64[stack + frame.vx_p]
									a1 = mem64[t1 + tmp]
									a0 := r0
									invoke fm.add
									t1 = mem64[stack + frame.vx_p]
									mem64[t1 + tmp] = r0
								elseif mode == 1 then
									t1 = mem64[stack + frame.vy_p]
									a1 = mem64[t1 + tmp]
									a0 := r0
									invoke fm.add
									t1 = mem64[stack + frame.vy_p]
									mem64[t1 + tmp] = r0
								else
									t1 = mem64[stack + frame.vz_p]
									a1 = mem64[t1 + tmp]
									a0 := r0
									invoke fm.add
									t1 = mem64[stack + frame.vz_p]
									mem64[t1 + tmp] = r0
								end

								idx += 1
								t0 = mem64[stack + frame.vcnt]
							end
							r0 = abi0.REGI_OK
						end
					end
				end
			end
		end
		ret
	end

// geo_scatter_instances(arg0=*abi0.EditMesh surface, arg1=*abi0.EditMesh inst, arg2=count_u64, arg3=seed_u64, arg4=*abi0.EditMesh out_mesh) -> ret0=REGI_OK|err
// Uniformly area-weighted triangle CDF surface scatter using deterministic SplitMix64 + barycentric (u,v),
// orienting each instance +Z to the triangle's outward normal via right-handed basis (U,V,N) (WT=ok!).
align 4
geo_scatter_instances:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1

		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, abi.s4, locals(p0: u8[24], p1: u8[24], p2: u8[24], e1: u8[24], e2: u8[24], sp: u8[24], nv: u8[24], uv: u8[24], vv: u8[24], refv: u8[24], cnt: u64, rng: u64, st_cnt: u64, iv_cnt: u64, it_cnt: u64, cdf_p: u64, cdf_sz: u64, tot_a: u64, r_tri: u64, lo: u64, hi: u64, mid: u64, tri_i: u64, w0: u64, w1: u64, w2: u64, s_v: u64, r2_v: u64, vbase: u64, j_idx: u64, ix: u64, iy: u64, iz: u64, wx: u64, wy: u64, wz: u64, acc: u64, err_v: u64), align 16
			let surf @ abi.s0, inst @ abi.s1, outm @ abi.s2, k_idx @ abi.s3, tmp @ abi.s4
			surf = a0
			inst = a1
			mem64[stack + frame.cnt] = a2
			mem64[stack + frame.rng] = a3
			outm = a4

			t0 = 0
			if surf == 0 then
				t0 = 1
			elseif inst == 0 then
				t0 = 1
			elseif outm == 0 then
				t0 = 1
			elseif a2 == 0 then
				t0 = 1
			else
				movi @t1, 65536
				if a2 >u t1 then
					t0 = 1
				else
					t1 = mem32[surf + abi0.EditMesh.tri_count]
					mem64[stack + frame.st_cnt] = t1
					a0 = mem32[inst + abi0.EditMesh.vert_count]
					mem64[stack + frame.iv_cnt] = a0
					a1 = mem32[inst + abi0.EditMesh.tri_count]
					mem64[stack + frame.it_cnt] = a1
					if t1 == 0 then
						t0 = 1
					elseif a0 == 0 then
						t0 = 1
					elseif a1 == 0 then
						t0 = 1
					end
				end
			end

			if t0 ~= 0 then
				r0 = abi0.REGI_ERR_INVAL
			else
				// Overflow-safe total capacity bounds check before allocations:
				// count in [1..65536]; iv_cnt <= 2000000 / count, it_cnt <= 4000000 / count
				tmp = 0
				t0 = mem64[stack + frame.cnt]
				a0 = mem64[stack + frame.iv_cnt]
				movi @t1, 2000000
				if a0 >u t1 then
					tmp = 1
				else
					a0 *= t0
					if a0 >u t1 then
						tmp = 1
					end
				end
				if tmp == 0 then
					a1 = mem64[stack + frame.it_cnt]
					movi @t1, 4000000
					if a1 >u t1 then
						tmp = 1
					else
						a1 *= t0
						if a1 >u t1 then
							tmp = 1
						end
					end
				end

				if tmp ~= 0 then
					r0 = abi0.REGI_ERR_OOM
				else
					// 1. Build triangle area CDF on surface
					t0 = mem64[stack + frame.st_cnt]
					t0 <<= 3
					t0 += 4095
					movi @t1, 0xFFFFFFFFFFFFF000
					t0 &= t1
					mem64[stack + frame.cdf_sz] = t0
					a0 = t0
					invoke vm.alloc_rw
					if r0 == 0 then
						r0 = abi0.REGI_ERR_OOM
					else
						mem64[stack + frame.cdf_p] = r0
						t0 = 0
						mem64[stack + frame.tot_a] = t0

						k_idx = 0
						t0 = mem64[stack + frame.st_cnt]
						while k_idx <u t0 do
							tmp = k_idx
							tmp <<= 2
							// Load p0, p1, p2 of surface triangle k_idx
							t1 = mem64[surf + abi0.EditMesh.tris_i0]
							a0 = mem32[t1 + tmp]
							a0 <<= 3
							addr_stack @a2, frame.p0
							t1 = mem64[surf + abi0.EditMesh.verts_x]
							a1 = mem64[t1 + a0]
							mem64[a2 + 0] = a1
							t1 = mem64[surf + abi0.EditMesh.verts_y]
							a1 = mem64[t1 + a0]
							mem64[a2 + 8] = a1
							t1 = mem64[surf + abi0.EditMesh.verts_z]
							a1 = mem64[t1 + a0]
							mem64[a2 + 16] = a1

							t1 = mem64[surf + abi0.EditMesh.tris_i1]
							a0 = mem32[t1 + tmp]
							a0 <<= 3
							addr_stack @a2, frame.p1
							t1 = mem64[surf + abi0.EditMesh.verts_x]
							a1 = mem64[t1 + a0]
							mem64[a2 + 0] = a1
							t1 = mem64[surf + abi0.EditMesh.verts_y]
							a1 = mem64[t1 + a0]
							mem64[a2 + 8] = a1
							t1 = mem64[surf + abi0.EditMesh.verts_z]
							a1 = mem64[t1 + a0]
							mem64[a2 + 16] = a1

							t1 = mem64[surf + abi0.EditMesh.tris_i2]
							a0 = mem32[t1 + tmp]
							a0 <<= 3
							addr_stack @a2, frame.p2
							t1 = mem64[surf + abi0.EditMesh.verts_x]
							a1 = mem64[t1 + a0]
							mem64[a2 + 0] = a1
							t1 = mem64[surf + abi0.EditMesh.verts_y]
							a1 = mem64[t1 + a0]
							mem64[a2 + 8] = a1
							t1 = mem64[surf + abi0.EditMesh.verts_z]
							a1 = mem64[t1 + a0]
							mem64[a2 + 16] = a1

							addr_stack @a0, frame.e1
							addr_stack @a1, frame.p1
							addr_stack @a2, frame.p0
							invoke fm.vec3_sub
							addr_stack @a0, frame.e2
							addr_stack @a1, frame.p2
							addr_stack @a2, frame.p0
							invoke fm.vec3_sub
							addr_stack @a0, frame.e1
							addr_stack @a1, frame.e2
							addr_stack @a2, frame.nv
							invoke fm.vec3_cross
							addr_stack @a0, frame.nv
							a1 = a0
							invoke fm.vec3_norm
							// area = 0.5 * ||cross||
							a0 := r0
							movi @a1, fm.F64_HALF
							invoke fm.mul
							a0 := r0
							a1 = mem64[stack + frame.tot_a]
							invoke fm.add
							mem64[stack + frame.tot_a] = r0

							t0 = k_idx
							t0 <<= 3
							t1 = mem64[stack + frame.cdf_p]
							mem64[t1 + t0] = r0

							k_idx += 1
							t0 = mem64[stack + frame.st_cnt]
						end

						a0 = mem64[stack + frame.tot_a]
						movi @a1, F64_DIV_EPS
						invoke fm.cmp_le
						if r0 ~= 0 then
							a0 = mem64[stack + frame.cdf_p]
							a1 = mem64[stack + frame.cdf_sz]
							invoke vm.free
							r0 = abi0.REGI_ERR_INVAL
						else
							// 2. Initialize out_mesh with exact total capacity
							t0 = mem64[stack + frame.cnt]
							a1 = mem64[stack + frame.iv_cnt]
							a1 *= t0
							a1 += 4
							a2 = mem64[stack + frame.it_cnt]
							a2 *= t0
							a2 += 4
							a0 = outm
							invoke em.init
							if r0 ~= abi0.REGI_OK then
								tmp = r0
								a0 = mem64[stack + frame.cdf_p]
								a1 = mem64[stack + frame.cdf_sz]
								invoke vm.free
								r0 = tmp
							else
								t0 = mem32[inst + abi0.EditMesh.mat_rgba]
								mem32[outm + abi0.EditMesh.mat_rgba] = t0:32
								t0 = mem32[inst + abi0.EditMesh.mat_mr]
								mem32[outm + abi0.EditMesh.mat_mr] = t0:32

								// 3. Sample `count` instances uniformly by surface area
								t0 = abi0.REGI_OK
								mem64[stack + frame.err_v] = t0
								k_idx = 0
								t0 = mem64[stack + frame.cnt]
								while k_idx <u t0 do
									// Draw r_tri in [0, tot_a)
									addr_stack @a0, frame.rng
									invoke _ng_splitmix_f64
									a0 := r0
									a1 = mem64[stack + frame.tot_a]
									invoke fm.mul
									mem64[stack + frame.r_tri] = r0

									// Binary search CDF for smallest t with cdf[t] > r_tri (skips leading zero-area tris!)
									t0 = 0
									mem64[stack + frame.lo] = t0
									t0 = mem64[stack + frame.st_cnt]
									t0 -= 1
									mem64[stack + frame.hi] = t0
									t0 = mem64[stack + frame.lo]
									t1 = mem64[stack + frame.hi]
									while t0 <u t1 do
										a0 = t0
										a0 += t1
										a0 >>= 1
										mem64[stack + frame.mid] = a0
										a0 <<= 3
										a2 = mem64[stack + frame.cdf_p]
										a0 = mem64[a2 + a0]
										a1 = mem64[stack + frame.r_tri]
										invoke fm.cmp_le
										t0 = mem64[stack + frame.mid]
										if r0 ~= 0 then
											t0 += 1
											mem64[stack + frame.lo] = t0
										else
											mem64[stack + frame.hi] = t0
										end
										t0 = mem64[stack + frame.lo]
										t1 = mem64[stack + frame.hi]
									end
									mem64[stack + frame.tri_i] = t0

									// Load surface triangle tri_i vertices -> p0, p1, p2
									tmp = t0
									tmp <<= 2
									t1 = mem64[surf + abi0.EditMesh.tris_i0]
									a0 = mem32[t1 + tmp]
									a0 <<= 3
									addr_stack @a2, frame.p0
									t1 = mem64[surf + abi0.EditMesh.verts_x]
									a1 = mem64[t1 + a0]
									mem64[a2 + 0] = a1
									t1 = mem64[surf + abi0.EditMesh.verts_y]
									a1 = mem64[t1 + a0]
									mem64[a2 + 8] = a1
									t1 = mem64[surf + abi0.EditMesh.verts_z]
									a1 = mem64[t1 + a0]
									mem64[a2 + 16] = a1

									t1 = mem64[surf + abi0.EditMesh.tris_i1]
									a0 = mem32[t1 + tmp]
									a0 <<= 3
									addr_stack @a2, frame.p1
									t1 = mem64[surf + abi0.EditMesh.verts_x]
									a1 = mem64[t1 + a0]
									mem64[a2 + 0] = a1
									t1 = mem64[surf + abi0.EditMesh.verts_y]
									a1 = mem64[t1 + a0]
									mem64[a2 + 8] = a1
									t1 = mem64[surf + abi0.EditMesh.verts_z]
									a1 = mem64[t1 + a0]
									mem64[a2 + 16] = a1

									t1 = mem64[surf + abi0.EditMesh.tris_i2]
									a0 = mem32[t1 + tmp]
									a0 <<= 3
									addr_stack @a2, frame.p2
									t1 = mem64[surf + abi0.EditMesh.verts_x]
									a1 = mem64[t1 + a0]
									mem64[a2 + 0] = a1
									t1 = mem64[surf + abi0.EditMesh.verts_y]
									a1 = mem64[t1 + a0]
									mem64[a2 + 8] = a1
									t1 = mem64[surf + abi0.EditMesh.verts_z]
									a1 = mem64[t1 + a0]
									mem64[a2 + 16] = a1

									// Uniform barycentric weights: s = sqrt(r1), w0 = 1-s, w1 = s*(1-r2), w2 = s*r2
									addr_stack @a0, frame.rng
									invoke _ng_splitmix_f64
									a0 := r0
									invoke fm.sqrt
									mem64[stack + frame.s_v] = r0
									addr_stack @a0, frame.rng
									invoke _ng_splitmix_f64
									mem64[stack + frame.r2_v] = r0

									movi @a0, fm.F64_ONE
									a1 = mem64[stack + frame.s_v]
									invoke fm.sub
									mem64[stack + frame.w0] = r0

									movi @a0, fm.F64_ONE
									a1 = mem64[stack + frame.r2_v]
									invoke fm.sub
									a0 := r0
									a1 = mem64[stack + frame.s_v]
									invoke fm.mul
									mem64[stack + frame.w1] = r0

									a0 = mem64[stack + frame.s_v]
									a1 = mem64[stack + frame.r2_v]
									invoke fm.mul
									mem64[stack + frame.w2] = r0

									// Sample point sp = w0*p0 + w1*p1 + w2*p2
									// X
									addr_stack @t0, frame.p0
									a0 = mem64[t0 + 0]
									a1 = mem64[stack + frame.w0]
									invoke fm.mul
									mem64[stack + frame.acc] = r0
									addr_stack @t0, frame.p1
									a0 = mem64[t0 + 0]
									a1 = mem64[stack + frame.w1]
									invoke fm.mul
									a1 = r0
									a0 = mem64[stack + frame.acc]
									invoke fm.add
									mem64[stack + frame.acc] = r0
									addr_stack @t0, frame.p2
									a0 = mem64[t0 + 0]
									a1 = mem64[stack + frame.w2]
									invoke fm.mul
									a1 = r0
									a0 = mem64[stack + frame.acc]
									invoke fm.add
									addr_stack @t0, frame.sp
									mem64[t0 + 0] = r0
									// Y
									addr_stack @t0, frame.p0
									a0 = mem64[t0 + 8]
									a1 = mem64[stack + frame.w0]
									invoke fm.mul
									mem64[stack + frame.acc] = r0
									addr_stack @t0, frame.p1
									a0 = mem64[t0 + 8]
									a1 = mem64[stack + frame.w1]
									invoke fm.mul
									a1 = r0
									a0 = mem64[stack + frame.acc]
									invoke fm.add
									mem64[stack + frame.acc] = r0
									addr_stack @t0, frame.p2
									a0 = mem64[t0 + 8]
									a1 = mem64[stack + frame.w2]
									invoke fm.mul
									a1 = r0
									a0 = mem64[stack + frame.acc]
									invoke fm.add
									addr_stack @t0, frame.sp
									mem64[t0 + 8] = r0
									// Z
									addr_stack @t0, frame.p0
									a0 = mem64[t0 + 16]
									a1 = mem64[stack + frame.w0]
									invoke fm.mul
									mem64[stack + frame.acc] = r0
									addr_stack @t0, frame.p1
									a0 = mem64[t0 + 16]
									a1 = mem64[stack + frame.w1]
									invoke fm.mul
									a1 = r0
									a0 = mem64[stack + frame.acc]
									invoke fm.add
									mem64[stack + frame.acc] = r0
									addr_stack @t0, frame.p2
									a0 = mem64[t0 + 16]
									a1 = mem64[stack + frame.w2]
									invoke fm.mul
									a1 = r0
									a0 = mem64[stack + frame.acc]
									invoke fm.add
									addr_stack @t0, frame.sp
									mem64[t0 + 16] = r0

									// Compute outward normal N and right-handed orthonormal frame (U, V, N)
									addr_stack @a0, frame.e1
									addr_stack @a1, frame.p1
									addr_stack @a2, frame.p0
									invoke fm.vec3_sub
									addr_stack @a0, frame.e2
									addr_stack @a1, frame.p2
									addr_stack @a2, frame.p0
									invoke fm.vec3_sub
									addr_stack @a0, frame.e1
									addr_stack @a1, frame.e2
									addr_stack @a2, frame.nv
									invoke fm.vec3_cross
									addr_stack @a0, frame.nv
									a1 = a0
									invoke fm.vec3_norm
									a0 := r0
									movi @a1, F64_DIV_EPS
									invoke fm.cmp_le
									if r0 ~= 0 then
										addr_stack @t0, frame.nv
										t1 = 0
										movi @a0, fm.F64_ONE
										mem64[t0 + 0] = t1
										mem64[t0 + 8] = t1
										mem64[t0 + 16] = a0
									end

									// Choose non-collinear ref axis -> U = normalize(ref x N), V = normalize(N x U)
									addr_stack @t0, frame.nv
									a0 = mem64[t0 + 16]
									invoke fm.abs
									a0 := r0
									movi @a1, F64_PT_NINE
									invoke fm.cmp_lt
									addr_stack @t0, frame.refv
									if r0 ~= 0 then
										t1 = 0
										movi @a0, fm.F64_ONE
										mem64[t0 + 0] = t1
										mem64[t0 + 8] = t1
										mem64[t0 + 16] = a0
									else
										t1 = 0
										movi @a0, fm.F64_ONE
										mem64[t0 + 0] = a0
										mem64[t0 + 8] = t1
										mem64[t0 + 16] = t1
									end

									addr_stack @a0, frame.refv
									addr_stack @a1, frame.nv
									addr_stack @a2, frame.uv
									invoke fm.vec3_cross
									addr_stack @a0, frame.uv
									a1 = a0
									invoke fm.vec3_norm

									addr_stack @a0, frame.nv
									addr_stack @a1, frame.uv
									addr_stack @a2, frame.vv
									invoke fm.vec3_cross
									addr_stack @a0, frame.vv
									a1 = a0
									invoke fm.vec3_norm

									// Realize inst vertices transformed by sp + ix*U + iy*V + iz*N
									t0 = mem32[outm + abi0.EditMesh.vert_count]
									mem64[stack + frame.vbase] = t0

									t0 = 0
									mem64[stack + frame.j_idx] = t0
									t1 = mem64[stack + frame.iv_cnt]
									while t0 <u t1 do
										tmp = t0
										tmp <<= 3
										a0 = mem64[inst + abi0.EditMesh.verts_x]
										a0 = mem64[a0 + tmp]
										mem64[stack + frame.ix] = a0
										a0 = mem64[inst + abi0.EditMesh.verts_y]
										a0 = mem64[a0 + tmp]
										mem64[stack + frame.iy] = a0
										a0 = mem64[inst + abi0.EditMesh.verts_z]
										a0 = mem64[a0 + tmp]
										mem64[stack + frame.iz] = a0

										// wx = sp.x + ix*U.x + iy*V.x + iz*N.x
										addr_stack @t0, frame.uv
										a0 = mem64[t0 + 0]
										a1 = mem64[stack + frame.ix]
										invoke fm.mul
										mem64[stack + frame.acc] = r0
										addr_stack @t0, frame.vv
										a0 = mem64[t0 + 0]
										a1 = mem64[stack + frame.iy]
										invoke fm.mul
										a1 = r0
										a0 = mem64[stack + frame.acc]
										invoke fm.add
										mem64[stack + frame.acc] = r0
										addr_stack @t0, frame.nv
										a0 = mem64[t0 + 0]
										a1 = mem64[stack + frame.iz]
										invoke fm.mul
										a1 = r0
										a0 = mem64[stack + frame.acc]
										invoke fm.add
										addr_stack @t0, frame.sp
										a1 = mem64[t0 + 0]
										a0 := r0
										invoke fm.add
										mem64[stack + frame.wx] = r0

										// wy = sp.y + ix*U.y + iy*V.y + iz*N.y
										addr_stack @t0, frame.uv
										a0 = mem64[t0 + 8]
										a1 = mem64[stack + frame.ix]
										invoke fm.mul
										mem64[stack + frame.acc] = r0
										addr_stack @t0, frame.vv
										a0 = mem64[t0 + 8]
										a1 = mem64[stack + frame.iy]
										invoke fm.mul
										a1 = r0
										a0 = mem64[stack + frame.acc]
										invoke fm.add
										mem64[stack + frame.acc] = r0
										addr_stack @t0, frame.nv
										a0 = mem64[t0 + 8]
										a1 = mem64[stack + frame.iz]
										invoke fm.mul
										a1 = r0
										a0 = mem64[stack + frame.acc]
										invoke fm.add
										addr_stack @t0, frame.sp
										a1 = mem64[t0 + 8]
										a0 := r0
										invoke fm.add
										mem64[stack + frame.wy] = r0

										// wz = sp.z + ix*U.z + iy*V.z + iz*N.z
										addr_stack @t0, frame.uv
										a0 = mem64[t0 + 16]
										a1 = mem64[stack + frame.ix]
										invoke fm.mul
										mem64[stack + frame.acc] = r0
										addr_stack @t0, frame.vv
										a0 = mem64[t0 + 16]
										a1 = mem64[stack + frame.iy]
										invoke fm.mul
										a1 = r0
										a0 = mem64[stack + frame.acc]
										invoke fm.add
										mem64[stack + frame.acc] = r0
										addr_stack @t0, frame.nv
										a0 = mem64[t0 + 16]
										a1 = mem64[stack + frame.iz]
										invoke fm.mul
										a1 = r0
										a0 = mem64[stack + frame.acc]
										invoke fm.add
										addr_stack @t0, frame.sp
										a1 = mem64[t0 + 16]
										a0 := r0
										invoke fm.add
										mem64[stack + frame.wz] = r0

										a0 = outm
										a1 = mem64[stack + frame.wx]
										a2 = mem64[stack + frame.wy]
										a3 = mem64[stack + frame.wz]
										invoke em.add_vertex
										if r0 <s 0 then
											mem64[stack + frame.err_v] = r0
											break
										end

										t0 = mem64[stack + frame.j_idx]
										t0 += 1
										mem64[stack + frame.j_idx] = t0
										t1 = mem64[stack + frame.iv_cnt]
									end

									t0 = mem64[stack + frame.err_v]
									if t0 ~= abi0.REGI_OK then
										break
									end

									// Realize inst triangles shifted by vbase
									t0 = 0
									mem64[stack + frame.j_idx] = t0
									t1 = mem64[stack + frame.it_cnt]
									while t0 <u t1 do
										tmp = t0
										tmp <<= 2
										a4 = mem64[stack + frame.vbase]
										a1 = mem64[inst + abi0.EditMesh.tris_i0]
										a1 = mem32[a1 + tmp]
										a1 += a4
										a2 = mem64[inst + abi0.EditMesh.tris_i1]
										a2 = mem32[a2 + tmp]
										a2 += a4
										a3 = mem64[inst + abi0.EditMesh.tris_i2]
										a3 = mem32[a3 + tmp]
										a3 += a4
										a4 = mem64[inst + abi0.EditMesh.tri_tags]
										if a4 ~= 0 then
											t0 = mem64[stack + frame.j_idx]
											t0 <<= 1
											a4 = mem16[a4 + t0]
										end
										a0 = outm
										invoke em.add_triangle
										if r0 <s 0 then
											mem64[stack + frame.err_v] = r0
											break
										end

										t0 = mem64[stack + frame.j_idx]
										t0 += 1
										mem64[stack + frame.j_idx] = t0
										t1 = mem64[stack + frame.it_cnt]
									end

									t0 = mem64[stack + frame.err_v]
									if t0 ~= abi0.REGI_OK then
										break
									end

									k_idx += 1
									t0 = mem64[stack + frame.cnt]
								end

								a0 = mem64[stack + frame.cdf_p]
								a1 = mem64[stack + frame.cdf_sz]
								invoke vm.free
								t0 = mem64[stack + frame.err_v]
								if t0 ~= abi0.REGI_OK then
									a0 = outm
									invoke em.free
									r0 = mem64[stack + frame.err_v]
								else
									r0 = abi0.REGI_OK
								end
							end
						end
					end
				end
			end
		end
		ret
	end

end
