#!/bin/bash
# Exercise each product from an independent macOS package.
set -euo pipefail
sdk="$(cd "$1" && pwd -P)"
package=$(basename "$sdk")
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
mkdir -p Sources/{Game,Launcher,CGame}
cat > Package.swift <<SWIFT
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "Consumer",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    dependencies: [.package(path: "$sdk")],
    targets: [
        .executableTarget(name: "CGame", dependencies: [.product(name: "$package", package: "$package")]),
        .executableTarget(name: "Game", dependencies: [.product(name: "$package", package: "$package")]),
        .executableTarget(name: "Launcher", dependencies: [.product(name: "MFXSwitchLauncher", package: "$package")])
    ]
)
SWIFT
cat > Sources/Game/main.swift <<'SWIFT'
import MFXSwitchRuntime
precondition(MemoryLayout<MFXSwitchModel>.size == 3 * MemoryLayout<UnsafePointer<CChar>>.size)
#if os(iOS)
MFXSwitchInitialize()
#else
MFXSwitchInitializeWithoutProvider()
precondition(MFXSwitchGetLoadedProvider() == nil)
#endif
precondition(MFXSwitchGetSelectedModel() == nil)
if let model = MFXSwitchGetModel(0)?.pointee {
    let name: UnsafePointer<CChar> = model.name
    precondition(!String(cString: name).isEmpty)
    precondition(MFXSwitchSelectModel(model.identifier))
    precondition(MFXSwitchGetSelectedModelSource() == MFXSwitchSourceBundled)
}
precondition(MFXSwitchSelectModel(MFXSWITCH_MODEL_SYSTEM))
precondition(MFXSwitchSelectModel(nil))
for index in 0..<MFXSwitchGetModelCount() {
    let model = MFXSwitchGetModel(index)!.pointee
    print(String(cString: model.identifier), String(cString: model.name))
}
SWIFT
cat > Sources/CGame/main.c <<'C'
#include <MFXSwitchRuntime.h>
#include <stdio.h>
_Static_assert(sizeof(MFXSwitchModel) == 3 * sizeof(const char *), "Unexpected game model layout");
_Static_assert(offsetof(MFXSwitchModel, identifier) == 0, "Unexpected model prefix");
int main(void) {
    MFXSwitchInitializeWithoutProvider();
    if (!MFXSwitchSelectModel(MFXSWITCH_MODEL_DEFAULT)) return 1;
    if (MFXSwitchGetSelectedModel() || MFXSwitchGetLoadedProvider()) return 1;
    printf("%u\n", MFXSwitchGetModelCount());
    return 0;
}
C
cat > Sources/Launcher/main.swift <<'SWIFT'
import MFXSwitchLauncher
import MachO
if CommandLine.arguments.count > 1 {
    for model in MFXSwitchLauncher.bundledModels { print(model.id, model.name) }
    for index in 0..<_dyld_image_count() {
        let path = String(cString: _dyld_get_image_name(index))
        precondition(!path.contains("libMFXSwitch"))
    }
} else {
    guard let url = MFXSwitchLauncher.runtimeURL else { fatalError("Missing runtime") }
    print(url.path)
}
SWIFT
swift build -c release --product Launcher
bin="$(swift build -c release --show-bin-path)"
lib=$("$bin/Launcher")
diff -qr "$sdk/Launcher" "$(dirname "$(dirname "$lib")")"
codesign --verify --strict "$lib"
if otool -L "$bin/Launcher" | grep -q MFXSwitch || otool -l "$bin/Launcher" | grep -q __mfxhost; then
    echo "Launcher linked the runtime" >&2
    exit 1
fi
swift build -c release --product Game
swift build --product CGame
expected=0
if [[ $package == MFXSwitchRuntimeBundled ]]; then expected=2; fi
"$bin/Game" > game-models
"$bin/Launcher" models > launcher-models
diff -u game-models launcher-models
test "$(wc -l < launcher-models)" -eq "$expected"
test "$("$(swift build --show-bin-path)/CGame")" = "$expected"
echo "$package SwiftPM game and launcher passed"
swift build --product Game --triple arm64-apple-ios26.0 --sdk "$(xcrun --sdk iphoneos --show-sdk-path)"
echo "$package SwiftPM iOS device link passed"
