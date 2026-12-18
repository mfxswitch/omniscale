// SPDX-License-Identifier: MIT
#include "FSR4Plugins.h"
#include "PluginCatalog.h"
#include <dlfcn.h>
#include <memory>
#include <string>

namespace fsr4_plugins {
namespace {
struct Instance {
    NSDictionary<NSString *, NSData *> *weights;
    std::string resources, identifier, name, base;
    MFXSwitchPluginContext context;
    MFXSwitchProviderModel model;

    explicit Instance(const Candidate &candidate)
        : weights(candidate.weights), resources(candidate.resources.fileSystemRepresentation),
          identifier([candidate.info[@"modelID"] UTF8String]), name([candidate.info[@"name"] UTF8String]),
          base(candidate.info[@"derivedFrom"] ? [candidate.info[@"derivedFrom"] UTF8String] : ""),
          context{sizeof(context), resources.c_str(), this, weight},
          model{sizeof(model), identifier.c_str(), name.c_str(), base.empty() ? nullptr : base.c_str()} {}

    static const void *weight(void *opaque, const char *sha, size_t *length) {
        auto instance = static_cast<Instance *>(opaque);
        NSString *key = [NSString stringWithUTF8String:sha];
        NSData *data = key ? instance->weights[key] : nil;
        *length = data.length;
        return data.bytes;
    }
};
}

std::vector<Implementation> load(const char *directory, const char *digest) {
    std::vector<Implementation> result;
    @autoreleasepool {
        // Foundation may shorten /private/var to /var at standalone startup.
        // Resolve the provider root before the no-follow manifest read. Plugin
        // paths, receipts and the manifest itself must still be real files.
        char root[PATH_MAX];
        if (!realpath(directory, root)) return result;
        for (NSDictionary *row in catalog(@(root))) @autoreleasepool {
            if (digest && ![row[@"sha256"] isEqual:@(digest)]) continue;
            Candidate candidate = inspect(row[@"path"], row);
            if (!candidate.ready()) continue;
            // Only an approved version with a valid seal and all weights can reach dlopen.
            void *handle = dlopen(candidate.binary.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
            if (!handle) {
                fprintf(stderr, "[fsr4] Cannot load plugin %s: %s\n", [row[@"id"] UTF8String], dlerror());
                continue;
            }
            auto entry = reinterpret_cast<MFXSwitchUpscalerEntry>(dlsym(handle, "mfxswitch_get_upscaler"));
            auto instance = std::make_unique<Instance>(candidate);
            auto api = entry ? entry(MFXSWITCH_UPSCALER_ABI, &instance->context) : nullptr;
            if (!api || api->structSize < MFXSWITCH_FIELD_END(MFXSwitchUpscalerAPI, releaseState) ||
                api->abiVersion != MFXSWITCH_UPSCALER_ABI || !api->pluginID || !api->modelID ||
                strcmp(api->pluginID, [row[@"id"] UTF8String]) || instance->identifier != api->modelID ||
                !api->encode || !api->releaseState) {
                fprintf(stderr, "[fsr4] Invalid upscaler API for %s\n", [row[@"id"] UTF8String]);
                dlclose(handle);
                continue;
            }
            // MetalFX objects can outlive static destructors. Pin this handle and its
            // immutable context, including verified weight bytes, until process exit.
            result.push_back({&instance->model, api, bool([candidate.info[@"experimental"] boolValue])});
            instance.release();
        }
    }
    return result;
}
}
