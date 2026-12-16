// SPDX-License-Identifier: MIT
#import <Foundation/Foundation.h>
#include "MFXSwitchRuntime.h"
#include <assert.h>

// Run against the local build without consulting the user's default provider.
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        NSString *path = [@(argv[1]) stringByAppendingPathComponent:@"manifest.json"];
        NSData *data = [NSData dataWithContentsOfFile:path];
        assert(data);
        NSDictionary *manifest = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        MFXSwitchInitializeWithoutProvider();
        MFXSwitchProviderInfo *info = MFXSwitchInspectProvider(argv[1]);
        assert(info && MFXSwitchLoadProvider(info));
        printf("Loaded %s\n", MFXSwitchProviderID(info));
        MFXSwitchReleaseProviderInfo(info);

        NSArray *models = manifest[@"upscalerModels"];
        assert(models.count && models.count == MFXSwitchGetModelCount());
        for (uint32_t i = 0; i < models.count; ++i) {
            const MFXSwitchModel *entry = MFXSwitchGetModel(i);
            assert(entry && MFXSwitchGetModelSource(i) == MFXSwitchSourceProvider);
            assert([models[i][@"id"] isEqualToString:@(entry->identifier)]);
            assert([models[i][@"name"] isEqualToString:@(entry->name)]);
            assert(MFXSwitchSelectModel(entry->identifier));
            printf("Selected %s\n", entry->identifier);
        }
        assert(MFXSwitchSelectModel("system") && MFXSwitchSelectModel(NULL));
    }
    return 0;
}
