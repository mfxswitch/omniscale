#!/bin/bash
# SPDX-License-Identifier: MIT
# Run after the manager's setup package. Never install over an existing plugin.
set -euo pipefail
spike="${1:?Pass a tested spike build directory}"
folder="/Library/Application Support/FSR4Mac/Plugins"
if [[ ! -w "$folder" || -L "$folder" || "$(stat -f '%Su:%Sg:%Lp' "$folder")" != root:admin:775 ]]; then
    echo "Install the Local package first and use an administrator account." >&2
    exit 1
fi
stage=$(mktemp -d "$folder/.install.XXXXXX")
trap 'rm -rf "$stage"' EXIT
for plugin in FullRG.mfxplugin LiteRG.mfxplugin; do
    target="$folder/$plugin"
    if [[ -L "$target" ]]; then exit 1; fi
    if [[ -e "$target" ]]; then
        codesign --verify --strict --all-architectures "$target"
        echo "Keeping installed $plugin"
        continue
    fi
    ditto "$spike/Plugins/$plugin" "$stage/$plugin"
    codesign --verify --strict --all-architectures "$stage/$plugin"
    mv "$stage/$plugin" "$target"
done
