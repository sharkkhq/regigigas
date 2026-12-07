KYOGRE ?= /home/sky/Projects/kyogre/kyogre
HOST_ARCH := $(shell uname -m)
ifeq ($(HOST_ARCH),aarch64)
TARGET ?= aapcs64
else
TARGET ?= sysv_x64
endif

CHECK_TARGETS ?= sysv_x64,aapcs64
# Temporary hide for upstream sharkkhq/kyogre#60 (std/json.asm:5077,5142 aapcs64 alias-clobber)
JSON_CHECK_HIDE ?= -H alias-clobber

.PHONY: all check test test-foundation test-mcp clean

all: regigigas

regigigas: src/main.asm src/l0_abi/core.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . src/main.asm -o $@
	chmod +x $@
	readelf -lW $@ | grep -q 'GNU_STACK.*RW '
	! readelf -lW $@ | grep -q 'RWE'
	! readelf -lW $@ | grep -q 'INTERP'

check:
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts -I . src/main.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts $(JSON_CHECK_HIDE) -I . tests/test_foundation.asm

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

test-mcp: regigigas
	./regigigas --version
	./regigigas spec
	printf '{"jsonrpc":"2.0","id":0,"method":"tools/list"}\n' | ./regigigas mcp | python3 -c 'import sys,json; raw=sys.stdin.read(); obj=json.loads(raw); assert len(raw)==1952, f"len={len(raw)}"; assert len(obj["result"]["tools"])==4; print("MCP tools/list OK:", len(raw), "bytes, 4 tools")'

test: test-foundation test-mcp

clean:
	rm -rf regigigas tests/bin build *.lst *.map *.dfg *.d
