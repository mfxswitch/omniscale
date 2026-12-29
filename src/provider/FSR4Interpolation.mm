// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchProvider.h"
#include "../common/fsr4_fg_settings.h"
#include "../../hook/fsr4_channels.h"
#include <algorithm>
#include <atomic>
#include <mutex>
#include <vector>
#include "FrameGeneratorPlugin.h"

extern "C" id fsr4_fg_monitor(void);
extern "C" id fsr4_fg_begin(id, id, id, bool);
extern "C" void fsr4_fg_end(id, id, id, unsigned);
extern "C" void fsr4_provider_native_fg(void);

namespace {
// The settings timer and GPU callbacks can still run while the process exits.
// Keep everything they touch alive instead of running destructors under them.
auto &transition = *new std::mutex;
dispatch_source_t timer;
std::atomic<const MFXSwitchFrameGenerator *> generator{nullptr};
std::atomic<uint32_t> factor{1};
// Set once the loaded ANR build supports 3x. Its image stays mapped.
std::atomic<const MFXSwitchInterpolationAPI *> anr{nullptr};
bool anrSelected = false;
fsr4_fg::Generator anrImage;
auto &selection = *new std::string;

// Settings, plugin loading and prepare all run here, never on the render thread.
dispatch_queue_t worker;

// What the game's stream uses now, and which setups the active plugin accepted.
// Guarded by transition.
enum class Readiness { Pending, Ready, Refused };
struct Setup {
    id device;
    MFXSwitchFrameGeneratorSetup value;
    bool operator==(const Setup &other) const { return !memcmp(&value, &other.value, sizeof(value)); }
};
auto &latest = *new Setup{};
auto &prepared = *new std::vector<std::pair<Setup, Readiness>>;

Setup describe(const MFXSwitchInterpolationFrame *frame) {
    auto fg = (__bridge id<MTLFXFrameInterpolatorBase>)frame->interpolator;
    Setup setup;
    setup.device = (__bridge id)frame->device;
    auto &v = setup.value;
    memset(&v, 0, sizeof(v)); // compared byte by byte
    v.structSize = sizeof(v);
    v.device = frame->device;
    v.outputWidth = uint32_t(fg.outputWidth);
    v.outputHeight = uint32_t(fg.outputHeight);
    v.colorFormat = uint32_t(fg.colorTexture.pixelFormat);
    v.depthFormat = uint32_t(fg.depthTexture.pixelFormat);
    v.motionFormat = uint32_t(fg.motionTexture.pixelFormat);
    v.outputFormat = uint32_t(fg.outputTexture.pixelFormat);
    v.metal4 = frame->metal4;
    return setup;
}

Readiness prepare(const MFXSwitchFrameGenerator *plugin, const Setup &setup) {
    @autoreleasepool { return plugin->prepare(&setup.value) ? Readiness::Ready : Readiness::Refused; }
}

// Caller holds transition. The first frame of a new setup starts its preparation
// and MetalFX covers until it finishes.
Readiness readiness(const MFXSwitchFrameGenerator *plugin, const Setup &setup) {
    if (!fsr4_fg::prepares(plugin)) return Readiness::Ready;
    for (const auto &entry : prepared) if (entry.first == setup) return entry.second;
    if (prepared.size() == 16) prepared.erase(prepared.begin()); // a resized window
    prepared.emplace_back(setup, Readiness::Pending);
    const Setup requested = setup; // a block would capture the reference
    dispatch_async(worker, ^{
        auto find = [&] {
            return std::find_if(prepared.begin(), prepared.end(), [&](const auto &entry) { return entry.first == requested; });
        };
        {
            std::lock_guard guard(transition);
            auto entry = find();
            if (generator.load() != plugin || entry == prepared.end() || entry->second != Readiness::Pending) return;
            // The game moved on. Ask again if it returns to this setup.
            if (!(latest == requested)) { prepared.erase(entry); return; }
        }
        const auto result = prepare(plugin, requested);
        std::lock_guard guard(transition);
        // Only this queue changes the plugin, so the list still belongs to it.
        if (auto entry = find(); entry != prepared.end()) entry->second = result;
    });
    return Readiness::Pending;
}

struct Choice {
    std::string key, name;
    uint32_t wanted;
    bool anr;
};
Choice read_choice(const std::string &path, const std::string &link) {
    auto saved = fsr4_fg::read_settings(path);
    Choice next;
    next.anr = saved.valid && saved.mode != fsr4_fg::Mode::MetalFX;
    // Keep the requested mode on disk. ANR activates once its plugin is assembled.
    next.key = next.anr ? fsr4_fg::anr_key(link) : saved.valid ? saved.generator : std::string{};
    next.wanted = next.key.empty() ? 1 : next.anr ? uint32_t(fsr4_fg::multiplier(saved.mode)) : 2;
    next.name = next.key + ":" + std::to_string(next.wanted) + (next.anr ? ":anr" : "");
    return next;
}

// Runs at startup, then only on the worker.
void refresh(const std::string &path, const std::string &link) {
    const auto next = read_choice(path, link);
    if (next.name == selection) return;
    // Loading can call arbitrary initializers. Never hold transition across dlopen.
    NSString *root = [NSHomeDirectory() stringByAppendingPathComponent:@FSR4_SUPPORT_PATH];
    fsr4_fg::Generator image;
    if (next.anr && !next.key.empty()) {
        // Presentation tickets belong to one image. A running game keeps the
        // build it loaded, and the next launch uses a new import.
        if (!anrImage.api) anrImage = fsr4_fg::load_generator(root, next.key, true);
        image = anrImage;
    } else if (!next.key.empty()) {
        image = fsr4_fg::load_generator(root, next.key);
    }
    // The current generator keeps drawing while the next one gets ready.
    const bool replaced = image.api != generator.load();
    std::vector<std::pair<Setup, Readiness>> ready;
    if (replaced && image.api && fsr4_fg::prepares(image.api)) {
        Setup setup;
        {
            std::lock_guard guard(transition);
            setup = latest;
        }
        if (setup.device) {
            ready.emplace_back(setup, prepare(image.api, setup));
            // The user may have chosen something else in the meantime.
            if (read_choice(path, link).name != next.name) return;
        }
    }
    std::lock_guard guard(transition);
    selection = next.name;
    if (replaced) prepared = std::move(ready);
    const auto record = image.select ? image.select(OMNISCALE_ANR_VERSION, next.wanted) : nullptr;
    if (!image.select && anrImage.select) anrImage.select(OMNISCALE_ANR_VERSION, 1);
    if (record) anr.store(record);
    anrSelected = image.api && next.anr;
    generator.store(image.api);
    // Without a matching private interface, ANR is an ordinary 2x generator.
    factor.store(!image.api ? 1 : record && record->presentation ? next.wanted : 2);
}

// Keep native timing independent from ANR history. A new ANR stream
// detaches this monitor so a late GPU completion cannot cross modes.
char nativeMonitorKey;
void observeSystemEncode(const MFXSwitchInterpolationFrame *frame,
                         void (*original)(void *, void *), void *context) {
    {
        // Remember the setup, so a generator chosen later is ready before it starts.
        const auto setup = describe(frame);
        std::lock_guard guard(transition);
        latest = setup;
    }
    id fg = (__bridge id)frame->interpolator;
    id command = (__bridge id)frame->commandBuffer;
    id monitor = objc_getAssociatedObject(fg, &nativeMonitorKey);
    if (!monitor) {
        monitor = fsr4_fg_monitor();
        objc_setAssociatedObject(fg, &nativeMonitorKey, monitor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id sampled = fsr4_fg_begin(monitor, command, (__bridge id)frame->device, frame->metal4);
    original(context, (__bridge void *)sampled);
    fsr4_fg_end(monitor, command, sampled, 1);
}

struct Stream {
    id device;
    id monitor;
    const MFXSwitchFrameGenerator *plugin;
    void *pluginState = nullptr;
    ~Stream() { if (pluginState) plugin->releaseState(pluginState); }
};

MFXSwitchInterpolationResult encode(const MFXSwitchInterpolationFrame *frame, void **state) {
    if (!frame || frame->structSize < MFXSWITCH_FIELD_END(MFXSwitchInterpolationFrame, extraPresentation) || !state || !frame->device ||
        !frame->interpolator || !frame->commandBuffer) return MFXSwitchUseSystem;
    const auto setup = describe(frame);
    std::lock_guard guard(transition);
    latest = setup;
    auto plugin = generator.load();
    if (*state && static_cast<Stream *>(*state)->plugin != plugin) {
        delete static_cast<Stream *>(*state);
        *state = nullptr;
    }
    // A manager change between the runtime query and encode must never submit
    // a third frame without the presentation hooks installed.
    if (!plugin || (factor.load() == 3 && !frame->extraPresentation)) return MFXSwitchUseSystem;
    if (!*state) {
        objc_setAssociatedObject((__bridge id)frame->interpolator, &nativeMonitorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        *state = new Stream{(__bridge id)frame->device, fsr4_fg_monitor(), plugin};
    }
    auto stream = static_cast<Stream *>(*state);
    id command = (__bridge id)frame->commandBuffer;
    id sampled = fsr4_fg_begin(stream->monitor, command, stream->device, frame->metal4);
    const auto ready = readiness(plugin, setup);
    MFXSwitchFrameGeneratorFrame input{};
    input.structSize = sizeof(input);
    input.device = frame->device;
    input.interpolator = frame->interpolator;
    input.commandBuffer = (__bridge void *)sampled;
    input.metal4 = frame->metal4;
    input.distortion = frame->distortion;
    input.reset = frame->reset || !stream->pluginState;
    if (anrSelected) input.reserved[0] = frame->extraPresentation;
    auto result = ready == Readiness::Ready ? plugin->encode(&input, &stream->pluginState) : MFXSwitchUseSystem;
    const auto record = anrSelected ? anr.load() : nullptr;
    unsigned source = result == MFXSwitchPriming || ready == Readiness::Pending ? 0 : result != MFXSwitchGenerated ? 4 :
        !anrSelected ? 5 : record && record->multiplier() == 3 ? 3 : 2;
    fsr4_fg_end(stream->monitor, command, sampled, source);
    return result;
}

// Forward to the image that issued the ticket, even after a mode change.
const MFXSwitchPresentation presentation = {
    sizeof(presentation),
    [](void *device, void **texture, double *step, uint64_t *ticket) {
        auto record = anr.load();
        return record ? record->presentation->onPresent(device, texture, step, ticket) : 0;
    },
    [](uint64_t ticket, int presented) { if (auto record = anr.load()) record->presentation->releaseTicket(ticket, presented); },
    [](void *device, double seconds) { if (auto record = anr.load()) record->presentation->reportStall(device, seconds); }
};
}

const MFXSwitchInterpolationAPI *fsr4_provider_interpolation(const char *directory) {
    @autoreleasepool {
        NSString *manifest = [[NSString stringWithUTF8String:directory] stringByAppendingPathComponent:@"manifest.json"];
        NSData *data = [NSData dataWithContentsOfFile:manifest];
        id info = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![info isKindOfClass:NSDictionary.class] || ![info[@"overrides"] isKindOfClass:NSArray.class] ||
            ![info[@"overrides"] containsObject:@"frame-generation"]) return nullptr;
        NSString *support = [NSHomeDirectory() stringByAppendingPathComponent:@FSR4_SUPPORT_PATH];
        static const auto &link = *new std::string([support stringByAppendingPathComponent:@"FrameGenerators/" OMNISCALE_ANR_LINK].fileSystemRepresentation);
        static const auto &path = *new std::string(fsr4_fg::settings_path(support.fileSystemRepresentation, nullptr));
        worker = dispatch_queue_create("org.omniscale.frame-generation",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        refresh(path, link);
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, worker);
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC),
                                  500 * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(timer, ^{ @autoreleasepool { refresh(path, link); } });
        dispatch_resume(timer);
        static const MFXSwitchInterpolationAPI api = {
            sizeof(api), [] { return factor.load(); }, encode,
            [](void *state) { delete static_cast<Stream *>(state); }, &presentation, fsr4_provider_native_fg, observeSystemEncode
        };
        return &api;
    }
}
