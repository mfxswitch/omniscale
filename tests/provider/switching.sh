#!/bin/bash
# SPDX-License-Identifier: MIT
# Needs a built provider but no real plugin.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d /private/tmp/fg-switching.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
root="$tmp/Library/Application Support/fsr4-native-macos"
mkdir -p "$root/dist/crossover" "$tmp/lib"
echo '{"id":"test.fg","overrides":["frame-generation"]}' > "$tmp/manifest.json"
cp build/MFXSwitchProvider/libMFXSwitchProvider.dylib "$tmp/lib/"
cat > "$tmp/install.swift" <<'SWIFT'
import Foundation
enum Payload { static var installRoot: URL { URL(fileURLWithPath: CommandLine.arguments[1]) } }
@main struct Install {
    static func main() throws {
        for path in CommandLine.arguments.dropFirst(2) {
            let item = try FrameGeneratorPlugin.open(URL(fileURLWithPath: path))
            try item.install()
            print(item.id)
        }
    }
}
SWIFT
xcrun swiftc -swift-version 6 -parse-as-library tools/installer/Sources/{ANRRuntime,ANRPlugin,FrameGeneratorPlugin}.swift "$tmp/install.swift" -o "$tmp/install" &
clang++ -std=c++17 -fobjc-arc -mmacosx-version-min=26.0 tests/provider/switching.mm -framework Metal -framework MetalFX -framework Foundation -o "$tmp/run" &
for name in first second old; do
    bundle="$tmp/$name.mfxframegen"
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    flags=""
    if [[ $name = old ]]; then flags=-DSTUB_WITHOUT_PREPARE; fi
    clang++ -std=c++17 -dynamiclib -fvisibility=hidden $flags -DSTUB_NAME="\"test.$name\"" -install_name "@rpath/$name" \
        tests/provider/stub_generator.cpp -o "$bundle/Contents/MacOS/Generator"
    codesign --force --sign - "$bundle/Contents/MacOS/Generator" 2>/dev/null
    printf '{"schemaVersion":1,"type":"frame-generator","abi":1,"id":"test.%s","name":"%s","version":"1","multiplier":2}' \
        "$name" "$name" > "$bundle/Contents/Resources/manifest.json"
done
wait
keys=($("$tmp/install" "$root" "$tmp"/{first,second,old}.mfxframegen))
env -i HOME="$tmp" CFFIXED_USER_HOME="$tmp" "$tmp/run" "$tmp/lib/libMFXSwitchProvider.dylib" "$tmp" "$root" "${keys[@]}"
