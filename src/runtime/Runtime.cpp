// SPDX-License-Identifier: MIT
#include "RuntimeInternal.h"
#include "../common/mfxswitch_resources.h"
#include <cstring>
#include <atomic>
#include <mutex>
#include <set>
#include <string_view>
#include <vector>

#ifndef MFXSWITCH_LAUNCHER
// Present before any constructor executes, even with -dead_strip. No exported
// symbols or linker flags required in an executable linking this object.
__attribute__((used, section("__TEXT,__mfxhost")))
static const uint32_t runtimeMarker = MFXSWITCH_PROVIDER_ABI;
#endif

#ifdef MFXSWITCH_BUNDLED_FSR4
const MFXSwitchProviderAPI *bundledFSR4();
#endif

namespace {
using mfxruntime::Route;
using Catalog = std::vector<Route>;

struct Runtime {
    bool initialized = false, loading = false;
    const MFXSwitchProviderAPI *bundled = nullptr, *external = nullptr;
    Catalog catalog;
    std::atomic<const MFXSwitchDenoisingAPI *> denoiser{nullptr};
    std::atomic<const MFXSwitchInterpolationAPI *> fg{nullptr};
    // Only the rendering path accesses this snapshot concurrently.
    std::mutex lock;
    Route selected;
    MFXSwitchSource source = MFXSwitchSourceAutomatic;
    const char *choice = nullptr; // retained by provider, or literal "system"
};

Runtime &runtime() {
    static Runtime instance;
    return instance;
}

const MFXSwitchProviderAPI *implementation(MFXSwitchSource source) {
    if (source == MFXSwitchSourceProvider) return runtime().external;
    if (source == MFXSwitchSourceBundled) return runtime().bundled;
    return nullptr;
}

Route at(MFXSwitchSource source, uint32_t index) {
    if (source == MFXSwitchSourceAutomatic)
        return index < runtime().catalog.size() ? runtime().catalog[index] : Route{};
    auto api = implementation(source);
    return api && index < api->modelCount ? Route{api, index} : Route{};
}

bool knownModel(std::string_view id) {
    return id == MFXSwitchFSR411.modelID || id == MFXSwitchFSR412.modelID;
}

void rebuild() {
    auto &h = runtime();
    auto fg = mfxruntime::interpolation(h.external);
    h.fg.store(fg ? fg : mfxruntime::interpolation(h.bundled));
    auto dn = mfxruntime::denoising(h.external);
    h.denoiser.store(dn ? dn : mfxruntime::denoising(h.bundled));
    h.catalog.clear();
    std::set<std::string_view> seen;
    for (auto api : {h.external, h.bundled}) {
        if (!api) continue;
        for (uint32_t i = 0; i < api->modelCount; ++i) {
            std::string_view id = api->models[i].identifier;
            // Only assigned IDs have equivalent meanings across providers.
            if (!knownModel(id) || seen.insert(id).second) h.catalog.push_back({api, i});
        }
    }
    MFXSwitchSelectModelEx(h.source, h.choice);

    // Publish the first implementation before intercepting any factories.
    // A later provider can reuse hooks already installed for bundled models.
    if (!h.bundled && !h.external) return;
    static std::once_flag hooks;
    std::call_once(hooks, [] {
        mfxruntime::installHooks();
#if !TARGET_OS_IOS
        mfxruntime::installInterpolationHooks();
#endif
    });
}

bool begin() {
    auto &h = runtime();
    if (h.initialized) return false;
#ifdef MFXSWITCH_BUNDLED_FSR4
    if (!h.bundled) h.bundled = bundledFSR4();
#endif
    h.initialized = true;
    rebuild();
    return true;
}
}

bool MFXSwitchRegisterBundledModels(const MFXSwitchProviderAPI *api) {
    auto &h = runtime();
    if (h.initialized || h.bundled || !mfxruntime::valid(api)) return false;
    h.bundled = api;
    return true;
}

#if TARGET_OS_IOS
void MFXSwitchInitialize() { begin(); }
#else
void MFXSwitchInitializeWithoutProvider() { begin(); }

void MFXSwitchInitialize() {
    if (!begin()) return;
    auto info = mfxruntime::defaultProvider();
    MFXSwitchLoadProvider(info);
    MFXSwitchReleaseProviderInfo(info);
}

void MFXSwitchInitializeWithSelector(MFXSwitchProviderSelector selector, void *context) {
    if (!begin() || !selector) return;
    auto list = MFXSwitchListProviders();
    for (uint32_t i = 0; i < MFXSwitchGetProviderCount(list); ++i) {
        auto info = MFXSwitchGetProvider(list, i);
        if (selector(info, context)) {
            MFXSwitchLoadProvider(info);
            break;
        }
    }
    MFXSwitchReleaseProviderList(list);
}

bool MFXSwitchLoadProvider(const MFXSwitchProviderInfo *info) {
    auto &h = runtime();
    if (!h.initialized || !info || h.external || h.loading) return false;
    h.loading = true;
    auto api = mfxruntime::openProvider(info);
    h.loading = false;
    if (!api) return false;
    h.external = api;
    rebuild();
    return true;
}

#endif

MFXSwitchSource MFXSwitchGetModelSource(uint32_t index) {
    auto api = at(MFXSwitchSourceAutomatic, index).api;
    if (!api) return MFXSwitchSourceAutomatic;
    return api == runtime().external ? MFXSwitchSourceProvider : MFXSwitchSourceBundled;
}

uint32_t MFXSwitchGetModelCountEx(MFXSwitchSource source) {
    if (!runtime().initialized) return 0;
    if (source == MFXSwitchSourceAutomatic) return uint32_t(runtime().catalog.size());
    auto api = implementation(source);
    return api ? api->modelCount : 0;
}

const MFXSwitchModel *MFXSwitchGetModelEx(MFXSwitchSource source, uint32_t index) {
    if (!runtime().initialized) return nullptr;
    Route r = at(source, index);
    return r.api ? &r.api->models[r.index] : nullptr;
}

bool MFXSwitchSelectModelEx(MFXSwitchSource source, const char *identifier) {
    auto &h = runtime();
    if (!h.initialized) return false;
    Route next;
    if (!identifier || !strcmp(identifier, "system")) {
        if (source != MFXSwitchSourceAutomatic) return false;
        if (!identifier) {
            auto api = h.external && h.external->modelCount ? h.external : h.bundled;
            if (api && api->modelCount) next = {api, UINT32_MAX};
        } else identifier = "system";
    } else {
        for (uint32_t i = 0; i < MFXSwitchGetModelCountEx(source); ++i) {
            auto candidate = at(source, i);
            auto id = candidate.api->models[candidate.index].identifier;
            if (!strcmp(id, identifier)) {
                next = candidate;
                identifier = id;
                // Private IDs are only meaningful within their original source.
                if (source == MFXSwitchSourceAutomatic && !knownModel(id))
                    source = MFXSwitchGetModelSource(i);
                break;
            }
        }
        if (!next.api) return false;
    }
    h.source = source;
    h.choice = identifier;
    std::lock_guard guard(h.lock);
    h.selected = next;
    return true;
}

uint32_t MFXSwitchGetModelCount() { return MFXSwitchGetModelCountEx(MFXSwitchSourceAutomatic); }
const MFXSwitchModel *MFXSwitchGetModel(uint32_t i) { return MFXSwitchGetModelEx(MFXSwitchSourceAutomatic, i); }
bool MFXSwitchSelectModel(const char *id) { return MFXSwitchSelectModelEx(MFXSwitchSourceAutomatic, id); }

const MFXSwitchInterpolationAPI *mfxruntime::currentInterpolation() {
    return runtime().fg.load();
}

const MFXSwitchDenoisingAPI *mfxruntime::currentDenoising() {
    return runtime().denoiser.load();
}

mfxruntime::Route mfxruntime::currentRoute() {
    Route r;
    {
        std::lock_guard guard(runtime().lock);
        r = runtime().selected;
    }
    if (r.api && r.index == UINT32_MAX) {
        r.index = r.api->defaultModel();
        if (r.index >= r.api->modelCount && r.index != MFXSWITCH_MANAGED_MODEL) return {};
    }
    return r;
}
