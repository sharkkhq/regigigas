// lib/kstd/json_ext.asm — Local Layer 1 Polyfill: Dual-Arch JSON Float Serialization
// Bridges verified gap in kyogre/std/json.asm:
//   - Neither sysv_x64 nor aapcs64 has json_w_f64_bits / json_w_f32_bits on JsonWriter.
// Emits finite IEEE-754 f64/f32 bit-patterns via std/fmt_float.asm, and RFC 8259 `null`
// for NaN/Inf (JSON forbids non-finite numbers). Zero FP registers required.
// Dependencies: std/json.asm, std/fmt_float.asm
// Regions: rodata, text (0 bytes emitted on import; dual-arch sysv_x64 & aapcs64)

import "std/json.asm" as js
import "std/fmt_float.asm" as ff

if_arch x86
    bits 64
end

// ---- Contracts ----

// json_w_f64_bits(jw: *JsonWriter, bits: u64, prec: u32) -> ret0=1 ok / 0 overflow
contract json_w_f64_bits
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 288
    stack_net 0
end

// json_w_f32_bits(jw: *JsonWriter, bits: u32, prec: u32) -> ret0=1 ok / 0 overflow
contract json_w_f32_bits
    inputs    abi.arg0, abi.arg1, abi.arg2
    outputs   abi.ret0
    clobbers  abi.volatile_gp, flags
    stack_max 288
    stack_net 0
end

// ---- Read-Only Data ----
region rodata
_jext_s_null: byte "null"
end

// ---- Code Region ----
region text
align 4

// json_w_f64_bits(arg0=JsonWriter*, arg1=f64_bits, arg2=prec) -> ret0=1 ok / 0 fail
json_w_f64_bits:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let res @ abi.ret0, ok @ abi.ret1
        let tmp @ abi.t0, exp @ abi.t1

        // Fast fail if sticky err already set
        tmp:32 = mem32[a0 + js.JsonWriter.err]
        if tmp:32 ~= 0 then
            res = 0
            ret
        end

        frame save abi.lr, abi.s0, locals(tmpbuf: u8[40]), align 16
            let sw @ abi.s0
            sw = a0

            // Check IEEE-754 f64 exponent == 0x7ff (NaN or Inf -> emit JSON "null")
            exp = a1
            exp >>= 52
            exp &= 0x7ff
            if exp == 0x7ff then
                a0 = sw
                addr.near @a1, _jext_s_null
                a2 = 4
                invoke js.json_w_raw
            else
                // fmt_f64_bits(a0=bits, a1=tmpbuf, a2=40, a3=prec)
                a3 = a2
                a0 = a1
                addr_stack @a1, frame.tmpbuf
                a2 = 40
                invoke ff.fmt_f64_bits
                if ok == 0 then
                    tmp:32 = 1
                    mem32[sw + js.JsonWriter.err] = tmp:32
                    res = 0
                else
                    // json_w_raw(a0=sw, a1=tmpbuf, a2=written)
                    a2 = res
                    a0 = sw
                    addr_stack @a1, frame.tmpbuf
                    invoke js.json_w_raw
                end
            end
        end
        ret
    end

// json_w_f32_bits(arg0=JsonWriter*, arg1=f32_bits, arg2=prec) -> ret0=1 ok / 0 fail
json_w_f32_bits:
    do
        let a0 @ abi.arg0, a1 @ abi.arg1, a2 @ abi.arg2, a3 @ abi.arg3
        let res @ abi.ret0, ok @ abi.ret1
        let tmp @ abi.t0, exp @ abi.t1

        tmp:32 = mem32[a0 + js.JsonWriter.err]
        if tmp:32 ~= 0 then
            res = 0
            ret
        end

        frame save abi.lr, abi.s0, locals(tmpbuf: u8[40]), align 16
            let sw @ abi.s0
            sw = a0

            // Check IEEE-754 f32 exponent == 0xff (NaN or Inf -> emit JSON "null")
            exp:32 = a1:32
            exp:32 >>= 23
            exp:32 &= 0xff
            if exp:32 == 0xff then
                a0 = sw
                addr.near @a1, _jext_s_null
                a2 = 4
                invoke js.json_w_raw
            else
                a3 = a2
                a0:32 = a1:32
                addr_stack @a1, frame.tmpbuf
                a2 = 40
                invoke ff.fmt_f32_bits
                if ok == 0 then
                    tmp:32 = 1
                    mem32[sw + js.JsonWriter.err] = tmp:32
                    res = 0
                else
                    a2 = res
                    a0 = sw
                    addr_stack @a1, frame.tmpbuf
                    invoke js.json_w_raw
                end
            end
        end
        ret
    end

end
