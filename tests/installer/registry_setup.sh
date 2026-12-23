#!/bin/bash
# Exercise the package scripts in a scratch directory with the invoking UID in place of root.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
work=$(cd "$work" && pwd -P)
sed -e "s@^cd .*@cd '$work'@" -e "s/0:7/$(id -u):7/g" \
    -e "s@/usr/bin/chgrp -h admin@/usr/bin/chgrp -h $(id -gn)@" tools/installer/preinstall > "$work/setup"
cp tools/installer/postinstall "$work/postinstall"
# Compile the same one-shot tool against a private registry and test bundle.
sed -e 's@"/Library/Application Support/MFXSwitch"@FileManager.default.currentDirectoryPath + "/MFXSwitch"@' \
    -e 's/info.st_uid == 0/info.st_uid == geteuid()/' tools/installer/Sources/MFXSwitch.swift > "$work/MFXSwitch.swift"
sed 's/geteuid() == 0/geteuid() == getuid()/' tools/installer/Registry/main.swift > "$work/main.swift"
cat > "$work/InstalledProvider.swift" <<'EOF'
import Foundation
let installedID = "io.example.test"
let installedRuntime = URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/Test.app/Contents/Resources/MFXSwitch")
let installedTool = MFXSwitch.registryTool(for: "OmniScale")
EOF
xcrun swiftc -swift-version 6 -target arm64-apple-macos26.0 "$work/MFXSwitch.swift" tools/installer/Sources/NativeLaunch.swift \
    tools/installer/Sources/UpdateOwnership.swift "$work/InstalledProvider.swift" "$work/main.swift" -o "$work/registry-tool"
cd "$work"
bundle="$work/Test.app/Contents/Resources/MFXSwitch"
mkdir -p "$bundle/lib" "$bundle/Notices"
touch "$bundle/lib/libMFXSwitchProvider.dylib"
echo '{"schemaVersion":2,"id":"io.example.test","name":"Test","overrides":["temporal-upscaling"]}' > "$bundle/manifest.json"
echo '{"mfx.amd.fsr.4.1.1":{}}' > "$bundle/Notices/fsr4_weights.json"
install_package() {
    sh "$work/setup" a b / && sh "$work/postinstall" a b /
}
install_package
env_file=MFXSwitch/nxnative/env.txt
printf 'DYLD_INSERT_LIBRARIES=%s/MFXSwitch/default/lib/libMFXSwitchRuntime.dylib\n' "$work" > expected-env
cmp expected-env "$env_file"
test "$(stat -f %Lp "$env_file")" = 644
tool=MFXSwitch/.omniscale-registry
test -x "$tool"
test "$(readlink MFXSwitch/providers/io.example.test)" = "$bundle"
test "$(readlink MFXSwitch/default)" = providers/io.example.test
test "$(stat -f %Lp FSR4Mac/Plugins)" = 775
"$tool" unregister
cmp expected-env "$env_file"
test ! -L MFXSwitch/default
test ! -L MFXSwitch/providers/io.example.test
"$tool" select -
test "$(readlink MFXSwitch/default)" = providers/io.example.test
# Previous installer, including a user-created model directory and dangling default.
chmod 775 MFXSwitch MFXSwitch/providers MFXSwitch/weights MFXSwitch/weights/sha256
mkdir MFXSwitch/weights/sha256/example.old
touch FSR4Mac/Plugins/test MFXSwitch/weights/sha256/example.old/test
unlink MFXSwitch/default
ln -s providers/test MFXSwitch/default
ln -s /missing MFXSwitch/providers/test
install_package
for path in MFXSwitch MFXSwitch/providers "$tool"; do test "$(stat -f %Lp "$path")" = 755; done
for path in MFXSwitch/weights MFXSwitch/weights/sha256; do
    test "$(stat -f %Lp "$path")" = 777
    test -k "$path"
done
for path in MFXSwitch/weights/sha256/{mfx.amd.fsr.4.1.1,example.old}; do
    test "$(stat -f %Lp "$path")" = 777
    test ! -k "$path"
done
test "$(readlink MFXSwitch/default)" = providers/test
cmp expected-env "$env_file"
test "$(readlink MFXSwitch/providers/test)" = /missing
test -f FSR4Mac/Plugins/test && test -f MFXSwitch/weights/sha256/example.old/test
if "$tool" select - 2>/dev/null; then echo "Replaced another provider without approval"; exit 1; fi
"$tool" select "$(printf providers/test | base64)"
test "$(readlink MFXSwitch/default)" = providers/io.example.test
unlink MFXSwitch/default
touch MFXSwitch/default
install_package
test -f MFXSwitch/default
mv MFXSwitch/nxnative saved-nxnative
ln -s ../saved-nxnative MFXSwitch/nxnative
if install_package 2>/dev/null; then echo "Accepted redirected nxnative directory"; exit 1; fi
unlink MFXSwitch/nxnative
mv saved-nxnative MFXSwitch/nxnative
mv MFXSwitch/providers keep
ln -s ../keep MFXSwitch/providers
if install_package 2>/dev/null; then echo "Accepted redirected provider directory"; exit 1; fi
unlink MFXSwitch/providers
mv keep MFXSwitch/providers
mv FSR4Mac/Plugins saved
ln -s saved FSR4Mac/Plugins
if install_package 2>/dev/null; then echo "Accepted redirected plugin directory"; exit 1; fi
echo 'Protected registry, first install, default switching, upgrades, weights and symlink rejection passed'
