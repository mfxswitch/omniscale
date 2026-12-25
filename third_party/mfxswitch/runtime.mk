# SPDX-License-Identifier: MIT
MFX_ROOT := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))
MFX_MIN_MACOS ?= 26.0
MFX_RUNTIME_SDK := build/MFXSwitchRuntime
MFX_RUNTIME_HEADERS := $(MFX_ROOT)/src/runtime/MFXSwitchRuntime.h $(MFX_ROOT)/src/runtime/MFXSwitchProvider.h $(MFX_ROOT)/src/runtime/MFXSwitchPlugin.h $(MFX_ROOT)/src/runtime/MFXSwitchFrameGenerator.h $(MFX_ROOT)/src/runtime/MFXSwitchMarker.h
MFX_RUNTIME_FLAGS := -std=c++17 -O2 -Wall -Wextra -Werror -fvisibility=hidden -fvisibility-inlines-hidden \
    -mmacosx-version-min=$(MFX_MIN_MACOS) -arch arm64 -arch x86_64
MFX_RUNTIME_OBJECTS := $(addprefix $(MFX_RUNTIME_SDK)/obj/,Runtime.o Discovery.o Ownership.o Temporal.o Interpolation.o)
$(MFX_RUNTIME_SDK)/obj/Discovery.o: $(MFX_ROOT)/src/common/mfxswitch_registry.h
$(MFX_RUNTIME_SDK)/obj/Interpolation.o: $(MFX_ROOT)/hook/extra_presentation.h
$(MFX_RUNTIME_SDK)/obj/%.o: $(MFX_ROOT)/src/runtime/%.mm $(MFX_ROOT)/src/runtime/Attach.h $(MFX_ROOT)/src/runtime/RuntimeInternal.h $(MFX_RUNTIME_HEADERS) $(MFX_ROOT)/runtime.mk Makefile
	mkdir -p $(@D)
	$(CXX) $(MFX_RUNTIME_FLAGS) -fobjc-arc -c $< -o $@
$(MFX_RUNTIME_SDK)/obj/Runtime.o: $(MFX_ROOT)/src/runtime/Runtime.cpp $(MFX_ROOT)/src/runtime/ABI3Layout.h $(MFX_ROOT)/src/runtime/RuntimeInternal.h $(MFX_RUNTIME_HEADERS) $(MFX_ROOT)/runtime.mk Makefile
	mkdir -p $(@D)
	$(CXX) $(MFX_RUNTIME_FLAGS) -c $< -o $@
$(MFX_RUNTIME_SDK)/lib/libMFXSwitchRuntime.a: $(MFX_RUNTIME_OBJECTS)
	mkdir -p $(@D) $(MFX_RUNTIME_SDK)/include
	cp $(MFX_RUNTIME_HEADERS) $(MFX_RUNTIME_SDK)/include/
	xcrun libtool -static -o $@ $^

MFX_PROVIDER_RUNTIME := $(MFX_RUNTIME_SDK)/lib/libMFXSwitchProviderRuntime.a
$(MFX_RUNTIME_SDK)/obj/ProviderRuntime.o: $(MFX_ROOT)/src/runtime/Runtime.cpp $(MFX_ROOT)/src/runtime/ABI3Layout.h $(MFX_ROOT)/src/runtime/RuntimeInternal.h $(MFX_RUNTIME_HEADERS) $(MFX_ROOT)/runtime.mk Makefile
	mkdir -p $(@D)
	$(CXX) $(MFX_RUNTIME_FLAGS) -DMFXSWITCH_STANDALONE_PROVIDER=1 -c $< -o $@
$(MFX_PROVIDER_RUNTIME): $(addprefix $(MFX_RUNTIME_SDK)/obj/,ProviderStartup.o ProviderRuntime.o Ownership.o Temporal.o Interpolation.o)
	mkdir -p $(@D)
	xcrun libtool -static -o $@ $^

.PHONY: mfxswitch-runtime test-mfxswitch-runtime
mfxswitch-runtime: $(MFX_RUNTIME_SDK)/lib/libMFXSwitchRuntime.a $(MFX_PROVIDER_RUNTIME)
test-mfxswitch-runtime: mfxswitch-runtime test-mfxswitch-abi
	cd $(MFX_ROOT) && bash tests/runtime/test.sh "$(abspath $(MFX_RUNTIME_SDK))"

.PHONY: test-mfxswitch-abi
test-mfxswitch-abi:
	bash $(MFX_ROOT)/tests/runtime/layout.sh

.PHONY: test-mfxswitch-runtime-gpu
test-mfxswitch-runtime-gpu: mfxswitch-runtime
	$(CXX) $(MFX_RUNTIME_FLAGS) -fobjc-arc -I$(MFX_RUNTIME_SDK)/include $(MFX_ROOT)/tests/runtime/metal.mm \
	    $(MFX_RUNTIME_SDK)/lib/libMFXSwitchRuntime.a -framework Foundation -framework Metal -framework MetalFX -framework Security -o $(MFX_RUNTIME_SDK)/metal-test
	$(MFX_RUNTIME_SDK)/metal-test

MFX_LAUNCHER := build/MFXSwitchLauncher/lib/libMFXSwitchRuntime.dylib
$(MFX_LAUNCHER): $(MFX_ROOT)/src/runtime/Launcher.mm $(MFX_RUNTIME_SDK)/obj/Discovery.o $(MFX_RUNTIME_HEADERS) $(MFX_ROOT)/src/runtime/RuntimeInternal.h $(MFX_ROOT)/runtime.mk Makefile
	mkdir -p $(@D)
	$(CXX) $(MFX_RUNTIME_FLAGS) -fobjc-arc -dynamiclib \
	    $(filter %.o,$^) $(MFX_ROOT)/src/runtime/Launcher.mm -framework Foundation -framework Security \
	    -Wl,-dead_strip,-no_exported_symbols -install_name @rpath/$(@F) -o $@
	codesign --force --sign - --timestamp=none $@
	codesign --verify --strict --all-architectures $@

.PHONY: mfxswitch-launcher test-mfxswitch-launcher
mfxswitch-launcher: $(MFX_LAUNCHER)
test-mfxswitch-launcher: mfxswitch-launcher mfxswitch-runtime
	cd $(MFX_ROOT) && bash tests/runtime/injection.sh "$(abspath $(MFX_LAUNCHER))" "$(abspath $(MFX_RUNTIME_SDK))"
