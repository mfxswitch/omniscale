#!/bin/bash
set -eu
sdk=$1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
registry="$tmp/Library/Application Support/MFXSwitch"
source tests/runtime/isolated.sh
isolated_registry "$registry" "$tmp"
clang -I"$sdk/include" -dynamiclib tests/runtime/marker.c -o "$tmp/marker.dylib"
support=(-Wl,-force_load,"$sdk/lib/libMFXSwitchProviderRuntime.a" -lc++ -framework Foundation -framework Metal -framework MetalFX)
clang -Wall -Wextra -Werror -dynamiclib -I"$sdk/include" tests/runtime/provider.m "${support[@]}" -o "$tmp/provider.dylib"
clang++ -std=c++17 -Wall -Wextra -Werror -fobjc-arc -Wl,-dead_strip -I"$sdk/include" \
    tests/runtime/game.mm "$tmp/discovery.o" "$sdk/lib/libMFXSwitchRuntime.a" -framework MetalFX -framework Foundation \
    -framework Metal -framework Security -o "$tmp/game"
for id in org.test.z org.test.a org.test.v1 org.test.legacy; do
    dir="$registry/providers/$id"
    mkdir -p "$dir/lib"
    version=2
    library=libMFXSwitchProvider.dylib
    if [ "$id" = org.test.legacy ]; then library=libMFXSwitch.dylib; fi
    if [ "$id" = org.test.v1 ]; then version=1; fi
    if [[ "$id" == org.test.z ]]; then
        cp "$tmp/provider.dylib" "$tmp/external.dylib"
        ln -s "$tmp/external.dylib" "$dir/lib/$library"
    else
        cp "$tmp/provider.dylib" "$dir/lib/$library"
    fi
    echo "{\"schemaVersion\":$version,\"id\":\"$id\",\"name\":\"Test\",\"version\":\"1\",\"overrides\":[\"temporal-upscaling\"]}" > "$dir/manifest.json"
done
ln -s providers/org.test.z "$registry/default"
clang -I"$sdk/include" -c tests/runtime/launcher.c -o "$tmp/launcher.o"
clang++ "$tmp/launcher.o" "$tmp/discovery.o" "$sdk/lib/libMFXSwitchRuntime.a" -framework Foundation -framework Security -o "$tmp/launcher"
env -i HOME="$tmp" CFFIXED_USER_HOME="$tmp" DYLD_INSERT_LIBRARIES="$tmp/marker.dylib" "$tmp/launcher"
for mode in default interpolation selector reject selection hybrid deferred invalid denoising denoising-hybrid abi3 legacy legacy-bundled stale; do
    if [ "$mode" = abi3 ]; then
        clang -dynamiclib -DBUILD_PROVIDER tests/runtime/abi3.c "${support[@]}" -o "$tmp/external.dylib"
        echo '{"schemaVersion":2,"id":"org.test.z","name":"Test","version":"1","overrides":["temporal-upscaling"]}' > "$registry/default/manifest.json"
    elif [ "$mode" = legacy ]; then
        clang -dynamiclib -DBUILD_PROVIDER tests/runtime/abi3.c -o "$tmp/external.dylib"
    elif [ "$mode" = denoising ]; then
        echo '{"schemaVersion":2,"id":"org.test.z","name":"Test","version":"1","overrides":["denoised-upscaling"]}' > "$registry/default/manifest.json"
    fi
    env -i HOME="$tmp" CFFIXED_USER_HOME="$tmp" DYLD_INSERT_LIBRARIES="$tmp/marker.dylib" \
        "$tmp/game" "$mode" "$tmp/provider.dylib"
    echo "MFXSwitch runtime: $mode passed"
done
