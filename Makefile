# OmniScale
CXX      := clang++
FSR4_MIN_MACOS ?= 26.0
SRC_INC  := -I src -I src/common -I src/live -I src/fsr41x -I src/anr
CXXFLAGS := -std=c++17 -O2 -Wall -mmacosx-version-min=$(FSR4_MIN_MACOS) $(SRC_INC)
FRAMEWORKS := -framework Metal -framework Foundation

# Build the pinned runtime in the same output tree as the provider.
.DEFAULT_GOAL := all
MFX_MIN_MACOS := $(FSR4_MIN_MACOS)
include third_party/mfxswitch/runtime.mk

.PHONY: all installer test test-installer test-anr-input test-anr-live test-anr-ui test-anr-motion test-anr-startup
all: installer

define compile_cpp
$(1): $(2) $(3) Makefile
	mkdir -p $$(@D)
	$$(CXX) $$(CXXFLAGS) $(4) $$< -o $$@
endef

$(eval $(call compile_cpp,build/tests/backend_policy_test,tests/core/backend_policy_test.cpp))
$(eval $(call compile_cpp,build/tests/input_contract_test,tests/core/input_contract_test.cpp))
$(eval $(call compile_cpp,build/tests/fsr411_math_test,tests/fsr411/fsr411_math_test.cpp))
$(eval $(call compile_cpp,build/tests/fsr411_scratch_layout_test,tests/fsr411/fsr411_scratch_layout_test.cpp,src/fsr41x/fsr411_scratch_layout.h,-Wextra -Werror))
$(eval $(call compile_cpp,build/tests/fsr412_neural_tile_test,tests/fsr412/fsr412_neural_tile_test.cpp,src/fsr41x/fsr412_neural_tile.h src/fsr41x/fsr411_model.h,-Wextra -Werror))
$(eval $(call compile_cpp,build/tests/fsr41x_reduced_grid_test,tests/fsr412/fsr41x_reduced_grid_test.cpp,src/fsr41x/fsr41x_reduced_grid.h,-Wextra -Werror))
$(eval $(call compile_cpp,build/tests/fsr411_mpp_policy_test,tests/fsr411/fsr411_mpp_policy_test.cpp,src/fsr41x/fsr411_mpp_policy.h src/fsr41x/fsr411_model.h,-Wextra -Werror))
$(eval $(call compile_cpp,build/tests/anr_input_test,tests/anr/anr_input_test.cpp,src/anr/anr_live.h,-Wextra -Werror))

build/tests/fsr411_cache_fallback_test: tests/fsr411/fsr411_cache_fallback_test.mm $(wildcard src/fsr41x/*.h src/fsr41x/*.inc src/common/*.h $(MFX_ROOT)/src/common/*.h) Makefile
	mkdir -p $(@D)
	$(CXX) $(CXXFLAGS) -fobjc-arc $< $(FRAMEWORKS) -o $@

.PHONY: test-fsr412-new-look
test-fsr412-new-look:
	mkdir -p build/tests
	$(CXX) $(CXXFLAGS) -fobjc-arc tests/fsr412/fsr412_new_look_gpu.mm $(FRAMEWORKS) -o build/tests/fsr412_new_look_gpu
	FSR412_NEW_LOOK_GPU_TEST=1 python3 -m unittest tests.fsr412.test_fsr412_new_look

CORE_TESTS := build/tests/fsr411_cache_fallback_test \
    build/tests/backend_policy_test \
    build/tests/input_contract_test \
    build/tests/fsr411_math_test \
    build/tests/fsr411_scratch_layout_test \
    build/tests/fsr412_neural_tile_test \
    build/tests/fsr41x_reduced_grid_test \
    build/tests/fsr411_mpp_policy_test

test: test-upscaler-plugins test-mfxswitch-runtime test-installer test-anr-input $(CORE_TESTS)
	@set -e; for test in $(CORE_TESTS); do "$$test"; done
	python3 -m unittest discover -s tests -t . -p 'test_*.py'

test-anr-input: build/tests/anr_input_test
	$<

build/anr_helpers_ui_v2.metallib: src/anr/anr_helpers.metal
	mkdir -p build
	xcrun metal -std=metal3.0 -O2 -c $< -o build/anr_helpers_ui_v2.air
	xcrun metallib build/anr_helpers_ui_v2.air -o $@

build/anr_tools/anr_replay: tools/anr/replay.mm src/anr/anr_runtime.mm src/anr/anr_runtime.h
	mkdir -p build/anr_tools
	$(CXX) $(CXXFLAGS) -Wextra -Werror -fobjc-arc tools/anr/replay.mm src/anr/anr_runtime.mm $(FRAMEWORKS) -o $@

build/anr_tools/anr_live_test: tests/anr/anr_live_test.mm src/common/fsr4_fg_settings.h src/anr/anr_live.h src/anr/anr_live.mm src/anr/anr_runtime.h src/anr/anr_runtime.mm hook/anr_frame.h $(MFX_ROOT)/hook/extra_presentation.h hook/anr_metalfx.mm build/anr_helpers_ui_v2.metallib
	mkdir -p build/anr_tools
	$(CXX) $(CXXFLAGS) -Wextra -Werror -Wno-unused-parameter -fobjc-arc tests/anr/anr_live_test.mm src/anr/anr_live.mm src/anr/anr_runtime.mm hook/anr_metalfx.mm $(FRAMEWORKS) -framework MetalFX -framework QuartzCore -o $@

build/anr_tools/anr_motion_test: tests/anr/anr_motion_test.mm src/common/fsr4_fg_settings.h src/anr/anr_live.h src/anr/anr_live.mm src/anr/anr_runtime.h src/anr/anr_runtime.mm hook/anr_frame.h $(MFX_ROOT)/hook/extra_presentation.h hook/anr_metalfx.mm build/anr_helpers_ui_v2.metallib
	mkdir -p build/anr_tools
	$(CXX) $(CXXFLAGS) -Wextra -Werror -fobjc-arc tests/anr/anr_motion_test.mm src/anr/anr_live.mm src/anr/anr_runtime.mm hook/anr_metalfx.mm $(FRAMEWORKS) -framework MetalFX -o $@

build/anr_tools/anr_ui_test: tests/anr/anr_ui_test.mm src/anr/anr_live.h build/anr_helpers_ui_v2.metallib
	mkdir -p build/anr_tools
	$(CXX) $(CXXFLAGS) -Wextra -Werror -fobjc-arc $< $(FRAMEWORKS) -o $@

test-anr-motion: build/anr_tools/anr_motion_test
	ANR_TEST_RENDER_ONLY=1 $< "$(CURDIR)" "$(ANR_RUNTIME)" classic
	ANR_TEST_RENDER_ONLY=1 $< "$(CURDIR)" "$(ANR_RUNTIME)" metal4
	$< "$(CURDIR)" "$(ANR_RUNTIME)" classic
	$< "$(CURDIR)" "$(ANR_RUNTIME)" metal4

test-anr-ui: build/anr_tools/anr_ui_test
	$< "$(CURDIR)" classic
	$< "$(CURDIR)" metal4

test-anr-live: build/anr_tools/anr_live_test
	$< "$(CURDIR)" "$(ANR_RUNTIME)" classic
	$< "$(CURDIR)" "$(ANR_RUNTIME)" metal4
	ANR_TEST_HDR=1 $< "$(CURDIR)" "$(ANR_RUNTIME)" classic
	ANR_TEST_HDR=1 $< "$(CURDIR)" "$(ANR_RUNTIME)" metal4
	ANR_TEST_RENDER_ONLY=1 $< "$(CURDIR)" "$(ANR_RUNTIME)" classic
	ANR_TEST_RENDER_ONLY=1 $< "$(CURDIR)" "$(ANR_RUNTIME)" metal4

test-anr-startup:
	python3 -m unittest discover -s tests/anr -p test_anr_startup.py
# Installer app (tools/installer): SwiftUI launcher with the shared Swift bottle installer.
# Swift 6.4 can omit Observation macros from its default search paths.
INSTALLER_MACROS := $(shell p="$$(xcode-select -p)/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"; if test -d "$$p"; then printf '%s' "-plugin-path \"$$p\""; fi)
INSTALLER_CORE := $(filter-out %/App.swift %/ContentView.swift %/UpscalerPluginView.swift %/WeightManager.swift %/BenchmarkView.swift %/NotProtonView.swift %/FrameGeneration.swift %/FrameGeneratorView.swift,$(wildcard tools/installer/Sources/*.swift))
INSTALLER_VERSION ?= v5.4

.PHONY: release
release:
	python3 tools/installer/release.py "$(INSTALLER_VERSION)"

installer:
	python3 tools/installer/build_app.py $(INSTALLER_VERSION) --pkg

test-installer:
	bash tests/installer/registry_setup.sh
	python3 tests/installer/test_provider_id.py
	python3 tools/installer/build_sparkle.py
	xcrun swiftc -F build/tests/Frameworks -Xlinker -rpath -Xlinker @executable_path/Frameworks -swift-version 6 $(INSTALLER_MACROS) -target arm64-apple-macos$(FSR4_MIN_MACOS) $(INSTALLER_CORE) tests/installer/main.swift -o build/tests/installer_test
	build/tests/installer_test
	xcrun swiftc -swift-version 6 tools/installer/Sources/AppInstallation.swift tests/installer/AppInstallationTest.swift -o build/tests/app_installation_test
	build/tests/app_installation_test
	python3 tests/installer/check_strings.py

# OmniScale provider with standalone MetalFX support.
MFX_PROVIDER := build/MFXSwitchProvider$(if $(filter 1,$(OMNISCALE_LOCAL)),Local)
MFX_PROVIDER_SOURCES := src/provider/FSR4Provider.cpp src/provider/InputCapture.mm src/provider/FSR4Temporal.m \
    src/provider/FSR4Plugins.mm src/provider/PluginCatalog.mm \
    src/provider/FSR4Interpolation.mm
MFX_PROVIDER_FLAGS := $(if $(filter 1,$(OMNISCALE_LOCAL)),-DOMNISCALE_LOCAL) -O2 -fvisibility=hidden -DFSR4_MFXSWITCH_PROVIDER=1 $(SRC_INC) \
    -mmacosx-version-min=$(FSR4_MIN_MACOS) -arch arm64 -arch x86_64
MFX_PROVIDER_LIB := $(MFX_PROVIDER)/libMFXSwitchProvider.dylib

$(MFX_PROVIDER_LIB): src/provider/FrameGeneratorPlugin.h src/provider/ANRPluginPrivate.h src/provider/PluginCatalog.h src/provider/FSR4Plugins.h \
    $(MFX_ROOT)/src/common/mfxswitch_weights.h $(MFX_ROOT)/src/common/bip39_english.inc $(MFX_ROOT)/src/common/mfxswitch_registry.h \
    $(MFX_PROVIDER_RUNTIME) $(MFX_ROOT)/src/runtime/ABI3Layout.h $(MFX_PROVIDER_SOURCES) $(MFX_RUNTIME_HEADERS) \
    hook/fsr4_temporal_input.h hook/fsr4_temporal_bridge.h hook/fsr4_temporal.h hook/fsr4_variants.h \
    hook/fsr4_activity.h hook/fsr4_fg_metal4.h hook/fsr4_channels.h src/common/fsr4_fg_settings.h Makefile
	mkdir -p $(@D)
	clang $(MFX_PROVIDER_FLAGS) -fobjc-arc -c src/provider/FSR4Temporal.m -o $(@D)/temporal.o
	$(CXX) $(MFX_PROVIDER_FLAGS) -std=c++17 -fvisibility-inlines-hidden -fobjc-arc -dynamiclib \
	    $(filter-out %.m,$(MFX_PROVIDER_SOURCES)) $(@D)/temporal.o -Wl,-force_load,$(MFX_PROVIDER_RUNTIME) $(FRAMEWORKS) -framework MetalFX -framework Security \
	    -install_name @rpath/$(@F) -Wl,-exported_symbol,_mfxswitch_get_provider -Wl,-exported_symbol,_mfxswitch_start_provider_v1 -o $@
	codesign --force --sign - --timestamp=none $@
	codesign --verify --strict --all-architectures $@

# ANR without its model. The manager assembles the plugin from the user's import.
ANR_PLUGIN := build/ANRPlugin
$(ANR_PLUGIN)/Contents/MacOS/Generator: src/anr/anr_plugin.mm src/anr/anr_live.mm src/anr/anr_runtime.mm src/anr/anr_live.h \
    src/anr/anr_runtime.h src/anr/anr_plugin.json src/anr/anr_helpers.metal src/provider/ANRPluginPrivate.h \
    hook/anr_frame.h src/common/fsr4_fg_settings.h $(MFX_RUNTIME_HEADERS) Makefile
	rm -rf $(ANR_PLUGIN)
	mkdir -p $(@D) $(ANR_PLUGIN)/Contents/Resources
	cp src/anr/anr_plugin.json $(ANR_PLUGIN)/Contents/Resources/manifest.json
	cp src/anr/anr_helpers.metal $(ANR_PLUGIN)/Contents/Resources/
	$(CXX) $(MFX_PROVIDER_FLAGS) -std=c++17 -fvisibility-inlines-hidden -fobjc-arc -dynamiclib \
	    $(filter %.mm,$^) $(FRAMEWORKS) -framework MetalFX -install_name @rpath/ANR -Wl,-exported_symbol,_mfxswitch_get_frame_generator \
	    -Wl,-exported_symbol,_omniscale_anr_select -o $@
	codesign --force --sign - --timestamp=none $@
	codesign --verify --strict --all-architectures $@

.PHONY: mfxswitch-provider anr-plugin
anr-plugin: $(ANR_PLUGIN)/Contents/MacOS/Generator
mfxswitch-provider: $(MFX_PROVIDER_LIB)

.PHONY: mfxswitch-bundled
mfxswitch-bundled:
	python3 tools/native/build_bundled.py build/MFXSwitchBundled

# Optional MFX_RUNTIME points at a prepared NativeRuntime for the Runtime Bundled SDK.
.PHONY: mfxswitch-sdks test-mfxswitch-sdks
mfxswitch-sdks: mfxswitch-runtime mfxswitch-launcher
	python3 tools/native/build_sdks.py $(if $(MFX_RUNTIME),--runtime "$(MFX_RUNTIME)")

test-mfxswitch-sdks: mfxswitch-sdks
	bash tests/runtime/sdks.sh $(if $(MFX_RUNTIME),--bundled)

.PHONY: test-upscaler-plugins test-upscaler-plugins-gpu
test-upscaler-plugins:
	python3 tests/plugins/test.py

PLUGIN_TEST_APP ?= dist/local/OmniScale Local.app
test-upscaler-plugins-gpu:
	bash tests/plugins/gpu.sh "$(PLUGIN_TEST_APP)"

.PHONY: test-input-capture
test-input-capture:
	mkdir -p build/tests
	$(CXX) $(CXXFLAGS) -fobjc-arc tests/plugins/InputCapture.mm $(FRAMEWORKS) -framework MetalFX -o build/tests/input-capture
	build/tests/input-capture
	python3 tools/bench/capture.py build/tests/sample.omnicapture

.PHONY: test-activity-timing
test-activity-timing:
	mkdir -p build/tests
	clang -fobjc-arc tests/installer/mfxswitch/timing.m $(FRAMEWORKS) -o build/tests/timing
	build/tests/timing </dev/null
	clang -fobjc-arc tests/installer/mfxswitch/timing_gpu.m $(FRAMEWORKS) -o build/tests/timing_gpu
	build/tests/timing_gpu

.PHONY: test-frame-generator
# Accept a build from before frame generators had their own extension.
FG_PLUGIN ?= $(firstword $(wildcard ../fsr3-fg-mfxplugin/build/FSR31.mfxframegen ../fsr3-fg-mfxplugin/build/FSR31.mfxplugin))
test-frame-generator: mfxswitch-provider
	bash tests/provider/switching.sh
	bash tests/provider/frame_generator.sh "$(FG_PLUGIN)"
