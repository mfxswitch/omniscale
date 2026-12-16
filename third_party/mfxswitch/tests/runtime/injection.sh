#!/bin/bash
set -eu
runtime=$1
sdk=$2
headers="$sdk/include"
archive="$sdk/lib/libMFXSwitchRuntime.a"
if [[ -d "$sdk/MFXSwitchRuntime.framework" ]]; then
    headers="$sdk/MFXSwitchRuntime.framework/Headers"
    archive="$sdk/MFXSwitchRuntime.framework/MFXSwitchRuntime"
fi
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
home=$(cd "$scratch" && pwd -P)
registry="$home/Library/Application Support/MFXSwitch"
source tests/runtime/isolated.sh
isolated_registry "$registry" "$home"
dir="$registry/providers/org.test.inject"
mkdir -p "$dir/lib" "$home/a" "$home/b"
echo '{"schemaVersion":2,"id":"org.test.inject","name":"Test","overrides":["temporal-upscaling"]}' > "$dir/manifest.json"
ln -s providers/org.test.inject "$registry/default"
provider="$dir/lib/libMFXSwitchProvider.dylib"
clang -I"$headers" -dynamiclib tests/runtime/provider.m -framework Foundation -framework MetalFX -framework Metal \
    -Wl,-force_load,"${MFX_PROVIDER_RUNTIME:-$sdk/lib/libMFXSwitchProviderRuntime.a}" -lc++ -o "$provider"
if otool -L "$runtime" | grep -q 'MetalFX.framework'; then
    echo "The modeless loader still links MetalFX" >&2
    exit 1
fi
flags=(-std=c++17 -fobjc-arc -Wl,-dead_strip -I"$headers" -framework Foundation -framework MetalFX -framework Metal)
clang++ "${flags[@]}" tests/runtime/injection.mm -o "$home/game"
clang++ "${flags[@]}" -DSTATIC_GAME tests/runtime/injection.mm "$home/discovery.o" "$archive" -framework Security -o "$home/static"
if nm "$home/static" | grep -q 'mfxruntime.*installHooks'; then
    echo "Modeless static game linked MetalFX hook code" >&2
    exit 1
fi
a="$home/a/libMFXSwitchRuntime.dylib"
b="$home/b/libMFXSwitchRuntime.dylib"
opt="$home/a/libMFXSwitchRuntimeOptIn.dylib"
# Keep verifying the distributed binary above. Exercise discovery against
# the same sources with the isolated registry for all injected copies.
runtime="$home/libMFXSwitchRuntime.dylib"
cp "$runtime" "$a"
cp "$runtime" "$b"
cp "$runtime" "$opt"
run() {
    env -i HOME="$home" CFFIXED_USER_HOME="$home" DYLD_INSERT_LIBRARIES="$1" MFX_TEST_PROVIDER="$provider" \
        ${enabled+MFXSWITCH_ENABLED="$enabled"} "$home/$2" "${@:3}"
}
unset enabled
engine="$home/Game.debug.dylib"
clang++ "${flags[@]}" -dynamiclib tests/runtime/engine.mm "$home/discovery.o" "$archive" -framework Security -o "$engine"
clang++ "${flags[@]}" tests/runtime/injection.mm -Wl,-needed_library,"$engine" -o "$home/debug"
run "$a:$b" debug "$a" "$engine" engine-startup
run "$a" game "$a" "$engine" engine-late 2>"$home/conflict.log"
grep -q 'another runtime already initialized' "$home/conflict.log"
echo "Startup image precedence and late static runtime rejection passed"
run "$a:$b" game "$a" "$b"
run "$b:$a" game "$b" "$a"
run "$a" game "$a" "$b"
run "$a:$b" static "$a" "$b"
run "$b:$a" static "$b" "$a"
echo "Launcher precedence passed in both orders, late loading and static game"
previous="$home/a/libMFXSwitchHostOptIn.dylib"
cp "$runtime" "$previous"
run "$previous:$b" game "$b" "$previous"
run "$opt" game "$opt" "$b" inactive
run "$opt:$b" game "$b" "$opt"
run "$b:$opt" game "$b" "$opt"
run "$opt" game "$b" "$opt" late
enabled=invalid run "$opt" game "$opt" "$b" inactive
enabled=0 run "$a:$opt" game "$a" "$opt" inactive
enabled=0 run "$a" static "$a" "$opt"
enabled=1 run "$opt:$b" game "$opt" "$b"
enabled=1 run "$b:$opt" game "$b" "$opt"
enabled=1 run "$opt" static "$opt" "$b"
enabled=1 run "" game "$opt" "$b" late
echo "Opt-in activation and disabled runtime precedence passed"
run "$provider" static "$a" "$b" direct
run "$provider:$a" game "$a" "$b"
run "$a:$provider" game "$a" "$b"
unlink "$registry/default"
run "$provider" game "$a" "$b"
enabled=0 run "$provider" game "$a" "$b" disabled-provider
echo "Direct provider injection and static precedence passed"
run "$a" game "$a" "$engine" engine-empty
run "$a:$b" game "$a" "$b" missing
enabled=1 run "$opt" game "$opt" "$b" missing
echo "Model-free launchers left MetalFX untouched without a default provider"
