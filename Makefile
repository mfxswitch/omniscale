# SPDX-License-Identifier: MIT
CXX := clang++
.PHONY: all test mfxswitch-sdks test-mfxswitch-sdks
all: mfxswitch-runtime mfxswitch-launcher
include runtime.mk

mfxswitch-sdks: all
	python3 tools/mfxsdk.py

test-mfxswitch-sdks: mfxswitch-sdks
	bash tests/runtime/sdks.sh

test: test-mfxswitch-runtime test-mfxswitch-runtime-gpu test-mfxswitch-launcher test-mfxswitch-sdks
