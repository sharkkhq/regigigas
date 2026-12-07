KYOGRE ?= /home/sky/Projects/kyogre/kyogre
HOST_ARCH := $(shell uname -m)
ifeq ($(HOST_ARCH),aarch64)
TARGET ?= aapcs64
else
TARGET ?= sysv_x64
endif

CHECK_TARGETS ?= sysv_x64,aapcs64
# Temporary hides for upstream sharkkhq/kyogre#60 (std/json.asm) & #61 (portable abi.ret0<->abi.arg0)
PORTABLE_HIDE ?= -H redundant-move
JSON_CHECK_HIDE ?= -H alias-clobber -H redundant-move

.PHONY: all check test test-foundation test-f64 test-store test-mesh test-studio test-export test-eval test-mcp clean

all: regigigas

regigigas: src/main.asm src/l0_abi/core.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . src/main.asm -o $@
	chmod +x $@
	readelf -lW $@ | grep -q 'GNU_STACK.*RW '
	! readelf -lW $@ | grep -q 'RWE'
	! readelf -lW $@ | grep -q 'INTERP'

check:
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . src/main.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(JSON_CHECK_HIDE) -I . tests/test_foundation.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_f64_ops.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_store.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_edit_mesh.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(JSON_CHECK_HIDE) -I . tests/test_studio.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(JSON_CHECK_HIDE) -I . tests/test_export.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_eval.asm

tests/bin:
	mkdir -p tests/bin

test-foundation: tests/test_foundation.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(JSON_CHECK_HIDE) -I . tests/test_foundation.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_foundation.asm -o tests/bin/test_foundation
	chmod +x tests/bin/test_foundation
	readelf -lW tests/bin/test_foundation | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_foundation | grep -q 'RWE'
	! readelf -lW tests/bin/test_foundation | grep -q 'INTERP'
	./tests/bin/test_foundation

test-f64: tests/test_f64_ops.asm src/l2_core/f64_ops.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_f64_ops.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_f64_ops.asm -o tests/bin/test_f64_ops
	chmod +x tests/bin/test_f64_ops
	readelf -lW tests/bin/test_f64_ops | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_f64_ops | grep -q 'RWE'
	! readelf -lW tests/bin/test_f64_ops | grep -q 'INTERP'
	./tests/bin/test_f64_ops

test-store: tests/test_store.asm src/l2_core/store.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_store.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_store.asm -o tests/bin/test_store
	chmod +x tests/bin/test_store
	readelf -lW tests/bin/test_store | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_store | grep -q 'RWE'
	! readelf -lW tests/bin/test_store | grep -q 'INTERP'
	./tests/bin/test_store

test-mesh: tests/test_edit_mesh.asm src/l2_core/edit_mesh.asm src/l2_core/f64_ops.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_edit_mesh.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_edit_mesh.asm -o tests/bin/test_edit_mesh
	chmod +x tests/bin/test_edit_mesh
	readelf -lW tests/bin/test_edit_mesh | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_edit_mesh | grep -q 'RWE'
	! readelf -lW tests/bin/test_edit_mesh | grep -q 'INTERP'
	./tests/bin/test_edit_mesh

test-studio: tests/test_studio.asm src/l4_render/studio.asm src/l2_core/edit_mesh.asm src/l2_core/f64_ops.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(JSON_CHECK_HIDE) -I . tests/test_studio.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_studio.asm -o tests/bin/test_studio
	chmod +x tests/bin/test_studio
	readelf -lW tests/bin/test_studio | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_studio | grep -q 'RWE'
	! readelf -lW tests/bin/test_studio | grep -q 'INTERP'
	./tests/bin/test_studio

test-export: tests/test_export.asm src/l6_io/export.asm src/l2_core/edit_mesh.asm src/l2_core/f64_ops.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(JSON_CHECK_HIDE) -I . tests/test_export.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_export.asm -o tests/bin/test_export
	chmod +x tests/bin/test_export
	readelf -lW tests/bin/test_export | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_export | grep -q 'RWE'
	! readelf -lW tests/bin/test_export | grep -q 'INTERP'
	./tests/bin/test_export

test-eval: tests/test_eval.asm src/l5_lang/eval.asm src/l2_core/store.asm src/l2_core/edit_mesh.asm src/l2_core/f64_ops.asm src/l0_abi/core.asm | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(PORTABLE_HIDE) -I . tests/test_eval.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_eval.asm -o tests/bin/test_eval
	chmod +x tests/bin/test_eval
	readelf -lW tests/bin/test_eval | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_eval | grep -q 'RWE'
	! readelf -lW tests/bin/test_eval | grep -q 'INTERP'
	./tests/bin/test_eval

test-mcp: regigigas
	./regigigas --version
	./regigigas spec
	printf '{"jsonrpc":"2.0","id":0,"method":"tools/list"}\n' | ./regigigas mcp | python3 -c 'import sys,json; raw=sys.stdin.read(); obj=json.loads(raw); assert len(raw)==1952, f"len={len(raw)}"; assert len(obj["result"]["tools"])==4; print("MCP tools/list OK:", len(raw), "bytes, 4 tools")'

test: test-foundation test-f64 test-store test-mesh test-studio test-export test-eval test-mcp

clean:
	rm -rf regigigas tests/bin build *.lst *.map *.dfg *.d
