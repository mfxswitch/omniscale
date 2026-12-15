# SPDX-License-Identifier: MIT
SDK ?= $(if $(wildcard include/MFXSwitchProvider.h),.,../../build/MFXSwitchRuntime)
FLAGS = -fobjc-arc -O2 -Wall -Wextra -Werror -mmacosx-version-min=26.0 -I"$(SDK)/include"
FRAMEWORKS = -framework Foundation -framework Metal -framework MetalFX
LIB = build/Provider/lib/libMFXSwitchProvider.dylib
HEADERS = $(SDK)/include/MFXSwitchRuntime.h $(SDK)/include/MFXSwitchProvider.h

.PHONY: all test
all: $(LIB) build/Provider/manifest.json

$(LIB): Provider.m $(HEADERS) Makefile
	mkdir -p $(@D)
	xcrun clang $(FLAGS) -arch arm64 -arch x86_64 -dynamiclib -fvisibility=hidden \
	    -Wl,-exported_symbol,_mfxswitch_get_provider -install_name @rpath/$(@F) \
	    $< $(FRAMEWORKS) -framework MetalPerformanceShaders -o $@
	codesign --force --sign - --timestamp=none $@
	codesign --verify --strict --all-architectures $@

build/Provider/manifest.json: manifest.json
	mkdir -p $(@D)
	cp $< $@

build/check: Check.m $(HEADERS) $(SDK)/lib/libMFXSwitchRuntime.a Makefile
	mkdir -p $(@D)
	xcrun clang $(FLAGS) $< "$(SDK)/lib/libMFXSwitchRuntime.a" -lc++ $(FRAMEWORKS) -framework Security -o $@

test: all build/check
	./build/check "$(CURDIR)/build/Provider"
