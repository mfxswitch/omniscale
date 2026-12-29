// SPDX-License-Identifier: MIT
#pragma once
#include <atomic>
struct StubLog {
    std::atomic<unsigned> encodes, starts, dirtyStarts, releases, prepares, overlaps, leaks, thread, width;
    std::atomic<bool> preparing;
};
