// SPDX-License-Identifier: MIT
#pragma once
#import <Metal/Metal.h>
#import <stdatomic.h>

// One trailing second per scaler. An isolated transition or pause must not
// turn the tail of a stable run into a new half-rate FPS reading.
typedef struct {
    uint64_t time[512], last, published, frameNs, gpuNs;
    unsigned start, count;
    struct { uint64_t time, cost; } samples[64];
    unsigned next;
} FSR4Window;

static inline void fsr4_window_add(FSR4Window *w, uint64_t now, uint64_t gpuTime, uint64_t cost) {
    const uint64_t second = 1000000000;
    const uint64_t gap = now - w->last;
    if (w->last && gap > 100000000 && (gap >= second || gap > (w->frameNs ? 5 * w->frameNs : 250000000))) {
        w->count = w->start = 0;
        if (gap >= second) w->frameNs = w->gpuNs = 0;
    }
    w->last = now;
    if (w->count == 512) { w->start = (w->start + 1) % 512; --w->count; }
    w->time[(w->start + w->count++) % 512] = now;
    while (w->count > 2 && now - w->time[(w->start + 1) % 512] >= second) {
        w->start = (w->start + 1) % 512;
        --w->count;
    }
    if (cost && gpuTime) {
        w->samples[w->next].time = gpuTime;
        w->samples[w->next].cost = cost;
        w->next = (w->next + 1) % 64;
    }
    uint64_t first = w->time[w->start];
    if (now - first < second / 2 || w->count < 2) return;
    w->frameNs = (now - first) / (w->count - 1);
    uint64_t sum = 0, n = 0;
    for (unsigned i = 0; i < 64; ++i) {
        if (w->samples[i].time >= first && w->samples[i].time <= now && w->samples[i].cost) {
            sum += w->samples[i].cost;
            ++n;
        }
    }
    w->gpuNs = n ? sum / n : 0;
}

// Only wrap a sampled classic encode. Forward all unrelated command buffer
// operations to the game's buffer. Preserve any existing counter attachments.
@interface FSR4TimedCommands : NSObject
@property(nonatomic,strong) id<MTLCommandBuffer> target;
@property(nonatomic,strong) id<MTLCounterSampleBuffer> samples;
@property(nonatomic) NSUInteger count;
@property(nonatomic) BOOL invalid;
@property(nonatomic) BOOL trailingWait;
@property(nonatomic,strong) id<MTLBuffer> marker;
@end
@implementation FSR4TimedCommands
- (id)forwardingTargetForSelector:(SEL)sel { return _target; }
- (BOOL)respondsToSelector:(SEL)sel { return [super respondsToSelector:sel] || [_target respondsToSelector:sel]; }
- (BOOL)conformsToProtocol:(Protocol *)protocol { return [_target conformsToProtocol:protocol]; }
- (id<MTLComputeCommandEncoder>)computeCommandEncoderWithDescriptor:(MTLComputePassDescriptor *)descriptor {
    if (_count + 2 > _samples.sampleCount || descriptor.sampleBufferAttachments[0].sampleBuffer) {
        _invalid = YES;
        return [_target computeCommandEncoderWithDescriptor:descriptor];
    }
    _trailingWait = NO;
    MTLComputePassDescriptor *pass = [descriptor copy];
    MTLComputePassSampleBufferAttachmentDescriptor *a = pass.sampleBufferAttachments[0];
    a.sampleBuffer = _samples;
    a.startOfEncoderSampleIndex = _count++;
    a.endOfEncoderSampleIndex = _count++;
    return [_target computeCommandEncoderWithDescriptor:pass];
}
- (id<MTLComputeCommandEncoder>)computeCommandEncoder {
    return [self computeCommandEncoderWithDescriptor:[MTLComputePassDescriptor computePassDescriptor]];
}
- (id<MTLComputeCommandEncoder>)computeCommandEncoderWithDispatchType:(MTLDispatchType)type {
    MTLComputePassDescriptor *pass = [MTLComputePassDescriptor computePassDescriptor];
    pass.dispatchType = type;
    return [self computeCommandEncoderWithDescriptor:pass];
}
- (id<MTLBlitCommandEncoder>)blitCommandEncoderWithDescriptor:(MTLBlitPassDescriptor *)descriptor {
    if (_count + 2 > _samples.sampleCount || descriptor.sampleBufferAttachments[0].sampleBuffer) {
        _invalid = YES;
        return [_target blitCommandEncoderWithDescriptor:descriptor];
    }
    _trailingWait = NO;
    MTLBlitPassDescriptor *pass = [descriptor copy];
    MTLBlitPassSampleBufferAttachmentDescriptor *a = pass.sampleBufferAttachments[0];
    a.sampleBuffer = _samples;
    a.startOfEncoderSampleIndex = _count++;
    a.endOfEncoderSampleIndex = _count++;
    return [_target blitCommandEncoderWithDescriptor:pass];
}
- (id<MTLBlitCommandEncoder>)blitCommandEncoder {
    return [self blitCommandEncoderWithDescriptor:[MTLBlitPassDescriptor blitPassDescriptor]];
}

// Events have no counter attachments. A leading handoff or a trailing wait
// needs a timestamp outside it. Interior events already sit between passes.
- (void)markBoundary {
    if (_invalid) return;
    if (!_marker) _marker = [_target.device newBufferWithLength:4 options:MTLResourceStorageModePrivate];
    if (!_marker) { _invalid = YES; return; }
    id<MTLBlitCommandEncoder> encoder = [self blitCommandEncoder];
    if (!encoder) { _invalid = YES; return; }
    [encoder fillBuffer:_marker range:NSMakeRange(0,4) value:0];
    [encoder endEncoding];
}
- (void)encodeSignalEvent:(id<MTLEvent>)event value:(uint64_t)value {
    if (!_count) [self markBoundary];
    [_target encodeSignalEvent:event value:value];
}
- (void)encodeWaitForEvent:(id<MTLEvent>)event value:(uint64_t)value {
    if (!_count) [self markBoundary];
    [_target encodeWaitForEvent:event value:value];
    _trailingWait = YES;
}
@end

// The completion block retains only the sampler. It never waits for the GPU,
// touches the activity mapping or retains the game scaler.
@interface FSR4Sampler : NSObject {
@public
    _Atomic(bool) busy;
    uint64_t time, cost, cpuStart, gpuStart;
    id<MTLCounterSampleBuffer> samples;
    id<MTLBuffer> marker;
}
@end
@implementation FSR4Sampler
@end

static FSR4Sampler *fsr4_sampler(id<MTLDevice> device) {
    FSR4Sampler *sampler = [FSR4Sampler new];
    if (![device supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) return sampler;
    for (id<MTLCounterSet> set in device.counterSets) {
        if (![set.name isEqual:MTLCommonCounterSetTimestamp]) continue;
        MTLCounterSampleBufferDescriptor *d = [MTLCounterSampleBufferDescriptor new];
        d.counterSet = set;
        // Two timestamps per compute or blit pass. Discard partial samples.
        d.sampleCount = 2 * 256;
        d.storageMode = MTLStorageModeShared;
        sampler->samples = [device newCounterSampleBufferWithDescriptor:d error:NULL];
        break;
    }
    return sampler;
}

static void fsr4_finish_sample(FSR4Sampler *sampler, FSR4TimedCommands *commands) {
    if (commands.trailingWait) [commands markBoundary];
    // Reuse the marker and keep it alive on unretained command buffers.
    sampler->marker = commands.marker;
    const NSUInteger n = commands.count;
    const BOOL invalid = commands.invalid;
    if (!n) { atomic_store(&sampler->busy, false); return; }
    [commands.target addCompletedHandler:^(id<MTLCommandBuffer> cb) {
        @try {
            if (invalid || cb.status != MTLCommandBufferStatusCompleted) return;
            uint64_t cpu, gpu;
            [cb.device sampleTimestamps:&cpu gpuTimestamp:&gpu];
            if (gpu <= sampler->gpuStart || cpu <= sampler->cpuStart) return;
            NSData *data = [sampler->samples resolveCounterRange:NSMakeRange(0,n)];
            if (data.length != n * sizeof(MTLCounterResultTimestamp)) return;
            const MTLCounterResultTimestamp *v = data.bytes;
            // Measure the GPU span, including synchronization with work on
            // other queues. The game can encode unrelated work on either side.
            uint64_t start = UINT64_MAX, end = 0;
            for (NSUInteger i = 0; i < n; i += 2) {
                uint64_t a = v[i].timestamp, b = v[i+1].timestamp;
                if (!a || b < a || b == MTLCounterErrorValue) return;
                start = MIN(start,a);
                end = MAX(end,b);
            }
            double ns = (double)(end - start) * (cpu - sampler->cpuStart) / (gpu - sampler->gpuStart);
            if (ns > 0 && ns < 1e9) sampler->cost = (uint64_t)ns;
        } @finally {
            atomic_store(&sampler->busy, false);
        }
    }];
}
