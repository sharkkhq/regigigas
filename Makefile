KYOGRE ?= /home/sky/Projects/kyogre/kyogre
HOST_ARCH := $(shell uname -m)
ifeq ($(HOST_ARCH),aarch64)
TARGET ?= aapcs64
else
TARGET ?= sysv_x64
endif

CHECK_TARGETS ?= sysv_x64,aapcs64

.PHONY: all check test test-kstd test-mcp clean

all: regigigas

regigigas: src/main.asm src/l0_abi/core.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . src/main.asm -o $@
	chmod +x $@
	readelf -lW $@ | grep -q 'GNU_STACK.*RW '
	! readelf -lW $@ | grep -q 'RWE'

check:
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts -I . src/main.asm
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts -I . tests/test_kstd_smoke.asm

tests/bin:
	mkdir -p tests/bin

test-kstd: tests/test_kstd_smoke.asm src/l0_abi/core.asm $(wildcard lib/kstd/*.asm) | tests/bin
	$(KYOGRE) check --target $(CHECK_TARGETS) --contracts -I . tests/test_kstd_smoke.asm
	$(KYOGRE) build --target $(TARGET) --prune -I . tests/test_kstd_smoke.asm -o tests/bin/test_kstd_smoke
	chmod +x tests/bin/test_kstd_smoke
	readelf -lW tests/bin/test_kstd_smoke | grep -q 'GNU_STACK.*RW '
	! readelf -lW tests/bin/test_kstd_smoke | grep -q 'RWE'
	./tests/bin/test_kstd_smoke

test-mcp: regigigas
	./regigigas --version
	./regigigas spec
	printf '{"jsonrpc":"2.0","id":0,"method":"tools/list"}\n' | ./regigigas mcp | grep -q '"tools":\['

test: test-kstd test-mcp

clean:
	rm -rf regigigas tests/bin build *.lst *.map *.dfg *.d
