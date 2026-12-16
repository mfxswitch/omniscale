#!/bin/bash
# SPDX-License-Identifier: MIT
set -euo pipefail
cd "$(dirname "$0")/../.."
for target in arm64-apple-macos26.0 x86_64-apple-macos26.0 arm64-apple-ios26.0; do
    sdk=macosx
    if [[ "$target" == *-ios* ]]; then sdk=iphoneos; fi
    flags=(-target "$target" -Wall -Wextra -Werror -fsyntax-only -include src/runtime/ABI3Layout.h)
    xcrun --sdk "$sdk" clang "${flags[@]}" -std=c11 -x c /dev/null
    xcrun --sdk "$sdk" clang++ "${flags[@]}" -std=c++17 -x c++ /dev/null
    echo "Runtime ABI 4, provider ABI 3 and upscaler ABI 1 C and C++ layouts passed on $target"
done
