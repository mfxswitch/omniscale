// SPDX-License-Identifier: MIT
#include "RuntimeInternal.h"
#include "ABI3Layout.h"
#include <initializer_list>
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
using mfxruntime::Provider;
using Catalog = std::vector<Route>;

struct Runtime {
    bool attempted = false, initialized = false, loading = false;
    std::unique_ptr<Provider> bundled, external;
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
    // Associated MetalFX objects may still call releaseState during process teardown.
    static Runtime *const instance = new Runtime;
    return *instance;
}

const Provider *implementation(MFXSwitchSource source) {
    if (source == MFXSwitchSourceProvider) return runtime().external.get();
    if (source == MFXSwitchSourceBundled) return runtime().bundled.get();
    return nullptr;
}

Route at(MFXSwitchSource source, uint32_t index) {
    if (source == MFXSwitchSourceAutomatic)
        return index < runtime().catalog.size() ? runtime().catalog[index] : Route{};
    auto api = implementation(source);
    return api && index < api->modelCount ? Route{api, index} : Route{};
}

// Copy only complete fields. Older senders can omit a tail, and newer
// senders may have appended fields this runtime does not understand.
template<class T>
bool snapshot(T &out, const T *in, size_t required, std::initializer_list<size_t> optional = {}) {
    if (!in || in->structSize < required) return false;
    size_t bytes = required;
    for (auto end : optional)
        if (in->structSize >= end) bytes = end;
    // All destinations are freshly value-initialized, including the optional tail.
    std::memcpy(&out, in, bytes);
    out.structSize = sizeof(T);
    return true;
}

std::unique_ptr<Provider> readProvider(const MFXSwitchProviderAPI *api) {
    auto p = std::make_unique<Provider>();
    if (!snapshot<MFXSwitchProviderAPI>(*p, api, MFXSWITCH_FIELD_END(MFXSwitchProviderAPI, releaseState),
                  {MFXSWITCH_FIELD_END(MFXSwitchProviderAPI, interpolation),
                   MFXSWITCH_FIELD_END(MFXSwitchProviderAPI, denoising)}) ||
        p->abiVersion != MFXSWITCH_PROVIDER_ABI) return nullptr;
    if (p->interpolation) {
        auto &fg = p->fg;
        if (!snapshot(fg, p->interpolation, MFXSWITCH_FIELD_END(MFXSwitchInterpolationAPI, releaseState),
                      {MFXSWITCH_FIELD_END(MFXSwitchInterpolationAPI, presentation),
                       MFXSWITCH_FIELD_END(MFXSwitchInterpolationAPI, observeSystem)}) ||
            !fg.multiplier || !fg.encode || !fg.releaseState) return nullptr;
        if (fg.presentation) {
            auto &present = p->present;
            if (!snapshot(present, fg.presentation, MFXSWITCH_FIELD_END(MFXSwitchPresentation, reportStall)) ||
                !present.onPresent || !present.releaseTicket || !present.reportStall) return nullptr;
            fg.presentation = &present;
        }
        p->interpolation = &fg;
    }
    if (p->denoising) {
        if (!snapshot(p->dn, p->denoising, MFXSWITCH_FIELD_END(MFXSwitchDenoisingAPI, releaseState)) ||
            !p->dn.encode || !p->dn.releaseState) return nullptr;
        p->denoising = &p->dn;
    }
    if (!p->modelCount && !p->interpolation && !p->denoising) return nullptr;
    if (p->modelCount && (!p->getModel || !p->defaultModel || !p->encode || !p->releaseState)) return nullptr;
    std::set<std::string_view> ids;
    for (uint32_t i = 0; i < p->modelCount; ++i) {
        MFXSwitchProviderModel m{};
        if (!snapshot(m, p->getModel(i), MFXSWITCH_FIELD_END(MFXSwitchProviderModel, name),
                      {MFXSWITCH_FIELD_END(MFXSwitchProviderModel, derivedFrom)}) ||
            !m.identifier || !*m.identifier || !m.name || !*m.name ||
            !strcmp(m.identifier, MFXSWITCH_MODEL_SYSTEM) || !ids.insert(m.identifier).second) return nullptr;
        p->models.push_back({m.identifier, m.name, m.derivedFrom});
    }
    return p;
}

void rebuild() {
    auto &h = runtime();
    auto external = h.external.get(), bundled = h.bundled.get();
    h.fg.store(external && external->interpolation ? external->interpolation :
               bundled ? bundled->interpolation : nullptr);
    h.denoiser.store(external && external->denoising ? external->denoising :
                     bundled ? bundled->denoising : nullptr);
    h.catalog.clear();
    std::set<std::string_view> seen;
    for (auto api : {external, bundled}) {
        if (!api) continue;
        for (uint32_t i = 0; i < api->modelCount; ++i) {
            std::string_view id = api->models[i].identifier;
            // Provider entries win every exact ID collision in the combined picker.
            if (seen.insert(id).second) h.catalog.push_back({api, i});
        }
    }
    if (!h.choice) MFXSwitchSelectModel(MFXSWITCH_MODEL_DEFAULT);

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
    if (h.attempted) return false;
    h.attempted = true;
    if (!mfxruntime::claimRuntime()) return false;
#ifdef MFXSWITCH_BUNDLED_FSR4
    if (!h.bundled) h.bundled = readProvider(bundledFSR4());
#endif
    h.initialized = true;
    rebuild();
    return true;
}
}

bool MFXSwitchRegisterBundledModels(const MFXSwitchProviderAPI *api) {
    auto &h = runtime();
    if (h.attempted || h.bundled) return false;
    h.bundled = readProvider(api);
    return h.bundled != nullptr;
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
#ifdef MFXSWITCH_LAUNCHER
    // An empty injected copy has no hooks or deferred API. Leave the game
    // free to initialize its own runtime if it loads more code later.
    auto &h = runtime();
    if (!h.bundled && !h.external) {
        h.initialized = false;
        mfxruntime::releaseUnusedRuntime();
    }
#endif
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
    h.external = mfxruntime::openProvider(info, readProvider);
    h.loading = false;
    if (!h.external) return false;
    rebuild();
    return true;
}

#endif

MFXSwitchSource MFXSwitchGetModelSource(uint32_t index) {
    auto api = at(MFXSwitchSourceAutomatic, index).api;
    if (!api) return MFXSwitchSourceAutomatic;
    return api == runtime().external.get() ? MFXSwitchSourceProvider : MFXSwitchSourceBundled;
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
            auto api = h.external && h.external->modelCount ? h.external.get() : h.bundled.get();
            if (api && api->modelCount) next = {api, UINT32_MAX};
        } else identifier = "system";
    } else {
        for (uint32_t i = 0; i < MFXSwitchGetModelCountEx(source); ++i) {
            auto candidate = at(source, i);
            auto id = candidate.api->models[candidate.index].identifier;
            if (!strcmp(id, identifier)) {
                next = candidate;
                identifier = id;
                if (source == MFXSwitchSourceAutomatic)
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

const char *MFXSwitchGetSelectedModel() { return runtime().choice; }
MFXSwitchSource MFXSwitchGetSelectedModelSource() { return runtime().source; }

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
