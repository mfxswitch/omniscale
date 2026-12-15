// SPDX-License-Identifier: MIT
#pragma once
#import <Foundation/Foundation.h>
#include <cerrno>
#include <pwd.h>
#include <unistd.h>
#include <vector>

namespace mfxswitch {
static inline NSString *accountHomeDirectory() {
    struct passwd account, *result = nullptr;
    std::vector<char> buffer(4096);
    int status;
    while ((status = getpwuid_r(getuid(), &account, buffer.data(), buffer.size(), &result)) == ERANGE)
        buffer.resize(buffer.size() * 2);
    if (status || !result || !account.pw_dir) return nil;
    return [NSString stringWithUTF8String:account.pw_dir];
}
} // namespace mfxswitch
