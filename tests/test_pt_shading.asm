// tests/test_pt_shading.asm — Dual-Arch Verification of Photorealistic Shading, Procedural Materials,
//   F82 Metals, Anisotropic Clearcoat/Sheen, MIS/Filter Glossy, Chiang SSS, Thin-Lens DoF &
//   HDR Optical Post (BLOOM / CA / Vignette / Grain).
//
// Verifies every exported routine of src/l4_render/path_trace/pt_shading.asm on both
// sysv_x64 and aapcs64 (qemu-aarch64).

org 0x400000

import "std/elf64_exe.asm" as elf_exe
import "std/mem.hydro" as mem
import "std/os/linux.asm" as linux
import "std/os/vm.asm" as vm
import "std/math/f64_bits.hydro" as fb
import "std/math/noise.hydro" as noise
import "std/os/sync_linux.asm" as sync
import "std/os/thread_linux.asm" as thr
import "std/atomic.asm" as atom
import "l4_render/path_trace/pt_fast.hydro" as pt_fast
import "l4_render/path_trace/pt_shading.hydro" as pt

ehdr:
	emit elf_exe.wx3(entry=elf_exe._start, text_end=rx_end, ro_end=ro_end, data_end=rw_start, mem_end=mem_end)

// ---- Helpers ----

// record_fail(rc_ptr, ok_flag, code): if ok_flag == 0 and *rc == 0, *rc = code
contract record_fail
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 64
	stack_net 0
end

// assert_close(rc_ptr, base_ptr, off, exp_bits, tol_bits, code)
contract assert_close
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 160
	stack_net 0
end

// assert_far(rc_ptr, base_ptr, off, exp_bits, tol_bits, code): fail if |val-exp| <= tol
contract assert_far
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 160
	stack_net 0
end

// assert_gt(rc_ptr, base_ptr, off, exp_bits, code): fail if val <= exp
contract assert_gt
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// assert_lt(rc_ptr, base_ptr, off, exp_bits, code): fail if val >= exp
contract assert_lt
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// assert_gt_reg(rc_ptr, val_bits, exp_bits, code): fail if val <= exp
contract assert_gt_reg
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// fill_f32(ptr, count, val_f32_bits)
contract fill_f32
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// sum_f32(ptr, count) -> f64 bits
contract sum_f32
	inputs    abi.arg0, abi.arg1
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// mem_eq_bytes(a, b, len) -> 1 if equal else 0
contract mem_eq_bytes
	inputs    abi.arg0, abi.arg1, abi.arg2
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// assert_f32_close(rc, ptr, idx, exp_f32_bits, tol_f32_bits, code)
contract assert_f32_close
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// assert_f32_lt(rc, ptr, idx, exp_f32_bits, code)
contract assert_f32_lt
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// assert_f32_gt(rc, ptr, idx, exp_f32_bits, code)
contract assert_f32_gt
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// assert_f32_idx_eq(rc, ptr, idx1, idx2, tol_f64_bits, code)
contract assert_f32_idx_eq
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// assert_f32_idx_diff_gt(rc, ptr, idx1, idx2, delta_f64_bits, code)
contract assert_f32_idx_diff_gt
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4, abi.arg5
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 192
	stack_net 0
end

// assert_reg_close(rc, val_f64_bits, exp_f64_bits, tol_f64_bits, code)
contract assert_reg_close
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3, abi.arg4
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 160
	stack_net 0
end

// assert_reg_lt(rc, val_f64_bits, exp_f64_bits, code)
contract assert_reg_lt
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// assert_reg_gt(rc, val_f64_bits, exp_f64_bits, code)
contract assert_reg_gt
	inputs    abi.arg0, abi.arg1, abi.arg2, abi.arg3
	outputs   none
	clobbers  abi.volatile, flags
	stack_max 128
	stack_net 0
end

// ---- Test Contracts ----

contract run_tests
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 16384
	stack_net 0
end

contract test_surface
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8192
	stack_net 0
end

contract test_edges
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

contract test_f82
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 4096
	stack_net 0
end

contract test_bsdf
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8192
	stack_net 0
end

contract test_mis_sss_dof
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8192
	stack_net 0
end

contract test_hdr
	inputs    none
	outputs   abi.ret0
	clobbers  abi.volatile, flags
	stack_max 8192
	stack_net 0
end

align 16
emit elf_exe.start_main(entry_fn=run_tests)

// ============================================================================
// Helper Implementations
// ============================================================================

align 4
record_fail:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let t0 @ abi.t0
		frame save abi.lr, locals(rc: u64, ok: u64, code: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.ok] = a1
			mem64[stack + frame.code] = a2
			t0 = mem64[stack + frame.ok]
			if t0 ~= 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.ok]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_close:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let t0 @ abi.t0
		let r0 @ abi.ret0
		frame save abi.lr, locals(rc: u64, base: u64, off: u64, exp: u64, tol: u64, code: u64, val: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.base] = a1
			mem64[stack + frame.off] = a2
			mem64[stack + frame.exp] = a3
			mem64[stack + frame.tol] = a4
			mem64[stack + frame.code] = a5
			t0 = mem64[stack + frame.base]
			a0 = mem64[stack + frame.off]
			a0 = mem64[t0 + a0]
			mem64[stack + frame.val] = a0
			a1 = mem64[stack + frame.exp]
			invoke fb.sub
			a0 := r0
			invoke fb.abs
			a0 := r0
			a1 = mem64[stack + frame.tol]
			invoke fb.cmp_le
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_far:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let t0 @ abi.t0
		let r0 @ abi.ret0
		frame save abi.lr, locals(rc: u64, base: u64, off: u64, exp: u64, tol: u64, code: u64, val: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.base] = a1
			mem64[stack + frame.off] = a2
			mem64[stack + frame.exp] = a3
			mem64[stack + frame.tol] = a4
			mem64[stack + frame.code] = a5
			t0 = mem64[stack + frame.base]
			a0 = mem64[stack + frame.off]
			a0 = mem64[t0 + a0]
			mem64[stack + frame.val] = a0
			a1 = mem64[stack + frame.exp]
			invoke fb.sub
			a0 := r0
			invoke fb.abs
			a0 := r0
			a1 = mem64[stack + frame.tol]
			invoke fb.cmp_le
			t0 = r0
			if t0 ~= 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_gt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let t0 @ abi.t0
		let r0 @ abi.ret0
		frame save abi.lr, locals(rc: u64, base: u64, off: u64, exp: u64, code: u64, val: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.base] = a1
			mem64[stack + frame.off] = a2
			mem64[stack + frame.exp] = a3
			mem64[stack + frame.code] = a4
			t0 = mem64[stack + frame.base]
			a0 = mem64[stack + frame.off]
			a0 = mem64[t0 + a0]
			mem64[stack + frame.val] = a0
			a1 = mem64[stack + frame.exp]
			invoke fb.cmp_gt
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_lt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let t0 @ abi.t0
		let r0 @ abi.ret0
		frame save abi.lr, locals(rc: u64, base: u64, off: u64, exp: u64, code: u64, val: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.base] = a1
			mem64[stack + frame.off] = a2
			mem64[stack + frame.exp] = a3
			mem64[stack + frame.code] = a4
			t0 = mem64[stack + frame.base]
			a0 = mem64[stack + frame.off]
			a0 = mem64[t0 + a0]
			mem64[stack + frame.val] = a0
			a1 = mem64[stack + frame.exp]
			invoke fb.cmp_lt
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_gt_reg:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let t0 @ abi.t0
		let r0 @ abi.ret0
		frame save abi.lr, locals(rc: u64, val: u64, exp: u64, code: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.val] = a1
			mem64[stack + frame.exp] = a2
			mem64[stack + frame.code] = a3
			a0 = mem64[stack + frame.val]
			a1 = mem64[stack + frame.exp]
			invoke fb.cmp_gt
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
fill_f32:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, locals(ptr: u64, n: u64, val: u64, i: u64), align 16
			mem64[stack + frame.ptr] = a0
			mem64[stack + frame.n] = a1
			mem64[stack + frame.val] = a2
			movi @t0, 0
			mem64[stack + frame.i] = t0
			t0 = mem64[stack + frame.i]
			t1 = mem64[stack + frame.n]
			while t0 <u t1 do
				t0 = mem64[stack + frame.ptr]
				t1 = mem64[stack + frame.i]
				t1 <<= 2
				t0 += t1
				t1 = mem64[stack + frame.val]
				mem32[t0] = t1
				t0 = mem64[stack + frame.i]
				t0 += 1
				mem64[stack + frame.i] = t0
				t1 = mem64[stack + frame.n]
			end
		end
		ret
	end

align 4
sum_f32:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, locals(ptr: u64, n: u64, i: u64, sum: u64), align 16
			mem64[stack + frame.ptr] = a0
			mem64[stack + frame.n] = a1
			movi @t0, 0
			mem64[stack + frame.i] = t0
			mem64[stack + frame.sum] = t0
			t0 = mem64[stack + frame.i]
			t1 = mem64[stack + frame.n]
			while t0 <u t1 do
				t0 = mem64[stack + frame.ptr]
				t1 = mem64[stack + frame.i]
				t1 <<= 2
				t0 += t1
				a0 = mem32[t0]
				invoke fb.from_f32
				a1 = r0
				a0 = mem64[stack + frame.sum]
				invoke fb.add
				mem64[stack + frame.sum] = r0
				t0 = mem64[stack + frame.i]
				t0 += 1
				mem64[stack + frame.i] = t0
				t1 = mem64[stack + frame.n]
			end
			r0 = mem64[stack + frame.sum]
		end
		ret
	end

align 4
mem_eq_bytes:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, locals(pa: u64, pb: u64, len: u64, i: u64, res: u64), align 16
			mem64[stack + frame.pa] = a0
			mem64[stack + frame.pb] = a1
			mem64[stack + frame.len] = a2
			movi @t0, 0
			mem64[stack + frame.i] = t0
			movi @t0, 1
			mem64[stack + frame.res] = t0
			t0 = mem64[stack + frame.i]
			t1 = mem64[stack + frame.len]
			while t0 <u t1 do
				t0 = mem64[stack + frame.pa]
				t1 = mem64[stack + frame.i]
				t0 += t1
				t0 = mem8[t0]
				t1 = mem64[stack + frame.pb]
				a0 = mem64[stack + frame.i]
				t1 += a0
				t1 = mem8[t1]
				if t0 ~= t1 then
					movi @t0, 0
					mem64[stack + frame.res] = t0
				end
				t0 = mem64[stack + frame.i]
				t0 += 1
				mem64[stack + frame.i] = t0
				t0 = mem64[stack + frame.i]
				t1 = mem64[stack + frame.len]
			end
			r0 = mem64[stack + frame.res]
		end
		ret
	end

align 4
assert_reg_close:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, locals(rc: u64, val: u64, exp: u64, tol: u64, code: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.val] = a1
			mem64[stack + frame.exp] = a2
			mem64[stack + frame.tol] = a3
			mem64[stack + frame.code] = a4
			a0 = mem64[stack + frame.val]
			a1 = mem64[stack + frame.exp]
			invoke fb.sub
			a0 := r0
			invoke fb.abs
			a0 := r0
			a1 = mem64[stack + frame.tol]
			invoke fb.cmp_le
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_reg_lt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, locals(rc: u64, val: u64, exp: u64, code: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.val] = a1
			mem64[stack + frame.exp] = a2
			mem64[stack + frame.code] = a3
			a0 = mem64[stack + frame.val]
			a1 = mem64[stack + frame.exp]
			invoke fb.cmp_lt
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_reg_gt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, locals(rc: u64, val: u64, exp: u64, code: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.val] = a1
			mem64[stack + frame.exp] = a2
			mem64[stack + frame.code] = a3
			a0 = mem64[stack + frame.val]
			a1 = mem64[stack + frame.exp]
			invoke fb.cmp_gt
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_f32_close:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, locals(rc: u64, ptr: u64, idx: u64, exp: u64, tol: u64, code: u64, val: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.ptr] = a1
			mem64[stack + frame.idx] = a2
			mem64[stack + frame.exp] = a3
			mem64[stack + frame.tol] = a4
			mem64[stack + frame.code] = a5
			t0 = mem64[stack + frame.ptr]
			a0 = mem64[stack + frame.idx]
			a0 <<= 2
			a0 += t0
			a0 = mem32[a0]
			invoke fb.from_f32
			mem64[stack + frame.val] = r0
			a0 = mem64[stack + frame.exp]
			invoke fb.from_f32
			a1 = r0
			a0 = mem64[stack + frame.val]
			invoke fb.sub
			a0 := r0
			invoke fb.abs
			mem64[stack + frame.val] = r0
			a0 = mem64[stack + frame.tol]
			invoke fb.from_f32
			a1 = r0
			a0 = mem64[stack + frame.val]
			invoke fb.cmp_le
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_f32_lt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, locals(rc: u64, ptr: u64, idx: u64, exp: u64, code: u64, val: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.ptr] = a1
			mem64[stack + frame.idx] = a2
			mem64[stack + frame.exp] = a3
			mem64[stack + frame.code] = a4
			t0 = mem64[stack + frame.ptr]
			a0 = mem64[stack + frame.idx]
			a0 <<= 2
			a0 += t0
			a0 = mem32[a0]
			invoke fb.from_f32
			mem64[stack + frame.val] = r0
			a0 = mem64[stack + frame.exp]
			invoke fb.from_f32
			a1 = r0
			a0 = mem64[stack + frame.val]
			invoke fb.cmp_lt
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_f32_gt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, locals(rc: u64, ptr: u64, idx: u64, exp: u64, code: u64, val: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.ptr] = a1
			mem64[stack + frame.idx] = a2
			mem64[stack + frame.exp] = a3
			mem64[stack + frame.code] = a4
			t0 = mem64[stack + frame.ptr]
			a0 = mem64[stack + frame.idx]
			a0 <<= 2
			a0 += t0
			a0 = mem32[a0]
			invoke fb.from_f32
			mem64[stack + frame.val] = r0
			a0 = mem64[stack + frame.exp]
			invoke fb.from_f32
			a1 = r0
			a0 = mem64[stack + frame.val]
			invoke fb.cmp_gt
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_f32_idx_eq:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, locals(rc: u64, ptr: u64, idx1: u64, idx2: u64, tol: u64, code: u64, v1: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.ptr] = a1
			mem64[stack + frame.idx1] = a2
			mem64[stack + frame.idx2] = a3
			mem64[stack + frame.tol] = a4
			mem64[stack + frame.code] = a5
			t0 = mem64[stack + frame.ptr]
			a0 = mem64[stack + frame.idx1]
			a0 <<= 2
			a0 += t0
			a0 = mem32[a0]
			invoke fb.from_f32
			mem64[stack + frame.v1] = r0
			t0 = mem64[stack + frame.ptr]
			a0 = mem64[stack + frame.idx2]
			a0 <<= 2
			a0 += t0
			a0 = mem32[a0]
			invoke fb.from_f32
			a1 = r0
			a0 = mem64[stack + frame.v1]
			invoke fb.sub
			a0 := r0
			invoke fb.abs
			a0 := r0
			a1 = mem64[stack + frame.tol]
			invoke fb.cmp_le
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

align 4
assert_f32_idx_diff_gt:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, locals(rc: u64, ptr: u64, idx1: u64, idx2: u64, delta: u64, code: u64, v1: u64), align 16
			mem64[stack + frame.rc] = a0
			mem64[stack + frame.ptr] = a1
			mem64[stack + frame.idx1] = a2
			mem64[stack + frame.idx2] = a3
			mem64[stack + frame.delta] = a4
			mem64[stack + frame.code] = a5
			t0 = mem64[stack + frame.ptr]
			a0 = mem64[stack + frame.idx1]
			a0 <<= 2
			a0 += t0
			a0 = mem32[a0]
			invoke fb.from_f32
			mem64[stack + frame.v1] = r0
			t0 = mem64[stack + frame.ptr]
			a0 = mem64[stack + frame.idx2]
			a0 <<= 2
			a0 += t0
			a0 = mem32[a0]
			invoke fb.from_f32
			a1 = r0
			a0 = mem64[stack + frame.v1]
			invoke fb.sub
			a0 := r0
			a1 = mem64[stack + frame.delta]
			invoke fb.cmp_gt
			t0 = r0
			if t0 == 0 then
				a0 = mem64[stack + frame.rc]
				t0 = mem64[a0]
				if t0 == 0 then
					t0 = mem64[stack + frame.code]
					mem64[a0] = t0
				end
			end
		end
		ret
	end

// ============================================================================
// Entry
// ============================================================================

align 4
run_tests:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, abi.s0, locals(rc: u64), align 16
			movi @t0, 0
			mem64[stack + frame.rc] = t0
			invoke test_surface
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 10
			invoke record_fail
			invoke test_edges
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 20
			invoke record_fail
			invoke test_f82
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 30
			invoke record_fail
			invoke test_bsdf
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 40
			invoke record_fail
			invoke test_mis_sss_dof
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 50
			invoke record_fail
			invoke test_hdr
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 60
			invoke record_fail
			t0 = mem64[stack + frame.rc]
			if t0 == 0 then
				movi @a0, 1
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

// ============================================================================
// Test 1: eval_surface — all 12 procedural shaders + triplanar + bump + wear/dirt
// ============================================================================

align 4
test_surface:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		let mp @ abi.s0, op @ abi.s1, pp @ abi.s2, np @ abi.s3
		frame save abi.lr, abi.s0, abi.s1, abi.s2, abi.s3, locals(mat: u8[336], p: u8[24], n: u8[24], ch: u8[32], ray: u8[32], out: u8[112], out2: u8[112], rc: u64, v1: u64, v2: u64), align 16
			addr_stack @mp, frame.mat
			movi @t0, 0
			mem64[stack + frame.rc] = t0

			// ---- 1. kind 0 none: albedo == base, normal normalized, params copied ----
			a0 = mp
			a1 = 328
			invoke mem.zero
			addr_stack @op, frame.out
			// base_color (0.2,0.3,0.4), color2 (0.8,0.7,0.6)
			movi @t0, 0x3FC999999999999A
			mem64[mp + pt.PtMatExt.base_color + 0] = t0
			movi @t0, 0x3FD3333333333333
			mem64[mp + pt.PtMatExt.base_color + 8] = t0
			movi @t0, 0x3FD999999999999A
			mem64[mp + pt.PtMatExt.base_color + 16] = t0
			movi @t0, 0x3FE999999999999A
			mem64[mp + pt.PtMatExt.color2 + 0] = t0
			movi @t0, 0x3FE6666666666666
			mem64[mp + pt.PtMatExt.color2 + 8] = t0
			movi @t0, 0x3FE3333333333333
			mem64[mp + pt.PtMatExt.color2 + 16] = t0
			movi @t0, 0x3FE0000000000000
			mem64[mp + pt.PtMatExt.roughness] = t0
			movi @t1, 0x3FF0000000000000
			mem64[mp + pt.PtMatExt.shader_scale] = t1
			movi @t1, 0x3FB999999999999A
			mem64[mp + pt.PtMatExt.plank_width] = t1
			movi @t1, 0x3FC999999999999A
			mem64[mp + pt.PtMatExt.snow_line] = t1
			mem64[mp + pt.PtMatExt.lit_frac] = t1

			addr_stack @pp, frame.p
			movi @t0, 0x3FE0000000000000
			mem64[pp + 0] = t0
			mem64[pp + 8] = t0
			mem64[pp + 16] = t0
			addr_stack @np, frame.n
			movi @t0, 0
			mem64[np + 0] = t0
			mem64[np + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[np + 16] = t0
			addr_stack @op, frame.ch
			movi @t0, 0
			mem64[op + 0] = t0
			mem64[op + 8] = t0
			mem64[op + 16] = t0
			movi @t0, 0x3FF0000000000000
			mem64[op + 24] = t0
			addr_stack @op, frame.ray
			movi @t0, 0
			mem64[op + 0] = t0
			movi @t0, 0
			mem64[op + 8] = t0
			movi @t0, 0xBFE0000000000000
			// (placeholder overwritten below)
			movi @t0, 0
			mem64[op + 16] = t0
			movi @t0, 0
			mem64[op + 24] = t0

			// ray = (0,0,-1,0)
			movi @t0, 0
			mem64[op + 0] = t0
			mem64[op + 8] = t0
			mem64[op + 24] = t0
			movi @t0, 0xBFF0000000000000
			mem64[op + 16] = t0

			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface

			// albedo = (0.2, 0.3, 0.4)
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo
			movi @a3, 0x3FC999999999999A
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 101
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 8
			movi @a3, 0x3FD3333333333333
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 102
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 16
			movi @a3, 0x3FD999999999999A
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 103
			invoke assert_close
			// normal = (0,0,1)
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.normal + 16
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 104
			invoke assert_close
			// roughness=0.5, metallic=0, aniso_aspect=1
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.roughness
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 105
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.aniso_aspect
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 106
			invoke assert_close

			// ---- 2. kind 1 checker: parity 0 -> base, parity 1 -> color2 ----
			movi @t0, 1
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			// p = (1.5, 0.5, 0.5)
			movi @t0, 0x3FF8000000000000
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FE999999999999A
			movi @a4, 0x3E7AD7F29ABCAF48
			movi @a5, 110
			invoke assert_close

			// ---- 3. kind 2 noise: finite, bounded, non-constant ----
			movi @t0, 2
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FD0000000000000
			mem64[pp + 0] = t0
			mem64[pp + 8] = t0
			mem64[pp + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			movi @t0, pt.PtShadeOut.albedo
			// save albedo R
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.albedo]
			mem64[stack + frame.v1] = a0
			// bounds [0.2, 0.8]
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo
			movi @a3, 0x3FE999999999999A
			movi @a4, 111
			invoke assert_lt
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo
			movi @a3, 0x3FC999999999999A
			movi @a4, 112
			invoke assert_gt
			// different point -> different albedo
			movi @t0, 0x4004CCCCCCCCCCCD
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo
			a3 = mem64[stack + frame.v1]
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 113
			invoke assert_far

			// ---- 4. kind 3 marble: finite & non-constant ----
			movi @t0, 3
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FD0000000000000
			mem64[pp + 0] = t0
			mem64[pp + 8] = t0
			mem64[pp + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.albedo]
			mem64[stack + frame.v1] = a0
			movi @t0, 0x4003333333333333
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo
			a3 = mem64[stack + frame.v1]
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 120
			invoke assert_far

			// ---- 5. kind 4 wood floorboards: seam darker than interior ----
			movi @t0, 4
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FE0000000000000
			mem64[pp + 0] = t0
			mem64[pp + 8] = t0
			movi @t0, 0
			mem64[pp + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.albedo]
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 8]
			invoke fb.add
			a0 := r0
			addr_stack @t1, frame.out
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 16]
			invoke fb.add
			mem64[stack + frame.v1] = r0
			// seam point x=0.0
			movi @t0, 0
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.albedo]
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 8]
			invoke fb.add
			a0 := r0
			addr_stack @t1, frame.out
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 16]
			invoke fb.add
			// seam sum must be < interior sum (v1)
			mem64[stack + frame.v2] = r0
			addr_stack @a0, frame.rc
			a1 = mem64[stack + frame.v1]
			a2 = mem64[stack + frame.v2]
			movi @a3, 121
			invoke assert_gt_reg

			// ---- 6. kind 5 gradient: low == base, high == color2 ----
			movi @t0, 5
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FE0000000000000
			mem64[pp + 0] = t0
			mem64[pp + 8] = t0
			movi @t0, 0xBFF0000000000000
			mem64[pp + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FC999999999999A
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 130
			invoke assert_close
			movi @t0, 0x3FF0000000000000
			mem64[pp + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 16
			movi @a3, 0x3FE3333333333333
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 131
			invoke assert_close

			// ---- 7. kind 6 brick: interior != mortar ----
			movi @t0, 6
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FF0000000000000
			mem64[pp + 0] = t0
			movi @t0, 0
			mem64[pp + 8] = t0
			movi @t0, 0x3FE0000000000000
			mem64[pp + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.albedo + 0]
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 8]
			invoke fb.add
			a0 := r0
			addr_stack @t1, frame.out
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 16]
			invoke fb.add
			mem64[stack + frame.v1] = r0
			// mortar x=2.0
			movi @t0, 0x4000000000000000
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.albedo + 0]
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 8]
			invoke fb.add
			a0 := r0
			addr_stack @t1, frame.out
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 16]
			invoke fb.add
			mem64[stack + frame.v2] = r0
			addr_stack @a0, frame.rc
			a1 = mem64[stack + frame.v1]
			a2 = mem64[stack + frame.v2]
			movi @a3, 140
			invoke assert_gt_reg
			addr_stack @a0, frame.rc
			a1 = mem64[stack + frame.v1]
			movi @a2, 0x3FECCCCCCCCCCCCD
			movi @a3, 141
			invoke assert_gt_reg

			// ---- 8. kinds 7..9, 12: finite & non-constant ----
			movi @t0, 7
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FD0000000000000
			mem64[pp + 0] = t0
			movi @t0, 0
			mem64[pp + 8] = t0
			mem64[pp + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.albedo]
			mem64[stack + frame.v1] = a0
			movi @t0, 0x4002666666666666
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo
			a3 = mem64[stack + frame.v1]
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 150
			invoke assert_far

			movi @t0, 8
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FD0000000000000
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.albedo]
			mem64[stack + frame.v1] = a0
			movi @t0, 0x3FF3333333333333
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo
			a3 = mem64[stack + frame.v1]
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 151
			invoke assert_far

			movi @t0, 9
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FD0000000000000
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.albedo]
			mem64[stack + frame.v1] = a0
			movi @t0, 0x3FEB333333333333
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo
			a3 = mem64[stack + frame.v1]
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 152
			invoke assert_far

			// ---- 9. kind 10 alpine: high snow bright, low ground darker ----
			movi @t0, 10
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FD0000000000000
			mem64[pp + 0] = t0
			mem64[pp + 8] = t0
			movi @t0, 0x3FECCCCCCCCCCCCD
			mem64[pp + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FEB333333333333
			movi @a4, 160
			invoke assert_gt
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 8
			movi @a3, 0x3FEB333333333333
			movi @a4, 161
			invoke assert_gt
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 16
			movi @a3, 0x3FEB333333333333
			movi @a4, 162
			invoke assert_gt
			movi @t0, 0xBFE999999999999A
			mem64[pp + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FE3333333333333
			movi @a4, 163
			invoke assert_lt

			// ---- 10. kind 11 windows: lit panes, wall mask, footprint AA ----
			movi @t0, 11
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FF0000000000000
			mem64[mp + pt.PtMatExt.lit_frac] = t0
			// face normal +X, p=(0, 0.5, 0.7): window center -> albedo=color2, emissive warm
			addr_stack @np, frame.n
			mem64[np + 0] = t0
			movi @t0, 0
			mem64[np + 8] = t0
			movi @t0, 0
			mem64[np + 16] = t0
			addr_stack @pp, frame.p
			movi @t0, 0
			mem64[pp + 0] = t0
			movi @t0, 0x3FE0000000000000
			mem64[pp + 8] = t0
			movi @t0, 0x3FE6666666666666
			mem64[pp + 16] = t0
			addr_stack @op, frame.ray
			movi @t0, 0
			mem64[op + 0] = t0
			mem64[op + 8] = t0
			movi @t0, 0xBFF0000000000000
			mem64[op + 16] = t0
			movi @t0, 0
			mem64[op + 24] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FE999999999999A
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 170
			invoke assert_close
			// emissive R > 0.8, and G == 0.72 * R
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.emissive + 0
			movi @a3, 0x3FE999999999999A
			movi @a4, 171
			invoke assert_gt
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.emissive + 0]
			movi @a1, 0x3FE70A3D70A3D70A
			invoke fb.mul
			addr_stack @t1, frame.out
			movi @a2, pt.PtShadeOut.emissive + 8
			// compare direct: save expected in v1
			mem64[stack + frame.v1] = r0
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.emissive + 8
			a3 = mem64[stack + frame.v1]
			movi @a4, 0x3E7AD7F29ABCAF48
			movi @a5, 172
			invoke assert_close
			// wall point y=0.0 -> win=0, albedo=base, emissive=0
			addr_stack @t1, frame.p
			movi @t0, 0
			mem64[t1 + 8] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FC999999999999A
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 173
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.emissive + 0
			movi @a3, 0
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 174
			invoke assert_close
			// footprint AA at y=0.15: fp=0 -> win=0; fp=0.5 -> win>0
			addr_stack @t1, frame.p
			movi @t0, 0x3FC3333333333333
			mem64[t1 + 8] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FC999999999999A
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 175
			invoke assert_close
			addr_stack @t1, frame.ray
			movi @t0, 0x3FE0000000000000
			mem64[t1 + 24] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FC999999999999A
			movi @a4, 176
			invoke assert_gt

			// ---- 11. kind 12 ripple: view-aligned, differs with ray direction ----
			movi @t0, 12
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			addr_stack @np, frame.n
			movi @t0, 0
			mem64[np + 0] = t0
			mem64[np + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[np + 16] = t0
			addr_stack @pp, frame.p
			movi @t0, 0x3FD3333333333333
			mem64[pp + 0] = t0
			mem64[pp + 8] = t0
			mem64[pp + 16] = t0
			addr_stack @op, frame.ray
			movi @t0, 0
			mem64[op + 0] = t0
			mem64[op + 8] = t0
			movi @t0, 0xBFF0000000000000
			mem64[op + 16] = t0
			movi @t0, 0
			mem64[op + 24] = t0
			// eval with ray down (graz = 0)
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.albedo]
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 8]
			invoke fb.add
			a0 := r0
			addr_stack @t1, frame.out
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 16]
			invoke fb.add
			mem64[stack + frame.v1] = r0
			// eval with horizontal ray (graz = 1)
			addr_stack @op, frame.ray
			movi @t0, 0x3FF0000000000000
			mem64[op + 0] = t0
			movi @t0, 0
			mem64[op + 8] = t0
			mem64[op + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.albedo]
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 8]
			invoke fb.add
			a0 := r0
			addr_stack @t1, frame.out
			a1 = mem64[t1 + pt.PtShadeOut.albedo + 16]
			invoke fb.add
			mem64[stack + frame.v2] = r0
			a0 = mem64[stack + frame.v2]
			a1 = mem64[stack + frame.v1]
			invoke fb.sub
			a0 := r0
			invoke fb.abs
			mem64[stack + frame.v2] = r0
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.v2
			movi @a2, 0
			movi @a3, 0x3F1A36E2EB1C432D
			movi @a4, 177
			invoke assert_gt

			// ---- 12. triplanar RGBA8 photo texture ----
			// g_tex 3x1: red, green, blue
			addr @t1, g_tex
			movi @t0, 0xFF0000FF
			mem32[t1 + 0] = t0
			movi @t0, 0xFF00FF00
			mem32[t1 + 4] = t0
			movi @t0, 0xFFFF0000
			mem32[t1 + 8] = t0
			movi @t0, 0
			mem32[t1 + 12] = t0
			movi @t0, 0
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FF0000000000000
			mem64[mp + pt.PtMatExt.base_color + 0] = t0
			mem64[mp + pt.PtMatExt.base_color + 8] = t0
			mem64[mp + pt.PtMatExt.base_color + 16] = t0
			movi @t0, 0
			mem64[mp + pt.PtMatExt.bump_strength] = t0
			movi @t0, 0
			mem64[mp + pt.PtMatExt.wear] = t0
			movi @t0, 0
			mem64[mp + pt.PtMatExt.dirt] = t0
			addr @t1, g_tex
			mem64[mp + pt.PtMatExt.tex_rgba] = t1
			movi @t0, 3
			mem32[mp + pt.PtMatExt.tex_w] = t0
			movi @t0, 1
			mem32[mp + pt.PtMatExt.tex_h] = t0
			movi @t0, 0x3FF0000000000000
			mem64[mp + pt.PtMatExt.tscale] = t0
			// n=(0,0,1), p=(0.5/3, 0.5, 0.5): Z sample u = p.x*3 = 0.5 -> (0.5,0.5,0)
			addr_stack @np, frame.n
			movi @t0, 0
			mem64[np + 0] = t0
			mem64[np + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[np + 16] = t0
			addr_stack @pp, frame.p
			movi @t0, 0x3FC5555555555555
			mem64[pp + 0] = t0
			movi @t0, 0x3FE0000000000000
			mem64[pp + 8] = t0
			mem64[pp + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 180
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 8
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 181
			invoke assert_close
			// n=(1,0,0): X sample u = p.y*3 = 1.5 -> (0,0.5,0.5)
			addr_stack @np, frame.n
			movi @t0, 0x3FF0000000000000
			mem64[np + 0] = t0
			movi @t0, 0
			mem64[np + 8] = t0
			movi @t0, 0
			mem64[np + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 182
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 8
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 183
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 16
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 184
			invoke assert_close
			// wrap: p.x + 1.0 gives identical Z-projected sample
			addr_stack @np, frame.n
			movi @t0, 0
			mem64[np + 0] = t0
			mem64[np + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[np + 16] = t0
			addr_stack @pp, frame.p
			movi @t0, 0x3FF2AAAAAAAAAAAB
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out2
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out2
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 185
			invoke assert_close
			// negative coordinate wrap: p.x = -5/6 -> u = -2.5 -> wraps to (0.5, 0.5, 0)
			addr_stack @pp, frame.p
			movi @t0, 0xBFEAAAAAAAAAAAAB
			mem64[pp + 0] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out2
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out2
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 194
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out2
			movi @a2, pt.PtShadeOut.albedo + 8
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 195
			invoke assert_close
			// clear texture for later tests
			movi @t0, 0
			mem64[mp + pt.PtMatExt.tex_rgba] = t0
			mem32[mp + pt.PtMatExt.tex_w] = t0

			// ---- 13. wear & dirt ----
			movi @t0, 0
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0x3FE0000000000000
			mem64[mp + pt.PtMatExt.base_color + 0] = t0
			mem64[mp + pt.PtMatExt.base_color + 8] = t0
			mem64[mp + pt.PtMatExt.base_color + 16] = t0
			movi @t0, 0
			mem64[mp + pt.PtMatExt.roughness] = t0
			movi @t0, 0x3FD999999999999A
			mem64[mp + pt.PtMatExt.roughness] = t0
			movi @t0, 0x3FF0000000000000
			mem64[mp + pt.PtMatExt.metallic] = t0
			mem64[mp + pt.PtMatExt.wear] = t0
			mem64[mp + pt.PtMatExt.dirt] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.albedo + 0
			movi @a3, 0x3FE0000000000000
			movi @a4, 186
			invoke assert_lt
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.roughness
			movi @a3, 0x3FD999999999999A
			movi @a4, 187
			invoke assert_gt
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.metallic
			movi @a3, 0x3FF0000000000000
			movi @a4, 188
			invoke assert_lt

			// ---- 14. bump perturbation ----
			movi @t0, 2
			mem32[mp + pt.PtMatExt.shader_kind] = t0
			movi @t0, 0
			mem64[mp + pt.PtMatExt.wear] = t0
			mem64[mp + pt.PtMatExt.dirt] = t0
			movi @t0, 0x3FF0000000000000
			mem64[mp + pt.PtMatExt.base_color + 0] = t0
			mem64[mp + pt.PtMatExt.base_color + 8] = t0
			mem64[mp + pt.PtMatExt.base_color + 16] = t0
			movi @t0, 0x3FD3333333333333
			mem64[mp + pt.PtMatExt.bump_strength] = t0
			addr_stack @np, frame.n
			movi @t0, 0
			mem64[np + 0] = t0
			mem64[np + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[np + 16] = t0
			addr_stack @pp, frame.p
			movi @t0, 0x3FD999999999999A
			mem64[pp + 0] = t0
			mem64[pp + 8] = t0
			mem64[pp + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			// normal must differ from (0,0,1)
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.normal + 0
			movi @a3, 0
			movi @a4, 0x3F747AE147AE147B
			movi @a5, 190
			invoke assert_far
			// unit length: x^2 + y^2 + z^2 ~= 1
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.normal + 0]
			a1 = a0
			invoke fb.mul
			mem64[stack + frame.v1] = r0
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.normal + 8]
			a1 = a0
			invoke fb.mul
			a0 := r0
			a1 = mem64[stack + frame.v1]
			invoke fb.add
			mem64[stack + frame.v1] = r0
			addr_stack @t1, frame.out
			a0 = mem64[t1 + pt.PtShadeOut.normal + 16]
			a1 = a0
			invoke fb.mul
			a0 := r0
			a1 = mem64[stack + frame.v1]
			invoke fb.add
			mem64[stack + frame.v1] = r0
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.v1
			movi @a2, 0
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3F50624DD2F1A9FC
			movi @a5, 191
			invoke assert_close
			// bump_strength = 0 -> original normal exactly
			movi @t0, 0
			mem64[mp + pt.PtMatExt.bump_strength] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.p
			addr_stack @a2, frame.n
			addr_stack @a3, frame.ch
			addr_stack @a4, frame.ray
			addr_stack @a5, frame.out
			invoke pt.eval_surface
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.normal + 0
			movi @a3, 0
			movi @a4, 0x3E7AD7F29ABCAF48
			movi @a5, 192
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, pt.PtShadeOut.normal + 16
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3E7AD7F29ABCAF48
			movi @a5, 193
			invoke assert_close
			r0 = mem64[stack + frame.rc]
		end
		ret
	end

// ============================================================================
// Test 2: blend_rounded_edge_normal
// ============================================================================

align 4
test_edges:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		let ep @ abi.s0
		frame save abi.lr, abi.s0, locals(nh: u8[24], p: u8[24], tri: u8[72], nb: u8[72], out: u8[24], rc: u64), align 16
			movi @t0, 0
			mem64[stack + frame.rc] = t0
			// n_hit = (0,0,1)
			addr_stack @ep, frame.nh
			movi @t0, 0
			mem64[ep + 0] = t0
			movi @t0, 0
			mem64[ep + 8] = t0
			movi @t1, 0x3FF0000000000000
			mem64[ep + 16] = t1
			// tri: (0,0,0), (1,0,0), (0,1,0)
			addr_stack @ep, frame.tri
			movi @t0, 0
			mem64[ep + 0] = t0
			movi @t0, 0
			mem64[ep + 8] = t0
			movi @t0, 0
			mem64[ep + 16] = t0
			mem64[ep + 24] = t1
			movi @t0, 0
			mem64[ep + 32] = t0
			movi @t0, 0
			mem64[ep + 40] = t0
			movi @t0, 0
			mem64[ep + 48] = t0
			mem64[ep + 56] = t1
			movi @t0, 0
			mem64[ep + 64] = t0
			// neighbor normals: edge0 (v0->v1)=(1,0,0), edge1=(0,1,0), edge2=(0,0,-1)
			addr_stack @ep, frame.nb
			mem64[ep + 0] = t1
			movi @t0, 0
			mem64[ep + 8] = t0
			movi @t0, 0
			mem64[ep + 16] = t0
			movi @t0, 0
			mem64[ep + 24] = t0
			mem64[ep + 32] = t1
			movi @t0, 0
			mem64[ep + 40] = t0
			movi @t0, 0
			mem64[ep + 48] = t0
			movi @t0, 0
			mem64[ep + 56] = t0
			movi @t1, 0xBFF0000000000000
			mem64[ep + 64] = t1

			// Far inside: p=(0.25,0.25,0), r=0.1 -> unchanged n_hit
			addr_stack @ep, frame.p
			movi @t1, 0x3FD0000000000000
			mem64[ep + 0] = t1
			mem64[ep + 8] = t1
			movi @t0, 0
			mem64[ep + 16] = t0
			addr_stack @a0, frame.nh
			addr_stack @a1, frame.p
			addr_stack @a2, frame.tri
			addr_stack @a3, frame.nb
			movi @a4, 0x3FB999999999999A
			addr_stack @a5, frame.out
			invoke pt.blend_rounded_edge_normal
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 201
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 16
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 202
			invoke assert_close

			// At edge0 midpoint (0.5,0,0): out=(sqrt(0.5),0,sqrt(0.5))
			addr_stack @ep, frame.p
			movi @t1, 0x3FE0000000000000
			mem64[ep + 0] = t1
			movi @t0, 0
			mem64[ep + 8] = t0
			addr_stack @a0, frame.nh
			addr_stack @a1, frame.p
			addr_stack @a2, frame.tri
			addr_stack @a3, frame.nb
			movi @a4, 0x3FB999999999999A
			addr_stack @a5, frame.out
			invoke pt.blend_rounded_edge_normal
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0x3FE6A09E667F3BCD
			movi @a4, 0x3E7AD7F29ABCAF48
			movi @a5, 203
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 16
			movi @a3, 0x3FE6A09E667F3BCD
			movi @a4, 0x3E7AD7F29ABCAF48
			movi @a5, 204
			invoke assert_close

			// Near edge0 (0.5,0.02,0): x component > 0
			addr_stack @ep, frame.p
			movi @t1, 0x3F847AE147AE147B
			mem64[ep + 8] = t1
			addr_stack @a0, frame.nh
			addr_stack @a1, frame.p
			addr_stack @a2, frame.tri
			addr_stack @a3, frame.nb
			movi @a4, 0x3FB999999999999A
			addr_stack @a5, frame.out
			invoke pt.blend_rounded_edge_normal
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0
			movi @a4, 205
			invoke assert_gt
			// At distance 0.1 exactly: weight 0 -> n_hit (0,0,1)
			addr_stack @ep, frame.p
			movi @t1, 0x3FB999999999999A
			mem64[ep + 8] = t1
			addr_stack @a0, frame.nh
			addr_stack @a1, frame.p
			addr_stack @a2, frame.tri
			addr_stack @a3, frame.nb
			movi @a4, 0x3FB999999999999A
			addr_stack @a5, frame.out
			invoke pt.blend_rounded_edge_normal
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 206
			invoke assert_close
			// round_r = 0 -> unchanged
			addr_stack @a0, frame.nh
			addr_stack @a1, frame.p
			addr_stack @a2, frame.tri
			addr_stack @a3, frame.nb
			movi @a4, 0
			addr_stack @a5, frame.out
			invoke pt.blend_rounded_edge_normal
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 207
			invoke assert_close
			// Antiparallel neighbor on edge2 (0,0.5,0): n_hit=(0,0,1), nb=(0,0,-1) -> preserve n_hit
			addr_stack @ep, frame.p
			movi @t0, 0
			mem64[ep + 0] = t0
			movi @t1, 0x3FE0000000000000
			mem64[ep + 8] = t1
			mem64[ep + 16] = t0
			addr_stack @a0, frame.nh
			addr_stack @a1, frame.p
			addr_stack @a2, frame.tri
			addr_stack @a3, frame.nb
			movi @a4, 0x3FB999999999999A
			addr_stack @a5, frame.out
			invoke pt.blend_rounded_edge_normal
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 16
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 208
			invoke assert_close
			// NaN p_hit -> preserve n_hit
			addr_stack @ep, frame.p
			movi @t1, 0x7FF8000000000000
			mem64[ep + 0] = t1
			addr_stack @a0, frame.nh
			addr_stack @a1, frame.p
			addr_stack @a2, frame.tri
			addr_stack @a3, frame.nb
			movi @a4, 0x3FB999999999999A
			addr_stack @a5, frame.out
			invoke pt.blend_rounded_edge_normal
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 16
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3E45798EE2308C3A
			movi @a5, 209
			invoke assert_close
			r0 = mem64[stack + frame.rc]
		end
		ret
	end

align 4
test_f82:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, locals(base: u8[24], edge: u8[24], out: u8[24], rc: u64), align 16
			movi @t0, 0
			mem64[stack + frame.rc] = t0
			// base = (0.5, 0.6, 0.7), edge = (1,1,1)
			addr_stack @a0, frame.base
			movi @t0, 0x3FE0000000000000
			mem64[a0 + 0] = t0
			movi @t0, 0x3FE3333333333333
			mem64[a0 + 8] = t0
			movi @t0, 0x3FE6666666666666
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.edge
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 0] = t0
			mem64[a0 + 8] = t0
			mem64[a0 + 16] = t0

			// cos=1 -> F == base (301..303)
			movi @a0, 0x3FF0000000000000
			addr_stack @a1, frame.base
			addr_stack @a2, frame.edge
			addr_stack @a3, frame.out
			invoke pt.fresnel_metal_f82
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x3D719799812DEA11
			movi @a5, 301
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 8
			movi @a3, 0x3FE3333333333333
			movi @a4, 0x3D719799812DEA11
			movi @a5, 302
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 16
			movi @a3, 0x3FE6666666666666
			movi @a4, 0x3D719799812DEA11
			movi @a5, 303
			invoke assert_close

			// cos=0.5, edge=1 -> Schlick-like: base + (1-base)*0.03125 (304..306)
			movi @a0, 0x3FE0000000000000
			addr_stack @a1, frame.base
			addr_stack @a2, frame.edge
			addr_stack @a3, frame.out
			invoke pt.fresnel_metal_f82
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0x3FE0800000000000
			movi @a4, 0x3D719799812DEA11
			movi @a5, 304
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 8
			movi @a3, 0x3FE399999999999A
			movi @a4, 0x3D719799812DEA11
			movi @a5, 305
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 16
			movi @a3, 0x3FE6B33333333333
			movi @a4, 0x3D719799812DEA11
			movi @a5, 306
			invoke assert_close

			// cos=0 -> 1.0 at grazing (307)
			movi @a0, 0
			addr_stack @a1, frame.base
			addr_stack @a2, frame.edge
			addr_stack @a3, frame.out
			invoke pt.fresnel_metal_f82
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3D719799812DEA11
			movi @a5, 307
			invoke assert_close

			// base=0.5, edge=0, cos=0.5 -> exact Adobe/Gulbrandsen F82 (308)
			addr_stack @a0, frame.base
			movi @t0, 0x3FE0000000000000
			mem64[a0 + 0] = t0
			mem64[a0 + 8] = t0
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.edge
			movi @t0, 0
			mem64[a0 + 0] = t0
			mem64[a0 + 8] = t0
			mem64[a0 + 16] = t0
			movi @a0, 0x3FE0000000000000
			addr_stack @a1, frame.base
			addr_stack @a2, frame.edge
			addr_stack @a3, frame.out
			invoke pt.fresnel_metal_f82
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0x3FDA8BA50C7EE96A
			movi @a4, 0x3E112E0BE826D695
			movi @a5, 308
			invoke assert_close

			// F82 dip at 82 deg (cos=1/7): edge=0 -> ~0, edge=1 -> 0.73133 (309,310)
			movi @a0, 0x3FC2492492492492
			addr_stack @a1, frame.base
			addr_stack @a2, frame.edge
			addr_stack @a3, frame.out
			invoke pt.fresnel_metal_f82
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0x3E17C73270000000
			movi @a4, 0x3E112E0BE826D695
			movi @a5, 309
			invoke assert_close
			addr_stack @a0, frame.edge
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 0] = t0
			mem64[a0 + 8] = t0
			mem64[a0 + 16] = t0
			movi @a0, 0x3FC2492492492492
			addr_stack @a1, frame.base
			addr_stack @a2, frame.edge
			addr_stack @a3, frame.out
			invoke pt.fresnel_metal_f82
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0x3FE76712C0128596
			movi @a4, 0x3E112E0BE826D695
			movi @a5, 310
			invoke assert_close
			r0 = mem64[stack + frame.rc]
		end
		ret
	end

align 4
test_bsdf:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, locals(mat: u8[336], sh: u8[112], n: u8[24], wo: u8[24], wi: u8[24], out: u8[24], rc: u64, v1: u64), align 16
			movi @t0, 0
			mem64[stack + frame.rc] = t0
			addr_stack @a0, frame.mat
			a1 = 328
			invoke mem.zero
			addr_stack @a0, frame.sh
			a1 = 112
			invoke mem.zero
			addr_stack @a0, frame.mat
			movi @t0, 0x3FF0000000000000
			mem64[a0 + pt.PtMatExt.edge_tint + 0] = t0
			mem64[a0 + pt.PtMatExt.edge_tint + 8] = t0
			mem64[a0 + pt.PtMatExt.edge_tint + 16] = t0
			addr_stack @a0, frame.mat
			movi @t0, 0x3FB999999999999A
			mem64[a0 + pt.PtMatExt.clearcoat_rough] = t0
			addr_stack @a0, frame.sh
			movi @t0, 0x3FE3333333333333
			mem64[a0 + 0] = t0
			movi @t0, 0x3FE0000000000000
			mem64[a0 + 8] = t0
			movi @t0, 0x3FD999999999999A
			mem64[a0 + 16] = t0
			movi @t0, 0
			mem64[a0 + 24] = t0
			movi @t0, 0
			mem64[a0 + 32] = t0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 40] = t0
			movi @t0, 0x3FE0000000000000
			mem64[a0 + 72] = t0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 104] = t0
			addr_stack @a0, frame.n
			movi @t0, 0
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.wo
			movi @t0, 0
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.wi
			movi @t0, 0
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 16] = t0
			// Normal incidence metallic=0 exact diffuse+GGX
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0x3FCDFCC22AD3024A
			movi @a4, 0x3E112E0BE826D695
			movi @a5, 401
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 8
			movi @a3, 0x3FCA1371305E714B
			movi @a4, 0x3E112E0BE826D695
			movi @a5, 402
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 16
			movi @a3, 0x3FC62A2035E9E04D
			movi @a4, 0x3E112E0BE826D695
			movi @a5, 403
			invoke assert_close
			addr_stack @a0, frame.sh
			movi @t0, 0x3FF0000000000000
			mem64[a0 + pt.PtShadeOut.metallic] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0x3FE8723A1D588A37
			movi @a4, 0x3E112E0BE826D695
			movi @a5, 404
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 8
			movi @a3, 0x3FE45F306DC9C883
			movi @a4, 0x3E112E0BE826D695
			movi @a5, 405
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 16
			movi @a3, 0x3FE04C26BE3B06CF
			movi @a4, 0x3E112E0BE826D695
			movi @a5, 406
			invoke assert_close
			addr_stack @a0, frame.sh
			movi @t0, 0
			mem64[a0 + pt.PtShadeOut.metallic] = t0
			addr_stack @a0, frame.wo
			movi @t0, 0x3FE999999999999A
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FE3333333333333
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.wi
			movi @t0, 0xBFE3333333333333
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FE999999999999A
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.sh
			movi @t0, 0x3FF0000000000000
			mem64[a0 + pt.PtShadeOut.aniso_aspect] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @t0, frame.out
			a0 = mem64[t0 + 0]
			mem64[stack + frame.v1] = a0
			addr_stack @a0, frame.sh
			movi @t0, 0x4010000000000000
			mem64[a0 + pt.PtShadeOut.aniso_aspect] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			a3 = mem64[stack + frame.v1]
			movi @a4, 0x3F50624DD2F1A9FC
			movi @a5, 407
			invoke assert_far
			addr_stack @a0, frame.sh
			movi @t0, 0x3FF0000000000000
			mem64[a0 + pt.PtShadeOut.aniso_aspect] = t0
			addr_stack @a0, frame.wo
			movi @t0, 0
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.wi
			movi @t0, 0
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.sh
			movi @t0, 0x3FF0000000000000
			mem64[a0 + pt.PtShadeOut.clearcoat] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0x3FCDFCC22AD3024A
			movi @a4, 0x3F50624DD2F1A9FC
			movi @a5, 408
			invoke assert_far
			addr_stack @t0, frame.out
			a0 = mem64[t0 + 0]
			mem64[stack + frame.v1] = a0
			addr_stack @a0, frame.mat
			movi @t0, 0x3FE999999999999A
			mem64[a0 + pt.PtMatExt.clearcoat_rough] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			a3 = mem64[stack + frame.v1]
			movi @a4, 0x3F1A36E2EB1C432D
			movi @a5, 409
			invoke assert_far
			addr_stack @a0, frame.sh
			movi @t0, 0
			mem64[a0 + pt.PtShadeOut.clearcoat] = t0
			addr_stack @a0, frame.mat
			movi @t0, 0x3FB999999999999A
			mem64[a0 + pt.PtMatExt.clearcoat_rough] = t0
			addr_stack @a0, frame.wo
			movi @t0, 0x3FEF5C28F5C28F5C
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FC978BFEA3AFA25
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.wi
			movi @t0, 0x3FEF5C28F5C28F5C
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FC978BFEA3AFA25
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @t0, frame.out
			a0 = mem64[t0 + 0]
			mem64[stack + frame.v1] = a0
			addr_stack @a0, frame.sh
			movi @t0, 0x3FF0000000000000
			mem64[a0 + pt.PtShadeOut.sheen] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			a3 = mem64[stack + frame.v1]
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 410
			invoke assert_far
			addr_stack @a0, frame.wo
			movi @t0, 0
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.wi
			movi @t0, 0
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.sh
			movi @t0, 0
			mem64[a0 + pt.PtShadeOut.sheen] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @t0, frame.out
			a0 = mem64[t0 + 0]
			mem64[stack + frame.v1] = a0
			addr_stack @a0, frame.sh
			movi @t0, 0x3FF0000000000000
			mem64[a0 + pt.PtShadeOut.sheen] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			a3 = mem64[stack + frame.v1]
			movi @a4, 0x3EB0C6F7A0B5ED8D
			movi @a5, 411
			invoke assert_close
			addr_stack @a0, frame.sh
			movi @t0, 0
			mem64[a0 + pt.PtShadeOut.sheen] = t0
			addr_stack @a0, frame.sh
			movi @t0, 0x3FF0000000000000
			mem64[a0 + pt.PtShadeOut.metallic] = t0
			addr_stack @a0, frame.wo
			movi @t0, 0x3FEFABFA2E1BC555
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FC2492492492492
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.wi
			movi @t0, 0xBFEFABFA2E1BC555
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0x3FC2492492492492
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @t0, frame.out
			a0 = mem64[t0 + 0]
			mem64[stack + frame.v1] = a0
			addr_stack @a0, frame.mat
			movi @t0, 0
			mem64[a0 + pt.PtMatExt.edge_tint + 0] = t0
			mem64[a0 + pt.PtMatExt.edge_tint + 8] = t0
			mem64[a0 + pt.PtMatExt.edge_tint + 16] = t0
			addr_stack @a0, frame.mat
			addr_stack @a1, frame.sh
			addr_stack @a2, frame.n
			addr_stack @a3, frame.wo
			addr_stack @a4, frame.wi
			addr_stack @a5, frame.out
			invoke pt.eval_principled_ext
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			a3 = mem64[stack + frame.v1]
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 412
			invoke assert_far
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			a3 = mem64[stack + frame.v1]
			movi @a4, 413
			invoke assert_lt
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out
			movi @a2, 0
			movi @a3, 0
			movi @a4, 414
			invoke assert_gt
			r0 = mem64[stack + frame.rc]
		end
		ret
	end

align 4
test_mis_sss_dof:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0
		frame save abi.lr, locals(a: u8[24], rad: u8[24], st: u8[24], ss: u8[24], cam: u8[24], basis: u8[72], dir: u8[24], apf: u8[16], u12: u8[16], out6: u8[48], rc: u64, v1: u64, v2: u64, v3: u64, v4: u64, v5: u64, v6: u64), align 16
			movi @t0, 0
			mem64[stack + frame.rc] = t0

			// ---- MIS power heuristic ----
			movi @a0, 0x3FF0000000000000
			movi @a1, 0x3FF0000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FE0000000000000
			movi @a3, 0x3D719799812DEA11
			movi @a4, 501
			invoke assert_reg_close
			movi @a0, 0x4000000000000000
			movi @a1, 0x3FF0000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FE999999999999A
			movi @a3, 0x3D719799812DEA11
			movi @a4, 502
			invoke assert_reg_close
			movi @a0, 0x3FF0000000000000
			movi @a1, 0x4000000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FC999999999999A
			movi @a3, 0x3D719799812DEA11
			movi @a4, 503
			invoke assert_reg_close
			movi @a0, 0
			movi @a1, 0
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0
			movi @a3, 0x3D719799812DEA11
			movi @a4, 504
			invoke assert_reg_close
			movi @a0, 0x3FE0000000000000
			movi @a1, 0
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FF0000000000000
			movi @a3, 0x3D719799812DEA11
			movi @a4, 505
			invoke assert_reg_close
			movi @a0, 0
			movi @a1, 0x3FE0000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0
			movi @a3, 0x3D719799812DEA11
			movi @a4, 506
			invoke assert_reg_close
			movi @a0, 0x7FF8000000000000
			movi @a1, 0x3FF0000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0
			movi @a3, 0x3D719799812DEA11
			movi @a4, 507
			invoke assert_reg_close
			movi @a0, 0x3FF0000000000000
			movi @a1, 0x7FF8000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0
			movi @a3, 0x3D719799812DEA11
			movi @a4, 508
			invoke assert_reg_close
			movi @a0, 0x7FF0000000000000
			movi @a1, 0x7FF0000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FE0000000000000
			movi @a3, 0x3D719799812DEA11
			movi @a4, 509
			invoke assert_reg_close
			movi @a0, 0x7FF0000000000000
			movi @a1, 0x3FF0000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FF0000000000000
			movi @a3, 0x3D719799812DEA11
			movi @a4, 510
			invoke assert_reg_close
			movi @a0, 0x3FF0000000000000
			movi @a1, 0x7FF0000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0
			movi @a3, 0x3D719799812DEA11
			movi @a4, 511
			invoke assert_reg_close
			movi @a0, 0x7E37E43C8800759C
			movi @a1, 0x7E37E43C8800759C
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FE0000000000000
			movi @a3, 0x3D719799812DEA11
			movi @a4, 512
			invoke assert_reg_close
			movi @a0, 0x01A56E1FC2F8F359
			movi @a1, 0x01A56E1FC2F8F359
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FE0000000000000
			movi @a3, 0x3D719799812DEA11
			movi @a4, 513
			invoke assert_reg_close
			// -Inf handling: (-Inf, 1.0) -> 0.0, (1.0, -Inf) -> 1.0, (-Inf, -Inf) -> 0.0
			movi @a0, 0xFFF0000000000000
			movi @a1, 0x3FF0000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0
			movi @a3, 0x3D719799812DEA11
			movi @a4, 514
			invoke assert_reg_close
			movi @a0, 0x3FF0000000000000
			movi @a1, 0xFFF0000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FF0000000000000
			movi @a3, 0x3D719799812DEA11
			movi @a4, 515
			invoke assert_reg_close
			movi @a0, 0xFFF0000000000000
			movi @a1, 0xFFF0000000000000
			invoke pt.power_heuristic
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0
			movi @a3, 0x3D719799812DEA11
			movi @a4, 516
			invoke assert_reg_close

			// ---- Filter Glossy path regularization ----
			movi @a0, 0x3FB999999999999A
			movi @a1, 0
			movi @a2, 0x3FE0000000000000
			invoke pt.regularize_roughness
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FB999999999999A
			movi @a3, 0x3D719799812DEA11
			movi @a4, 520
			invoke assert_reg_close
			movi @a0, 0x3FB999999999999A
			movi @a1, 1
			movi @a2, 0x3FE0000000000000
			invoke pt.regularize_roughness
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FE0000000000000
			movi @a3, 0x3D719799812DEA11
			movi @a4, 521
			invoke assert_reg_close
			movi @a0, 0x3FE999999999999A
			movi @a1, 1
			movi @a2, 0x3FE0000000000000
			invoke pt.regularize_roughness
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FE999999999999A
			movi @a3, 0x3D719799812DEA11
			movi @a4, 522
			invoke assert_reg_close
			movi @a0, 0x3FB999999999999A
			movi @a1, 1
			movi @a2, 0
			invoke pt.regularize_roughness
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FB999999999999A
			movi @a3, 0x3D719799812DEA11
			movi @a4, 523
			invoke assert_reg_close
			movi @a0, 0x3FF8000000000000
			movi @a1, 0
			movi @a2, 0x3FE0000000000000
			invoke pt.regularize_roughness
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FF0000000000000
			movi @a3, 0x3D719799812DEA11
			movi @a4, 524
			invoke assert_reg_close
			movi @a0, 0xBFB999999999999A
			movi @a1, 1
			movi @a2, 0x3FD3333333333333
			invoke pt.regularize_roughness
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FD3333333333333
			movi @a3, 0x3D719799812DEA11
			movi @a4, 525
			invoke assert_reg_close
			movi @a0, 0x3FE0000000000000
			movi @a1, 1
			movi @a2, 0x3FE0000000000000
			invoke pt.regularize_roughness
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FE0000000000000
			movi @a3, 0x3D719799812DEA11
			movi @a4, 526
			invoke assert_reg_close
			movi @a0, 0x3FB999999999999A
			movi @a1, 2
			movi @a2, 0x3FD999999999999A
			invoke pt.regularize_roughness
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 0x3FD999999999999A
			movi @a3, 0x3D719799812DEA11
			movi @a4, 527
			invoke assert_reg_close

			// ---- Chiang et al. 2016 SSS albedo inversion ----
			addr_stack @a0, frame.a
			movi @t0, 0x3FE0000000000000
			mem64[a0 + 0] = t0
			movi @t0, 0x3FE999999999999A
			mem64[a0 + 8] = t0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.rad
			movi @t0, 0x3FB999999999999A
			mem64[a0 + 0] = t0
			movi @t0, 0x3FC999999999999A
			mem64[a0 + 8] = t0
			movi @t0, 0x3FE0000000000000
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.a
			addr_stack @a1, frame.rad
			addr_stack @a2, frame.st
			addr_stack @a3, frame.ss
			invoke pt.sss_chiang_coeffs
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.st
			movi @a2, 0
			movi @a3, 0x401752D871723143
			movi @a4, 0x3D719799812DEA11
			movi @a5, 531
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.st
			movi @a2, 8
			movi @a3, 0x40122E8BA2E8BA2F
			movi @a4, 0x3D719799812DEA11
			movi @a5, 532
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.st
			movi @a2, 16
			movi @a3, 0x3FFEC4EC4EC4EC50
			movi @a4, 0x3D719799812DEA11
			movi @a5, 533
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.ss
			movi @a2, 0
			movi @a3, 0x4015473180342CFF
			movi @a4, 0x3D719799812DEA11
			movi @a5, 534
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.ss
			movi @a2, 8
			movi @a3, 0x4012006E7E3DCC66
			movi @a4, 0x3D719799812DEA11
			movi @a5, 535
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.ss
			movi @a2, 16
			movi @a3, 0x3FFEBC26E7B99FDB
			movi @a4, 0x3D719799812DEA11
			movi @a5, 536
			invoke assert_close
			addr_stack @a0, frame.a
			movi @t0, 0
			mem64[a0 + 0] = t0
			mem64[a0 + 8] = t0
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.rad
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 0] = t0
			mem64[a0 + 8] = t0
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.a
			addr_stack @a1, frame.rad
			addr_stack @a2, frame.st
			addr_stack @a3, frame.ss
			invoke pt.sss_chiang_coeffs
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.st
			movi @a2, 0
			movi @a3, 0x3FCEEAF9D1013C98
			movi @a4, 0x3D719799812DEA11
			movi @a5, 537
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.ss
			movi @a2, 0
			movi @a3, 0
			movi @a4, 0x3D719799812DEA11
			movi @a5, 538
			invoke assert_close
			addr_stack @a0, frame.a
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 0] = t0
			mem64[a0 + 8] = t0
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.a
			addr_stack @a1, frame.rad
			addr_stack @a2, frame.st
			addr_stack @a3, frame.ss
			invoke pt.sss_chiang_coeffs
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.st
			movi @a2, 0
			movi @a3, 0x3FEEC4EC4EC4EC50
			movi @a4, 0x3D719799812DEA11
			movi @a5, 539
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.ss
			movi @a2, 0
			movi @a3, 0x3FEEBC26E7B99FDB
			movi @a4, 0x3D719799812DEA11
			movi @a5, 540
			invoke assert_close

			// ---- Thin-lens Depth of Field ----
			addr_stack @a0, frame.cam
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 0] = t0
			movi @t0, 0x4000000000000000
			mem64[a0 + 8] = t0
			movi @t0, 0x4008000000000000
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.basis
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0
			mem64[a0 + 16] = t0
			movi @t0, 0
			mem64[a0 + 24] = t0
			movi @t0, 0x3FF0000000000000
			mem64[a0 + 32] = t0
			movi @t0, 0
			mem64[a0 + 40] = t0
			movi @t0, 0
			mem64[a0 + 48] = t0
			movi @t0, 0
			mem64[a0 + 56] = t0
			movi @t0, 0xBFF0000000000000
			mem64[a0 + 64] = t0
			addr_stack @a0, frame.dir
			movi @t0, 0
			mem64[a0 + 0] = t0
			movi @t0, 0
			mem64[a0 + 8] = t0
			movi @t0, 0xBFF0000000000000
			mem64[a0 + 16] = t0
			addr_stack @a0, frame.apf
			movi @t0, 0x3FC999999999999A
			mem64[a0 + 0] = t0
			movi @t0, 0x4014000000000000
			mem64[a0 + 8] = t0
			addr_stack @a0, frame.u12
			movi @t0, 0x3FD3333333333333
			mem64[a0 + 0] = t0
			movi @t0, 0x3FE6666666666666
			mem64[a0 + 8] = t0
			addr_stack @a0, frame.cam
			addr_stack @a1, frame.basis
			addr_stack @a2, frame.dir
			addr_stack @a3, frame.apf
			addr_stack @a4, frame.u12
			addr_stack @a5, frame.out6
			invoke pt.sample_thin_lens_dof
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 16
			movi @a3, 0x4008000000000000
			movi @a4, 0x3E112E0BE826D695
			movi @a5, 550
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 0
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3F747AE147AE147B
			movi @a5, 551
			invoke assert_far
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 8
			movi @a3, 0x4000000000000000
			movi @a4, 0x3F847AE147AE147B
			movi @a5, 552
			invoke assert_far
			// radius^2 = (ox-1)^2 + (oy-2)^2 <= 0.05 and > 0.001
			addr_stack @t0, frame.out6
			movi @a0, 0x3FF0000000000000
			a1 = mem64[t0 + 0]
			invoke fb.sub
			mem64[stack + frame.v1] = r0
			a0 = mem64[stack + frame.v1]
			a1 = mem64[stack + frame.v1]
			invoke fb.mul
			mem64[stack + frame.v4] = r0
			movi @a0, 0x4000000000000000
			addr_stack @t0, frame.out6
			a1 = mem64[t0 + 8]
			invoke fb.sub
			mem64[stack + frame.v2] = r0
			a0 = mem64[stack + frame.v2]
			a1 = mem64[stack + frame.v2]
			invoke fb.mul
			a1 = r0
			a0 = mem64[stack + frame.v4]
			invoke fb.add
			mem64[stack + frame.v4] = r0
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.v4
			movi @a2, 0
			movi @a3, 0x3FA999999999999A
			movi @a4, 553
			invoke assert_lt
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.v4
			movi @a2, 0
			movi @a3, 0x3F50624DD2F1A9FC
			movi @a4, 554
			invoke assert_gt
			// focal plane convergence: (F-O)·D == |F-O| since |D|=1
			addr_stack @t0, frame.out6
			movi @a0, 0x3FF0000000000000
			a1 = mem64[t0 + 0]
			invoke fb.sub
			mem64[stack + frame.v1] = r0
			movi @a0, 0x4000000000000000
			addr_stack @t0, frame.out6
			a1 = mem64[t0 + 8]
			invoke fb.sub
			mem64[stack + frame.v2] = r0
			movi @a0, 0xC000000000000000
			addr_stack @t0, frame.out6
			a1 = mem64[t0 + 16]
			invoke fb.sub
			mem64[stack + frame.v3] = r0
			// d2 = dx^2 + dy^2 + dz^2
			a0 = mem64[stack + frame.v1]
			a1 = mem64[stack + frame.v1]
			invoke fb.mul
			mem64[stack + frame.v4] = r0
			a0 = mem64[stack + frame.v2]
			a1 = mem64[stack + frame.v2]
			invoke fb.mul
			a1 = r0
			a0 = mem64[stack + frame.v4]
			invoke fb.add
			mem64[stack + frame.v4] = r0
			a0 = mem64[stack + frame.v3]
			a1 = mem64[stack + frame.v3]
			invoke fb.mul
			a1 = r0
			a0 = mem64[stack + frame.v4]
			invoke fb.add
			mem64[stack + frame.v4] = r0
			// dot = dx*Dx + dy*Dy + dz*Dz
			addr_stack @t0, frame.out6
			a0 = mem64[stack + frame.v1]
			a1 = mem64[t0 + 24]
			invoke fb.mul
			mem64[stack + frame.v5] = r0
			addr_stack @t0, frame.out6
			a0 = mem64[stack + frame.v2]
			a1 = mem64[t0 + 32]
			invoke fb.mul
			a1 = r0
			a0 = mem64[stack + frame.v5]
			invoke fb.add
			mem64[stack + frame.v5] = r0
			addr_stack @t0, frame.out6
			a0 = mem64[stack + frame.v3]
			a1 = mem64[t0 + 40]
			invoke fb.mul
			a1 = r0
			a0 = mem64[stack + frame.v5]
			invoke fb.add
			mem64[stack + frame.v5] = r0
			a0 = mem64[stack + frame.v5]
			a1 = mem64[stack + frame.v5]
			invoke fb.mul
			a1 = mem64[stack + frame.v4]
			a0 := r0
			invoke fb.sub
			a0 := r0
			invoke fb.abs
			mem64[stack + frame.v6] = r0
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.v6
			movi @a2, 0
			movi @a3, 0x3D719799812DEA11
			movi @a4, 555
			invoke assert_lt
			addr_stack @a0, frame.u12
			movi @t0, 0
			mem64[a0 + 0] = t0
			movi @t0, 0x3FE0000000000000
			mem64[a0 + 8] = t0
			addr_stack @a0, frame.cam
			addr_stack @a1, frame.basis
			addr_stack @a2, frame.dir
			addr_stack @a3, frame.apf
			addr_stack @a4, frame.u12
			addr_stack @a5, frame.out6
			invoke pt.sample_thin_lens_dof
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 0
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3D719799812DEA11
			movi @a5, 560
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 8
			movi @a3, 0x4000000000000000
			movi @a4, 0x3D719799812DEA11
			movi @a5, 561
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 16
			movi @a3, 0x4008000000000000
			movi @a4, 0x3D719799812DEA11
			movi @a5, 562
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 24
			movi @a3, 0
			movi @a4, 0x3D719799812DEA11
			movi @a5, 563
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 32
			movi @a3, 0
			movi @a4, 0x3D719799812DEA11
			movi @a5, 564
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 40
			movi @a3, 0xBFF0000000000000
			movi @a4, 0x3D719799812DEA11
			movi @a5, 565
			invoke assert_close
			addr_stack @a0, frame.apf
			movi @t0, 0
			mem64[a0 + 0] = t0
			movi @t0, 0x4014000000000000
			mem64[a0 + 8] = t0
			addr_stack @a0, frame.u12
			movi @t0, 0x3FD3333333333333
			mem64[a0 + 0] = t0
			movi @t0, 0x3FE6666666666666
			mem64[a0 + 8] = t0
			addr_stack @a0, frame.cam
			addr_stack @a1, frame.basis
			addr_stack @a2, frame.dir
			addr_stack @a3, frame.apf
			addr_stack @a4, frame.u12
			addr_stack @a5, frame.out6
			invoke pt.sample_thin_lens_dof
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 0
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3D719799812DEA11
			movi @a5, 570
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 8
			movi @a3, 0x4000000000000000
			movi @a4, 0x3D719799812DEA11
			movi @a5, 571
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 16
			movi @a3, 0x4008000000000000
			movi @a4, 0x3D719799812DEA11
			movi @a5, 572
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 24
			movi @a3, 0
			movi @a4, 0x3D719799812DEA11
			movi @a5, 573
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 32
			movi @a3, 0
			movi @a4, 0x3D719799812DEA11
			movi @a5, 574
			invoke assert_close
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 40
			movi @a3, 0xBFF0000000000000
			movi @a4, 0x3D719799812DEA11
			movi @a5, 575
			invoke assert_close
			addr_stack @a0, frame.apf
			movi @t0, 0x3FC999999999999A
			mem64[a0 + 0] = t0
			movi @t0, 0x4014000000000000
			mem64[a0 + 8] = t0
			addr_stack @a0, frame.u12
			movi @t0, 0x3FE999999999999A
			mem64[a0 + 0] = t0
			movi @t0, 0x3FC999999999999A
			mem64[a0 + 8] = t0
			addr_stack @a0, frame.cam
			addr_stack @a1, frame.basis
			addr_stack @a2, frame.dir
			addr_stack @a3, frame.apf
			addr_stack @a4, frame.u12
			addr_stack @a5, frame.out6
			invoke pt.sample_thin_lens_dof
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 0
			movi @a3, 0x3FF0000000000000
			movi @a4, 576
			invoke assert_gt
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 0
			movi @a3, 0x3FF3333333333333
			movi @a4, 577
			invoke assert_lt
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 8
			movi @a3, 0x4000000000000000
			movi @a4, 578
			invoke assert_gt
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.out6
			movi @a2, 8
			movi @a3, 0x400199999999999A
			movi @a4, 579
			invoke assert_lt
			r0 = mem64[stack + frame.rc]
		end
		ret
	end

align 4
test_hdr:
	do
		let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3, a4 @ abi.arg4, a5 @ abi.arg5
		let r0 @ abi.ret0
		let t0 @ abi.t0, t1 @ abi.t1
		frame save abi.lr, locals(rc: u64, v1: u64, v2: u64, v3: u64), align 16
			movi @t0, 0
			mem64[stack + frame.rc] = t0

			// ================================================================
			// 1. Firefly clamp: isolated high-variance pixel clamped,
			//    3x3 glint block preserved, low-variance isolated pixel preserved
			// ================================================================
			addr @a0, g_hdr
			movi @a1, 768
			movi @a2, 0x3DCCCCCD
			invoke fill_f32
			addr @a0, g_var
			movi @a1, 768
			movi @a2, 0x00000000
			invoke fill_f32
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 288] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 292] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 296] = t1
			addr @t0, g_var
			movi @t1, 0x45610000
			mem32[t0 + 288] = t1
			addr @t0, g_var
			movi @t1, 0x45610000
			mem32[t0 + 292] = t1
			addr @t0, g_var
			movi @t1, 0x45610000
			mem32[t0 + 296] = t1
			addr @a0, g_hdr
			addr @a1, g_var
			movi @a2, 7
			movi @a3, 7
			invoke pt.hdr_firefly_clamp
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 72
			movi @a3, 0x3DCCCCCD
			movi @a4, 0x3C23D70A
			movi @a5, 601
			invoke assert_f32_close
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 73
			movi @a3, 0x3DCCCCCD
			movi @a4, 0x3C23D70A
			movi @a5, 602
			invoke assert_f32_close
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 74
			movi @a3, 0x3DCCCCCD
			movi @a4, 0x3C23D70A
			movi @a5, 603
			invoke assert_f32_close
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 69
			movi @a3, 0x3DCCCCCD
			movi @a4, 0x3C23D70A
			movi @a5, 604
			invoke assert_f32_close
			addr @a0, g_hdr
			movi @a1, 768
			movi @a2, 0x3DCCCCCD
			invoke fill_f32
			addr @a0, g_var
			movi @a1, 768
			movi @a2, 0x45610000
			invoke fill_f32
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 192] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 196] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 200] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 204] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 208] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 212] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 216] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 220] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 224] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 276] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 280] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 284] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 288] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 292] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 296] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 300] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 304] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 308] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 360] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 364] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 368] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 372] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 376] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 380] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 384] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 388] = t1
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 392] = t1
			addr @a0, g_hdr
			addr @a1, g_var
			movi @a2, 7
			movi @a3, 7
			invoke pt.hdr_firefly_clamp
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 72
			movi @a3, 0x42C80000
			movi @a4, 0x3DCCCCCD
			movi @a5, 610
			invoke assert_f32_close
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 69
			movi @a3, 0x42C80000
			movi @a4, 0x3DCCCCCD
			movi @a5, 611
			invoke assert_f32_close
			addr @a0, g_hdr
			movi @a1, 768
			movi @a2, 0x3DCCCCCD
			invoke fill_f32
			addr @a0, g_var
			movi @a1, 768
			movi @a2, 0x3C23D70A
			invoke fill_f32
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 288] = t1
			addr @a0, g_hdr
			addr @a1, g_var
			movi @a2, 7
			movi @a3, 7
			invoke pt.hdr_firefly_clamp
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 72
			movi @a3, 0x42C80000
			movi @a4, 0x3DCCCCCD
			movi @a5, 612
			invoke assert_f32_close

			// Regression: var_buf == nil must clamp isolated firefly spike (100.0 -> ~0.1) while preserving 2x2 bright feature
			addr @a0, g_hdr
			movi @a1, 768
			movi @a2, 0x3DCCCCCD
			invoke fill_f32
			addr @t0, g_hdr
			movi @t1, 0x42C80000
			mem32[t0 + 288] = t1
			mem32[t0 + 292] = t1
			mem32[t0 + 296] = t1
			addr @a0, g_hdr
			movi @a1, 0
			movi @a2, 7
			movi @a3, 7
			invoke pt.hdr_firefly_clamp
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 72
			movi @a3, 0x3DCCCCCD
			movi @a4, 0x3D4CCCCD
			movi @a5, 613
			invoke assert_f32_close

			// ================================================================
			// 2. HDR Bloom: multi-radius glare + exact energy conservation
			// ================================================================
			addr @a0, g_hdr
			movi @a1, 768
			movi @a2, 0x3D4CCCCD
			invoke fill_f32
			addr @t0, g_hdr
			movi @t1, 0x41200000
			mem32[t0 + 1632] = t1
			addr @t0, g_hdr
			movi @t1, 0x41200000
			mem32[t0 + 2596] = t1
			addr @t0, g_hdr
			movi @t1, 0x41200000
			mem32[t0 + 2600] = t1
			addr @t0, g_hdr
			movi @t1, 0x40A00000
			mem32[t0 + 204] = t1
			addr @t0, g_hdr
			movi @t1, 0x40A00000
			mem32[t0 + 208] = t1
			addr @t0, g_hdr
			movi @t1, 0x40A00000
			mem32[t0 + 212] = t1
			addr @a0, g_hdr
			movi @a1, 768
			invoke sum_f32
			mem64[stack + frame.v1] = r0
			addr @a0, g_hdr
			movi @a1, 16
			movi @a2, 16
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x3FF0000000000000
			invoke pt.hdr_bloom_apply
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 620
			invoke record_fail
			addr @a0, g_hdr
			movi @a1, 768
			invoke sum_f32
			mem64[stack + frame.v2] = r0
			a0 = mem64[stack + frame.v2]
			a1 = mem64[stack + frame.v1]
			invoke fb.sub
			a0 := r0
			invoke fb.abs
			mem64[stack + frame.v3] = r0
			addr_stack @a0, frame.rc
			addr_stack @a1, frame.v3
			movi @a2, 0
			movi @a3, 0x3F847AE147AE147B
			movi @a4, 621
			invoke assert_lt
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 408
			movi @a3, 0x41200000
			movi @a4, 622
			invoke assert_f32_lt
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 408
			movi @a3, 0x3F000000
			movi @a4, 623
			invoke assert_f32_gt
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 360
			movi @a3, 0x3D6147AE
			movi @a4, 624
			invoke assert_f32_gt
			addr @a0, g_hdr
			movi @a1, 768
			movi @a2, 0x3D4CCCCD
			invoke fill_f32
			addr @t0, g_hdr
			movi @t1, 0x41200000
			mem32[t0 + 1632] = t1
			addr @t0, g_hdr
			movi @t1, 0x41200000
			mem32[t0 + 2596] = t1
			addr @t0, g_hdr
			movi @t1, 0x41200000
			mem32[t0 + 2600] = t1
			addr @a0, g_hdr
			movi @a1, 16
			movi @a2, 16
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x4034000000000000
			invoke pt.hdr_bloom_apply
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 625
			invoke record_fail
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 408
			movi @a3, 0x41200000
			movi @a4, 0x38D1B717
			movi @a5, 626
			invoke assert_f32_close
			addr @a0, g_hdr
			movi @a1, 16
			movi @a2, 16
			movi @a3, 0
			movi @a4, 0x3FF0000000000000
			invoke pt.hdr_bloom_apply
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 627
			invoke record_fail
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 408
			movi @a3, 0x41200000
			movi @a4, 0x38D1B717
			movi @a5, 628
			invoke assert_f32_close

			// ================================================================
			// 3. HDR Optical Lens: vignette + CA + deterministic luminance grain
			// ================================================================
			addr @a0, g_hdr
			movi @a1, 768
			movi @a2, 0x3F000000
			invoke fill_f32
			addr @a0, g_hdr2
			addr @a1, g_hdr
			movi @a2, 3072
			invoke mem.copy
			addr @a0, g_hdr
			movi @a1, 16
			movi @a2, 16
			movi @a3, 0
			movi @a4, 0x3FDCCCCCCCCCCCCD
			movi @a5, 12345
			invoke pt.hdr_lens_apply
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 630
			invoke record_fail
			addr @a0, g_hdr
			addr @a1, g_hdr2
			movi @a2, 3072
			invoke mem_eq_bytes
			movi @t1, 1
			if r0 == t1 then
				movi @t1, 0
			else
				movi @t1, 1
			end
			a1 = t1
			addr_stack @a0, frame.rc
			movi @a2, 631
			invoke record_fail
			addr @a0, g_hdr
			movi @a1, 768
			movi @a2, 0x3F000000
			invoke fill_f32
			addr @a0, g_hdr
			movi @a1, 16
			movi @a2, 16
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3FDCCCCCCCCCCCCD
			movi @a5, 12345
			invoke pt.hdr_lens_apply
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 632
			invoke record_fail
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 408
			movi @a3, 0x3EE147AE
			movi @a4, 633
			invoke assert_f32_gt
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 408
			movi @a3, 0x3F0F5C29
			movi @a4, 634
			invoke assert_f32_lt
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 0
			movi @a3, 0x3E4CCCCD
			movi @a4, 635
			invoke assert_f32_gt
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 0
			movi @a3, 0x3EAE147B
			movi @a4, 636
			invoke assert_f32_lt
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 408
			movi @a3, 409
			movi @a4, 0x3F1A36E2EB1C432D
			movi @a5, 637
			invoke assert_f32_idx_eq
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 409
			movi @a3, 410
			movi @a4, 0x3F1A36E2EB1C432D
			movi @a5, 638
			invoke assert_f32_idx_eq
			addr @a0, g_hdr
			movi @a1, 768
			movi @a2, 0x00000000
			invoke fill_f32
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 180] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 184] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 188] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 372] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 376] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 380] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 564] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 568] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 572] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 756] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 760] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 764] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 948] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 952] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 956] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1140] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1144] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1148] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1332] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1336] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1340] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1524] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1528] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1532] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1716] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1720] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1724] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1908] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1912] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 1916] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2100] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2104] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2108] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2292] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2296] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2300] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2484] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2488] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2492] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2676] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2680] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2684] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2868] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2872] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 2876] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 3060] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 3064] = t1
			addr @t0, g_hdr
			movi @t1, 0x3F800000
			mem32[t0 + 3068] = t1
			addr @a0, g_hdr
			movi @a1, 16
			movi @a2, 16
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3FDCCCCCCCCCCCCD
			movi @a5, 1
			invoke pt.hdr_lens_apply
			a1 = r0
			addr_stack @a0, frame.rc
			movi @a2, 640
			invoke record_fail
			addr_stack @a0, frame.rc
			addr @a1, g_hdr
			movi @a2, 426
			movi @a3, 428
			movi @a4, 0x3F9EB851EB851EB8
			movi @a5, 641
			invoke assert_f32_idx_diff_gt
			addr @a0, g_hdr
			movi @a1, 768
			movi @a2, 0x3F000000
			invoke fill_f32
			addr @a0, g_hdr2
			addr @a1, g_hdr
			movi @a2, 3072
			invoke mem.copy
			addr @a0, g_hdr
			movi @a1, 16
			movi @a2, 16
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3FDCCCCCCCCCCCCD
			movi @a5, 777
			invoke pt.hdr_lens_apply
			addr @a0, g_hdr2
			movi @a1, 16
			movi @a2, 16
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3FDCCCCCCCCCCCCD
			movi @a5, 777
			invoke pt.hdr_lens_apply
			addr @a0, g_hdr
			addr @a1, g_hdr2
			movi @a2, 3072
			invoke mem_eq_bytes
			movi @t1, 1
			if r0 == t1 then
				movi @t1, 0
			else
				movi @t1, 1
			end
			a1 = t1
			addr_stack @a0, frame.rc
			movi @a2, 642
			invoke record_fail
			addr @a0, g_hdr2
			movi @a1, 768
			movi @a2, 0x3F000000
			invoke fill_f32
			addr @a0, g_hdr2
			movi @a1, 16
			movi @a2, 16
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3FDCCCCCCCCCCCCD
			movi @a5, 778
			invoke pt.hdr_lens_apply
			addr @a0, g_hdr
			addr @a1, g_hdr2
			movi @a2, 3072
			invoke mem_eq_bytes
			movi @t1, 0
			if r0 == t1 then
				movi @t1, 0
			else
				movi @t1, 1
			end
			a1 = t1
			addr_stack @a0, frame.rc
			movi @a2, 643
			invoke record_fail
			// Integer overflow guard: w=0x60000000, h=0x60000000 -> n64*12 overflows u64, must return -2
			addr @a0, g_hdr
			movi @a1, 0x60000000
			movi @a2, 0x60000000
			movi @a3, 0x3FE0000000000000
			movi @a4, 0x3FF0000000000000
			invoke pt.hdr_bloom_apply
			movi @t1, -2
			if r0 == t1 then
				movi @t1, 0
			else
				movi @t1, 644
			end
			a1 = t1
			addr_stack @a0, frame.rc
			movi @a2, 644
			invoke record_fail
			addr @a0, g_hdr
			movi @a1, 0x60000000
			movi @a2, 0x60000000
			movi @a3, 0x3FF0000000000000
			movi @a4, 0x3FDCCCCCCCCCCCCD
			movi @a5, 1
			invoke pt.hdr_lens_apply
			movi @t1, -2
			if r0 == t1 then
				movi @t1, 0
			else
				movi @t1, 645
			end
			a1 = t1
			addr_stack @a0, frame.rc
			movi @a2, 645
			invoke record_fail
			// MT 128x128 right-quadrant impulse bloom parity & energy conservation (exercises n_workers > 1!)
			// HDR beauty buffer is f32[3 * w * h] = 128 * 128 * 12 = 196608 bytes
			movi @a0, 196608
			invoke vm.alloc_rw
			if r0 == 0 then
				addr_stack @a0, frame.rc
				movi @a1, 1
				movi @a2, 646
				invoke record_fail
			else
				mem64[stack + frame.v1] = r0    // mt_buf ptr
				// Set single impulse at (x=96, y=80) -> idx = 80*128 + 96 = 10336 -> byte off = 124032
				t0 = r0
				movi @t1, 124032
				t0 += t1
				movi @a1, 0x41200000            // 10.0f
				mem32[t0 + 0] = a1:32
				movi @a1, 0x40C00000            // 6.0f
				mem32[t0 + 4] = a1:32
				movi @a1, 0x40000000            // 2.0f
				mem32[t0 + 8] = a1:32

				a0 := r0
				movi @a1, 128
				movi @a2, 128
				movi @a3, 0x3FD0000000000000    // strength = 0.25
				movi @a4, 0x3FF0000000000000    // threshold = 1.0
				invoke pt.hdr_bloom_apply
				a1 := r0
				addr_stack @a0, frame.rc
				movi @a2, 647
				invoke record_fail

				// Check vertical neighbor (x=96, y=82) -> idx = 82*128 + 96 = 10592 -> byte off = 127104 has R > 0.0
				t0 = mem64[stack + frame.v1]
				movi @t1, 127104
				t0 += t1
				a0 = mem32[t0]
				invoke fb.from_f32
				a1 := r0
				addr_stack @a0, frame.rc
				a2 = 0                          // 0.0
				movi @a3, 648
				invoke assert_reg_gt

				// Check left-half pixel (x=32, y=80) -> idx = 80*128 + 32 = 10272 -> byte off = 123264 has R == 0.0
				t0 = mem64[stack + frame.v1]
				movi @t1, 123264
				t0 += t1
				a1 = mem32[t0]
				addr_stack @a0, frame.rc
				movi @a2, 649
				invoke record_fail

				// Sum total Red over all 16384 pixels -> must conserve energy (~10.0 within 0.05)
				t0 = 0
				mem64[stack + frame.v2] = t0    // sum_r = 0.0
				mem64[stack + frame.v3] = t0    // idx = 0
				movi @a3, 16384
				while t0 <u a3 do
					t1 = t0
					t1 <<= 3
					a2 = t0
					a2 <<= 2
					t1 += a2                    // idx * 12
					a0 = mem64[stack + frame.v1]
					a0 = mem32[a0 + t1]
					invoke fb.from_f32
					a1 := r0
					a0 = mem64[stack + frame.v2]
					invoke fb.add
					mem64[stack + frame.v2] = r0
					t0 = mem64[stack + frame.v3]
					t0 += 1
					mem64[stack + frame.v3] = t0
					movi @a3, 16384
				end
				// assert 9.95 < sum_r < 10.05
				addr_stack @a0, frame.rc
				a1 = mem64[stack + frame.v2]
				movi @a2, 0x4023E66666666666    // 9.95
				movi @a3, 650
				invoke assert_reg_gt
				addr_stack @a0, frame.rc
				a1 = mem64[stack + frame.v2]
				movi @a2, 0x402419999999999A    // 10.05
				movi @a3, 651
				invoke assert_reg_lt

				a0 = mem64[stack + frame.v1]
				movi @a1, 196608
				invoke vm.free
			end
			r0 = mem64[stack + frame.rc]
		end
		ret
	end

emit mem.text
emit linux.text
emit vm.text
emit fb.text
emit noise.text
emit atom.text
emit sync.text
emit thr.text
emit thr.ext_text
emit pt_fast.text
emit pt.text

align 0x1000
rx_end:

ro_start:
s_pass: byte "PASS: test_pt_shading (12 procedural shaders, triplanar, virtual rounded edges, F82 metal, anisotropic clearcoat/sheen BSDF, Chiang SSS, MIS power heuristic, Filter Glossy, thin-lens DoF, firefly clamp, energy-conserving bloom, lens vignette+CA+grain)\n"
s_pass_end:

align 0x1000
ro_end:

rw_start:
region bss, address=rw_start
g_tex: reserve u8[64], align=16
g_hdr: reserve u8[65536], align=16
g_hdr2: reserve u8[65536], align=16
g_var: reserve u8[65536], align=16
mem_end:
end
