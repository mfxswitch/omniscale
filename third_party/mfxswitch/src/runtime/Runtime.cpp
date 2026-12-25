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

#if !defined(MFXSWITCH_LAUNCHER) && !defined(MFXSWITCH_STANDALONE_PROVIDER)
// Present before any constructor executes, even with -dead_strip. No exported
// symbols or linker flags required in an executable linking this object.
__attribute__((used, section("__TEXT,__mfxhost")))
static const uint32_t runtimeMarker = MFXSWITCH_PROVIDER_ABI;
#endif

#ifdef MFXSWITCH_BUNDLED
const MFXSwitchProviderAPI *mfxswitchBundledProvider();
#endif

namespace {
using mfxruntime::Route;
using mfxruntime::Provider;
using Catalog = std::vector<Route>;

struct Runtime {
    bool attempted = false, initialized = false, loading = false;
    std::unique_ptr<Provider> bundled, external;
#if defined(MFXSWITCH_BUNDLED) || defined(MFXSWITCH_STANDALONE_PROVIDER)
    void (*install)() = mfxruntime::installHooks;
#else
    void (*install)() = nullptr;
#endif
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

bool hasTemporalCallbacks(const Provider *api) {
    return api && api->defaultModel && api->encode && api->releaseState;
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
                       MFXSWITCH_FIELD_END(MFXSwitchInterpolationAPI, observeSystem),
                       MFXSWITCH_FIELD_END(MFXSwitchInterpolationAPI, observeSystemEncode)}) ||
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
    if (!p->modelCount && !p->interpolation && !p->denoising && !hasTemporalCallbacks(p.get())) return nullptr;
    if (p->modelCount && (!p->getModel || !hasTemporalCallbacks(p.get()))) return nullptr;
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

    if (h.install && (h.bundled || h.external)) {
        static std::once_flag hooks;
        std::call_once(hooks, h.install);
    }
}

bool begin() {
    auto &h = runtime();
    if (h.attempted) return false;
    h.attempted = true;
#ifdef MFXSWITCH_BUNDLED
    if (!h.bundled) h.bundled = readProvider(mfxswitchBundledProvider());
    if (!h.bundled) h.install = nullptr;
#endif
    if (!mfxruntime::checkRuntimeOwnership(h.install != nullptr)) return false;
    h.initialized = true;
    rebuild();
    return true;
}
}

bool mfxruntime::registerBundled(const MFXSwitchProviderAPI *api, void (*install)()) {
    auto &h = runtime();
    if (h.attempted || h.bundled) return false;
    h.bundled = readProvider(api);
    if (!h.bundled) return false;
    h.install = install;
    return true;
}

#if defined(MFXSWITCH_STANDALONE_PROVIDER)
// Static games defer activation until provider selection and validation finish.
// The provider owns the rendering state and receives subsequent model changes.
mfxruntime::SelectModel mfxruntime::mfxswitch_start_provider_v1(const MFXSwitchProviderAPI *api, const char *choice) {
    if (choice && strcmp(choice, MFXSWITCH_MODEL_SYSTEM)) return nullptr;
    auto provider = readProvider(api);
    if (!provider || !begin()) return nullptr;
    auto &h = runtime();
    h.external = std::move(provider);
    // Before loading a provider a modeless client can select only default or system.
    if (choice) MFXSwitchSelectModel(MFXSWITCH_MODEL_SYSTEM);
    rebuild();
    return MFXSwitchSelectModel;
}

bool mfxruntime::startStandalone(const char *directory) {
    return mfxswitch_start_provider_v1(mfxswitch_get_provider(MFXSWITCH_PROVIDER_ABI, directory), nullptr) != nullptr;
}
#elif TARGET_OS_IOS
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
    h.external = mfxruntime::openProvider(info, readProvider, !h.bundled, h.choice);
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
            // Preserve the bundled default when only it has listed models.
            // With no listed models a manager can still route private modes.
            for (auto api : {h.external.get(), h.bundled.get()}) {
                if (hasTemporalCallbacks(api) && (api->modelCount || h.catalog.empty())) {
                    next = {api, UINT32_MAX};
                    break;
                }
            }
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
    if (h.external && h.external->selectModel && !h.external->selectModel(identifier)) return false;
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
