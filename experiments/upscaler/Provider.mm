// SPDX-License-Identifier: MIT
// Two private installation slots. Only the provider knows where to look.
#import <Foundation/Foundation.h>
#include "Plugin.h"
#include <dlfcn.h>
#include <string>
#include <unistd.h>

extern "C" void spike_start();
extern "C" const char *spike_selection();
extern "C" bool spike_encode(const UpscalerV1 *, const MFXSwitchTemporalFrame *, void **);
extern "C" void spike_release(void *);

namespace {
struct Slot {
    const UpscalerV1 *plugin;
    std::string name, base;
    MFXSwitchProviderModel model;
};
Slot slots[2]{};
uint32_t count;

bool loadPlugin(NSString *folder, NSString *binary, NSString *identifier, Slot &slot) {
    NSString *contents = [folder stringByAppendingPathComponent:
        [binary stringByAppendingString:@".mfxplugin/Contents"]];
    NSString *resources = [contents stringByAppendingPathComponent:@"Resources"];
    NSData *data = [NSData dataWithContentsOfFile:[resources stringByAppendingPathComponent:@"manifest.json"]];
    if (!data) return false;
    NSDictionary *manifest = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![manifest isKindOfClass:NSDictionary.class] || ![manifest[@"abi"] isEqual:@1] ||
        ![manifest[@"type"] isEqual:@"upscaler"]) return false;
    for (NSString *key in @[@"id", @"name", @"derivedFrom"])
        if (![manifest[key] isKindOfClass:NSString.class] || ![manifest[key] length]) return false;

    if (![manifest[@"id"] isEqual:identifier]) return false;
    NSString *path = [contents stringByAppendingPathComponent:[@"MacOS/" stringByAppendingString:binary]];
    void *handle = dlopen(path.fileSystemRepresentation, RTLD_LOCAL | RTLD_FIRST | RTLD_NOW);
    if (!handle) {
        fprintf(stderr, "Loading plugin failed: %s\n", dlerror());
        return false;
    }
    auto entry = reinterpret_cast<GetUpscaler>(dlsym(handle, "get_upscaler_v1"));
    auto api = entry ? entry(1, resources.fileSystemRepresentation) : nullptr;
    if (!api || api->abi != 1 || !api->encode || !api->releaseState || !api->modelID ||
        ![manifest[@"id"] isEqual:@(api->modelID)]) {
        dlclose(handle);
        return false;
    }
    // Keep the handle and catalog alive through the last scaler's teardown.
    slot.plugin = api;
    slot.name = [manifest[@"name"] UTF8String];
    slot.base = [manifest[@"derivedFrom"] UTF8String];
    slot.model = {sizeof(slot.model), api->modelID, slot.name.c_str(), slot.base.c_str()};
    return true;
}

uint32_t defaultModel() {
    const char *id = spike_selection();
    if (id) for (uint32_t i = 0; i < count; ++i)
        if (!strcmp(id, slots[i].plugin->modelID)) return i;
    return UINT32_MAX; // System MetalFX, including a missing selection.
}

const MFXSwitchProviderAPI *load(NSString *directory) {
#ifdef SPIKE_EXTERNAL_PLUGIN
    NSString *folder = @"/Library/Application Support/FSR4Mac/Plugins";
#else
    NSString *folder = [directory.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Plugins"];
#endif
    if (loadPlugin(folder, @"FullRG", @"fsr.4.1.1.rg", slots[count])) ++count;
    if (loadPlugin(folder, @"LiteRG", @"fsr.4.1.2.rg", slots[count])) ++count;
    if (!count) return nullptr;
    spike_start();
    static const MFXSwitchProviderAPI provider = {
        sizeof(provider), MFXSWITCH_PROVIDER_ABI,
        [](uint32_t i) -> const MFXSwitchProviderModel * { return i < count ? &slots[i].model : nullptr; },
        count, defaultModel,
        [](uint32_t i, const MFXSwitchTemporalFrame *frame, void **state) {
            return i < count && spike_encode(slots[i].plugin, frame, state);
        },
        spike_release, nullptr, nullptr
    };
    return &provider;
}
}

const MFXSwitchProviderAPI *mfxswitch_get_provider(uint32_t abi, const char *directory) {
    if (abi != MFXSWITCH_PROVIDER_ABI || !directory || *directory != '/') return nullptr;
    static const std::string root(directory);
    static auto api = load(@(root.c_str()));
    return root == directory ? api : nullptr;
}
