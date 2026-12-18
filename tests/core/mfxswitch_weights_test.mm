// SPDX-License-Identifier: MIT
// Test the production reader without consulting any installed store.
#include "../../third_party/mfxswitch/src/common/mfxswitch_weights.h"
#include "../../src/fsr41x/fsr4_resources.h"

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 1) {
            for (const auto &model : {MFXSwitchFSR411, MFXSwitchFSR412})
                printf("%s %zu %s %s %s %s\n", model.modelID, model.bytes, model.common, model.ultraPerformance,
                       model.commonFingerprint, model.ultraFingerprint);
            return 0;
        }
        if (argc == 2 && std::string(argv[1]) == "--registry") {
            NSString *home = mfxswitch::registryDirectory();
            if (!home.isAbsolutePath) return 1;
            puts(home.fileSystemRepresentation);
            return 0;
        }
        if (argc != 5) return 2;
        auto path = [](const char *s) { return [NSString stringWithUTF8String:s]; };
        NSData *bytes = mfxswitch_weights::resolve(path(argv[1]), argv[4],
                                                   strtoull(argv[2], nullptr, 10), argv[3], [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/MFXSwitch"]);
        if (!bytes) return 1;
        return fwrite(bytes.bytes, 1, bytes.length, stdout) == bytes.length ? 0 : 2;
    }
}
