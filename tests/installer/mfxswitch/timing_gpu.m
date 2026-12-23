// SPDX-License-Identifier: MIT
#import "../../../hook/fsr4_activity.h"
#include <assert.h>
#include <math.h>
#include <unistd.h>

// Delay each event response so excluding a wait is obvious even on a busy GPU.
static void handoff(id<MTLCommandBuffer> cb, id<MTLSharedEvent> event,
                    MTLSharedEventListener *listener, uint64_t value) {
    [event notifyListener:listener atValue:value block:^(id<MTLSharedEvent> e, uint64_t v) {
        usleep(10000);
        e.signaledValue = v + 1;
    }];
    [cb encodeSignalEvent:event value:value];
    [cb encodeWaitForEvent:event value:value + 1];
}

int main(void) {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        assert(device);
        id<MTLCommandQueue> queue = [device newCommandQueue];
        id<MTLLibrary> lib = [device newLibraryWithSource:
            @"#include <metal_stdlib>\nkernel void set_value(device uint *out [[buffer(0)]]) { *out = 42; }"
            options:nil error:NULL];
        id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:
            [lib newFunctionWithName:@"set_value"] error:NULL];
        assert(pipeline);
        id<MTLBuffer> buffer = [device newBufferWithLength:4 options:MTLResourceStorageModeShared];
        MTLSharedEventListener *listener = [MTLSharedEventListener new];
        FSR4Sampler *sample = fsr4_sampler(device);
        assert(sample->samples);
        for (int run = 0; run < 3; ++run) {
            BOOL dedicated = run == 0, eventsOnly = run == 2;
            id<MTLCommandBuffer> cb = [queue commandBuffer];
            id<MTLSharedEvent> event = [device newSharedEvent];
            FSR4TimedCommands *timed = [FSR4TimedCommands new];
            timed.target = cb;
            timed.samples = sample->samples;
            sample->cost = 0;
            atomic_store(&sample->busy, true);
            [device sampleTimestamps:&sample->cpuStart gpuTimestamp:&sample->gpuStart];
            if (!dedicated) {
                id<MTLBlitCommandEncoder> before = [cb blitCommandEncoder];
                [before fillBuffer:buffer range:NSMakeRange(0,4) value:0];
                [before endEncoding];
                handoff(cb,event,listener,1); // Game work before upscaling.
            }
            if (!eventsOnly) {
                id<MTLComputeCommandEncoder> compute = [timed computeCommandEncoder];
                [compute setComputePipelineState:pipeline];
                [compute setBuffer:buffer offset:0 atIndex:0];
                [compute dispatchThreadgroups:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];
                [compute endEncoding];
            }
            handoff((id)timed,event,listener,3);
            handoff((id)timed,event,listener,5);
            if (!eventsOnly) {
                id<MTLBlitCommandEncoder> blit = [timed blitCommandEncoder];
                [blit fillBuffer:buffer range:NSMakeRange(0,4) value:7];
                [blit endEncoding];
            }
            fsr4_finish_sample(sample,timed);
            assert(timed.count == 4 && !timed.invalid);
            if (!dedicated) {
                handoff(cb,event,listener,7); // Game work after upscaling.
                id<MTLBuffer> other = [device newBufferWithLength:4 options:MTLResourceStorageModeShared];
                id<MTLBlitCommandEncoder> after = [cb blitCommandEncoder];
                [after fillBuffer:other range:NSMakeRange(0,4) value:7];
                [after endEncoding];
            }
            [cb commit];
            [cb waitUntilCompleted];
            assert(cb.status == MTLCommandBufferStatusCompleted && !atomic_load(&sample->busy));
            if (!eventsOnly) assert(*(uint32_t *)buffer.contents == 0x07070707);
            double whole = (cb.GPUEndTime - cb.GPUStartTime) * 1000;
            double measured = sample->cost / 1e6;
            fprintf(stderr, "%s: %.3f ms in %.3f ms buffer\n", eventsOnly ? "events only" : "compute + events + blit",
                    measured, whole);
            assert(measured >= 18);
            if (dedicated) assert(fabs(measured - whole) < 1);
            else assert(whole - measured >= 15);
        }
    }
}
