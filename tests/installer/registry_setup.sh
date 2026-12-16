#!/bin/bash
# Exercise the installer in a scratch directory with the invoking UID in place of root.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed -e "s@^cd .*@cd '$work'@" -e "s/0:7/$(id -u):7/g" \
    -e "s@/usr/bin/chgrp -h admin@/usr/bin/chgrp -h $(id -gn)@" tools/installer/preinstall > "$work/setup"
sh "$work/setup" a b /
cd "$work"
for path in MFXSwitch MFXSwitch/providers MFXSwitch/weights MFXSwitch/weights/sha256 MFXSwitch/weights/sha256/mfx.amd.fsr.4.1.1 FSR4Mac/Plugins; do
    test "$(stat -f %Lp "$path")" = 775
done
ln -s providers/test MFXSwitch/default
touch FSR4Mac/Plugins/test MFXSwitch/weights/sha256/test
sh setup a b /
test "$(readlink MFXSwitch/default)" = providers/test
test -f FSR4Mac/Plugins/test && test -f MFXSwitch/weights/sha256/test
mv FSR4Mac/Plugins saved
ln -s saved FSR4Mac/Plugins
if sh setup a b /; then echo "Accepted redirected plugin directory"; exit 1; fi
echo 'Machine registry setup, permissions, upgrade preservation and symlink rejection passed'
