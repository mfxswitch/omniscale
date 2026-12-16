# SPDX-License-Identifier: MIT
# Compile test-only discovery with a fixed absolute path. HOME no longer
# isolates a machine-wide registry. No environment override ships in the SDK.
isolated_registry() {
    local runtime
    runtime="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../src/runtime" && pwd -P)"
    local flags=(-std=c++17 -O2 -fobjc-arc -fvisibility=hidden "-DMFXSWITCH_TEST_REGISTRY=\"$1\"")
    clang++ "${flags[@]}" -c "$runtime/Discovery.mm" -o "$2/discovery.o"
    clang++ "${flags[@]}" -dynamiclib "$2/discovery.o" "$runtime/Launcher.mm" \
        -framework Foundation -framework Security -Wl,-dead_strip,-no_exported_symbols \
        -install_name @rpath/libMFXSwitchRuntime.dylib -o "$2/libMFXSwitchRuntime.dylib"
}
