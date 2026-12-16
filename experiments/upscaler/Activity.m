// SPDX-License-Identifier: MIT
// Keep the existing manager's activity reporting outside the plugin ABI.
#define FSR4_PLUGIN_ACTIVITY 1
#define Fsr4OwnerLifetime SpikeOwnerLifetime
#define FSR4FGMonitor SpikeFGMonitor
#define FSR4Sampler SpikeSampler
#define FSR4TimedCommands SpikeTimedCommands
// The record carries metrics only. The plugin releases its own live owner.
#define fsr4_release_live_owner spike_record_cleanup
#import "../../hook/fsr4_temporal_bridge.h"
void spike_record_cleanup(void *device, void *owner) {}
#import "Plugin.h"

void spike_start(void) {
    start_activity();
    watch_global_mode([NSHomeDirectory() stringByAppendingPathComponent:
                       @"Library/Application Support/fsr4-native-macos"], @"fullRG");
    announce_activity();
}

const char *spike_selection(void) {
    switch (atomic_load(&requestedMode)) {
        case ModeLite: case ModeLiteRG: return "fsr.4.1.2.rg";
        case ModeFull: case ModeFullRG: return "fsr.4.1.1.rg";
        default: return NULL;
    }
}

@interface SpikeStream : NSObject {
@public
    Fsr4OwnerLifetime *record;
    void *pluginState;
    const UpscalerV1 *api;
}
@end
@implementation SpikeStream
- (void)dealloc {
    if (pluginState) api->releaseState(pluginState);
}
@end

void spike_release(void *state) { (void)CFBridgingRelease(state); }

bool spike_encode(const UpscalerV1 *api, const MFXSwitchTemporalFrame *frame, void **state) {
    if (!state || !frame || frame->structSize < MFXSWITCH_FIELD_END(MFXSwitchTemporalFrame, reset))
        return false;
    SpikeStream *stream = (__bridge SpikeStream *)*state;
    if (!stream) {
        stream = [SpikeStream new];
        stream->api = api;
        stream->record = [Fsr4OwnerLifetime new];
        *state = (__bridge_retained void *)stream;
    }
    if (stream->api != api) return false;
    FSR4TimedCommands *sample = nil;
    MFXSwitchTemporalFrame timed = {0};
    if (activity && !frame->metal4) {
        id<MTLCommandBuffer> buffer = (__bridge id)frame->commandBuffer;
        if (!stream->record->sampler) stream->record->sampler = fsr4_sampler(buffer.device);
        sample = begin_sample(stream->record->sampler, buffer);
        if (sample) {
            memcpy(&timed, frame, MIN(sizeof(timed), frame->structSize));
            timed.structSize = MIN(sizeof(timed), frame->structSize);
            timed.commandBuffer = (__bridge void *)sample;
        }
    }
    bool encoded = api->encode(sample ? &timed : frame, &stream->pluginState);
    if (sample) fsr4_finish_sample(stream->record->sampler, sample);
    if (activity) {
        id<MTLFXTemporalScaler> scaler = (__bridge id)frame->scaler;
        uint64_t w = scaler.inputContentWidth ?: scaler.inputWidth;
        uint64_t h = scaler.inputContentHeight ?: scaler.inputHeight;
        stream->record->input.dimensions = w | (h << 16) | ((uint64_t)scaler.outputWidth << 32)
            | ((uint64_t)scaler.outputHeight << 48);
        stream->record->fallback = !encoded;
        // Report the actual encoder, even when a game overrides the picker.
        uint64_t profile = !encoded ? 0 : !strcmp(api->modelID, "fsr.4.1.2.rg") ? ModeLiteRG : ModeFullRG;
        __atomic_store_n(&activity->encodedProfile, profile, __ATOMIC_RELAXED);
        report_activity(stream->record);
    }
    return encoded;
}
