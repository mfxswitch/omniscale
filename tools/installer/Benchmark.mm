// SPDX-License-Identifier: MIT
// One model and resolution per process. Never install hooks or fall back to MetalFX.
#import "../../hook/fsr4_temporal.h"
#include "../../src/provider/FSR4Plugins.h"
#include "../bench/bench_gpu.h"

using namespace bench;

static double measure(const MFXSwitchUpscalerAPI *api, unsigned height, NSString *variant = nil) {
    id<MTLDevice> device;
    auto queue = device_queue(device, (MTLGPUFamily)0, "Metal unavailable");
    unsigned width = height * 16 / 9;
    auto d = [MTLFXTemporalScalerDescriptor new];
    d.inputWidth = width / 2; d.inputHeight = height / 2;
    d.outputWidth = width; d.outputHeight = height;
    d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatRGBA16Float;
    d.motionTextureFormat = MTLPixelFormatRG16Float;
    d.depthTextureFormat = MTLPixelFormatR32Float;
    d.autoExposureEnabled = NO;
    if (variant) d.requiresSynchronousInitialization = YES;
    auto scaler = variant && ![variant isEqualToString:@"system"]
        ? fsr4_temporal(variant, device, d) : [d newTemporalScalerWithDevice:device];
    require(scaler != nil, "Cannot create temporal scaler");
    auto in = inputs(device, width / 2, height / 2, 123, false);
    auto td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:d.outputTextureFormat
                 width:width height:height mipmapped:NO];
    td.storageMode = MTLStorageModePrivate;
    td.usage = scaler.outputTextureUsage | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    auto output = [device newTextureWithDescriptor:td];
    require(output != nil, "Output allocation failed");
    scaler.inputContentWidth = width / 2; scaler.inputContentHeight = height / 2;
    scaler.colorTexture = in.color; scaler.depthTexture = in.depth;
    scaler.motionTexture = in.motion; scaler.outputTexture = output;
    scaler.motionVectorScaleX = 1; scaler.motionVectorScaleY = 1;
    scaler.preExposure = 1; scaler.depthReversed = YES;
    std::vector<double> times;
    void *state = nullptr;
    try {
        constexpr unsigned warmup = 10, samples = 60;
        for (unsigned i = 0; i < warmup + samples; ++i) @autoreleasepool {
            float x, y;
            jitter(i, x, y);
            scaler.jitterOffsetX = x; scaler.jitterOffsetY = y;
            scaler.reset = i == 0;
            auto cb = [queue commandBuffer];
            require(cb != nil, "Command buffer unavailable");
            if (api) {
                MFXSwitchTemporalFrame frame{sizeof(frame), (__bridge void *)d, (__bridge void *)scaler,
                    (__bridge void *)cb, false, i == 0, nullptr, nullptr};
                require(api->encode(&frame, &state), "Plugin declined frame");
            } else {
                [scaler encodeToCommandBuffer:cb];
            }
            double ms = commit_timed(cb);
            require(std::isfinite(ms) && ms > 0, "Missing GPU timestamps");
            if (i >= warmup) times.push_back(ms);
        }
        // Outside the measured interval, reject invalid or blank output.
        auto pixels = readback(queue, output, 8, true);
        bool color = false;
        for (size_t i = 0; i < pixels.size(); i += 8)
            if (pixels[i] || (pixels[i+1] & 127)) { color = true; break; }
        require(color, "Empty output");
    } catch (...) {
        if (state) api->releaseState(state);
        throw;
    }
    if (state) api->releaseState(state);
    return median(times);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            bool metalFX = argc == 4 && !strcmp(argv[1], "--metalfx");
            require(metalFX || argc == 5, "Expected a plugin or MetalFX variant and output height");
            unsigned height = [@(argv[argc - 1]) intValue];
            require(height == 900 || height == 1080 || height == 1440 || height == 2160, "Invalid resolution");
            if (metalFX) {
                NSString *variant = @(argv[2]);
                require([@[@"system", @"V3", @"V4", @"BBR"] containsObject:variant], "Invalid MetalFX variant");
                printf("%.6f\n", measure(nullptr, height, variant));
                return 0;
            }
            auto plugins = fsr4_plugins::load(argv[1], argv[3]);
            require(plugins.size() == 1 && !strcmp(plugins.front().api->modelID, argv[2]), "Plugin unavailable");
            printf("%.6f\n", measure(plugins.front().api, height));
            return 0;
        } catch (const std::exception &e) {
            fprintf(stderr, "%s\n", e.what());
            return 1;
        }
    }
}
