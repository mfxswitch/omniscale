// SPDX-License-Identifier: MIT
#import "../../third_party/mfxswitch/src/runtime/MFXSwitchPlugin.h"
#define FSR4_PROVIDER_PLUGINS 1
#define FSR4_PLUGIN_ACTIVITY 1
// Private ObjC classes still occupy a process-wide namespace.
#define Fsr4OwnerLifetime FSR4ProviderOwnerLifetime
#define FSR4FGMonitor FSR4ProviderFGMonitor
#define FSR4Sampler FSR4ProviderSampler
#define FSR4TimedCommands FSR4ProviderTimedCommands
#import "../../hook/fsr4_variants.h"

void fsr4_provider_start(void) {
    @autoreleasepool {
        start_activity();
        NSString *directory = [NSHomeDirectory() stringByAppendingPathComponent:
                               @"Library/Application Support/fsr4-native-macos"];
        watch_global_mode(directory, @"lite");
        announce_activity();
    }
}

int fsr4_provider_mode(void) {
    return atomic_load(&requestedMode);
}

bool fsr4_provider_encode(int profile, const MFXSwitchTemporalFrame *frame, void **state) {
    id<MTLFXTemporalScaler> scaler = (__bridge id)frame->scaler;
    id command = (__bridge id)frame->commandBuffer;
    id<MTLDevice> device = scaler.colorTexture.device;
    if (!device) return false;
    Fsr4OwnerLifetime *owner = (__bridge Fsr4OwnerLifetime *)*state;
    if (!owner) {
        owner = make_lifetime(scaler, (__bridge id)frame->descriptor, device);
        if (profile < 0 && !frame->metal4) owner.descriptor = (__bridge id)frame->descriptor;
        *state = (__bridge_retained void *)owner;
    }
    BOOL changed = owner->mode != profile;
    if (profile >= 0) fsr4_live_select_global_profile(profile);
    else if (changed) switch_mode(scaler, owner, (UpscalerMode)profile);
    // The provider never intercepts Metal 4 queue commits.
    FSR4TimedCommands *sample = nil;
    if (activity && !frame->metal4) {
        if (!owner->sampler) owner->sampler = fsr4_sampler(device);
        sample = begin_sample(owner->sampler, command);
    }
    id buffer = sample ?: command;
    bool encoded = true;
    if (profile >= 0) {
        encoded = fsr4_replace_encode(scaler, buffer, owner, frame->reset);
        owner->fallback = !encoded;
    } else {
        BOOL reset = frame->reset || changed;
        if (owner.alternate && !prepare_alternate(scaler, owner, reset)) {
            owner.alternate = nil;
            owner->fallback = YES;
            reset = YES;
        }
        if (owner.alternate) [owner.alternate encodeToCommandBuffer:buffer];
        else frame->encodeSystem(frame->context, (__bridge void *)buffer, reset);
        NSUInteger rw = scaler.inputContentWidth ?: scaler.inputWidth;
        NSUInteger rh = scaler.inputContentHeight ?: scaler.inputHeight;
        owner->input.dimensions = rw | (rh << 16) | (scaler.outputWidth << 32) | (scaler.outputHeight << 48);
    }
    if (sample) fsr4_finish_sample(owner->sampler, sample);
    if (activity) {
        __atomic_store_n(&activity->encodedProfile, profile > 0 ? profile : 0, __ATOMIC_RELAXED);
        report_activity(owner);
    }
    return encoded;
}

// Use the same retained-object lifetime for both routes. The Runtime always
// releases the old route before handing a new model its first frame.
@interface FSR4ProviderPluginOwner : Fsr4OwnerLifetime {
@public
    const MFXSwitchUpscalerAPI *api;
    void *stream;
}
@end
@implementation FSR4ProviderPluginOwner
- (void)dealloc {
    if (stream) api->releaseState(stream);
}
@end

bool fsr4_plugin_encode(const MFXSwitchUpscalerAPI *api, int profile, const MFXSwitchTemporalFrame *frame, void **state) {
    FSR4ProviderPluginOwner *owner = (__bridge FSR4ProviderPluginOwner *)*state;
    if (!owner) {
        owner = [FSR4ProviderPluginOwner new];
        owner->api = api;
        *state = (__bridge_retained void *)owner;
    }
    if (owner->api != api) return false;
    // The managed system callback belongs to the provider alone.
    MFXSwitchTemporalFrame input = {sizeof(input), frame->descriptor, frame->scaler,
                                    frame->commandBuffer, frame->metal4, frame->reset, NULL, NULL};
    FSR4TimedCommands *sample = nil;
    if (activity && !frame->metal4) {
        id<MTLCommandBuffer> command = (__bridge id)frame->commandBuffer;
        if (!owner->sampler) owner->sampler = fsr4_sampler(command.device);
        sample = begin_sample(owner->sampler, command);
        if (sample) input.commandBuffer = (__bridge void *)sample;
    }
    bool encoded = api->encode(&input, &owner->stream);
    if (sample) fsr4_finish_sample(owner->sampler, sample);
    if (activity) {
        id<MTLFXTemporalScaler> scaler = (__bridge id)frame->scaler;
        uint64_t w = scaler.inputContentWidth ?: scaler.inputWidth;
        uint64_t h = scaler.inputContentHeight ?: scaler.inputHeight;
        owner->input.dimensions = w | (h << 16) | ((uint64_t)scaler.outputWidth << 32)
            | ((uint64_t)scaler.outputHeight << 48);
        owner->fallback = !encoded;
        __atomic_store_n(&activity->encodedProfile, 1000 + profile, __ATOMIC_RELAXED);
        report_activity(owner);
    }
    return encoded;
}

void fsr4_provider_release(void *state) {
    // The runtime calls this on a route change, failed encode or scaler teardown.
    // Fsr4OwnerLifetime's dealloc retires the live view and its history.
    (void)CFBridgingRelease(state);
}

void fsr4_provider_native_fg(void) {
    if (!activity) return;
    __atomic_store_n(&activity->fgGpuNs, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&activity->fgSource, 1, __ATOMIC_RELAXED);
    __atomic_store_n(&activity->fgTimestamp, clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW), __ATOMIC_RELEASE);
}
