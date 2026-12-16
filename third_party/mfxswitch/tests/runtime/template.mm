// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#include <MFXSwitchRuntime/MFXSwitchRuntime.h>
#include "MetalFixtures.h"

using namespace bench;

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 2, "expected provider directory");
            MFXSwitchInitializeWithoutProvider();
            auto info = MFXSwitchInspectProvider(argv[1]);
            require(info && MFXSwitchLoadProvider(info), "load example provider");
            MFXSwitchReleaseProviderInfo(info);

            id<MTLDevice> device;
            auto queue = device_queue(device, (MTLGPUFamily)0, "Metal unavailable");
            auto desc = [MTLFXTemporalScalerDescriptor new];
            desc.inputWidth = 1280; desc.inputHeight = 720;
            desc.outputWidth = 1920; desc.outputHeight = 1080;
            desc.colorTextureFormat = desc.outputTextureFormat = MTLPixelFormatRGBA16Float;
            desc.depthTextureFormat = MTLPixelFormatR32Float;
            desc.motionTextureFormat = MTLPixelFormatRG16Float;
            auto scaler = [desc newTemporalScalerWithDevice:device];
            require(scaler != nil, "missing scaler");
            auto in = inputs(device, 1280, 720, 43, false);
            auto td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:desc.outputTextureFormat
                width:1920 height:1080 mipmapped:NO];
            td.storageMode = MTLStorageModePrivate;
            td.usage = scaler.outputTextureUsage | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
            auto expected = [device newTextureWithDescriptor:td];
            auto kernel = [[MPSImageBilinearScale alloc] initWithDevice:device];
            auto commands = [queue commandBuffer];
            [kernel encodeToCommandBuffer:commands sourceTexture:in.color destinationTexture:expected];
            commit_timed(commands);
            auto reference = readback(queue, expected, 8, true);
            auto draw = [&] {
                auto output = [device newTextureWithDescriptor:td];
                scaler.colorTexture = in.color; scaler.depthTexture = in.depth;
                scaler.motionTexture = in.motion; scaler.outputTexture = output;
                scaler.inputContentWidth = 1280; scaler.inputContentHeight = 720;
                scaler.motionVectorScaleX = 1; scaler.motionVectorScaleY = 1;
                scaler.preExposure = 1;
                auto cb = [queue commandBuffer];
                [scaler encodeToCommandBuffer:cb];
                commit_timed(cb);
                return readback(queue, output, 8, true);
            };
            require(draw() == reference && draw() == reference, "bilinear output or reuse");
            require(MFXSwitchSelectModel("system") && draw() != reference, "system selection");
            require(MFXSwitchSelectModel(nullptr) && draw() == reference, "resume provider");
            puts("Provider template GPU output, reuse, MetalFX and resume passed");
        } catch (const std::exception &e) {
            fprintf(stderr, "%s\n", e.what());
            return 1;
        }
    }
}
