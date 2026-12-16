// SPDX-License-Identifier: MIT
// Ordinary MetalFX client. No SDK linkage, configuration calls or model picker.
#import <MetalFX/MetalFX.h>
#include "../../tools/bench/bench_gpu.h"
#include <dlfcn.h>

using namespace bench;
#ifdef LAUNCH_FIXTURE
#include <mach-o/dyld.h>
static void checkLaunch(int argc, char **argv) {
    require(argc == 3 && !strcmp(argv[2], "argument with spaces"), "lost game arguments");
    if (!strcmp(argv[1], "baseline")) return;
    bool runtime = false, provider = false;
    for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
        NSString *name = @(_dyld_get_image_name(i)).lastPathComponent;
        runtime |= [name isEqualToString:@"libMFXSwitchRuntime.dylib"];
        provider |= [name isEqualToString:@"libMFXSwitchProvider.dylib"];
        require(![name isEqualToString:@"libMFXSwitch.dylib"], "legacy injection");
    }
    const bool expectProvider = strcmp(argv[1], "notproton-missing") != 0;
    const bool expectRuntime = strcmp(argv[1], "provider") != 0;
    require(runtime == expectRuntime && provider == expectProvider && !getenv("FSR4_PROFILE") && !getenv("FSR4_ROOT"), "launcher routing");
    require(getenv("SteamAppId") && !strcmp(getenv("SteamAppId"), "123"), "Steam ID");
    require(bool(getenv("FSR4_STEAM_NATIVE")) == !strcmp(argv[1], "steam"), "Steam route");
}
#endif
int main(int argc, char **argv) {
    @autoreleasepool {
#ifdef CROSSOVER_FIXTURE
        require(argc == 2, "expected test D3DMetal path");
        if (*argv[1]) {
            void *framework = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
            require(framework != nullptr, "could not open test D3DMetal");
        }
#elif defined(LAUNCH_FIXTURE)
        checkLaunch(argc, argv);
#endif
        id<MTLDevice> device;
        auto queue = device_queue(device, (MTLGPUFamily)0, "Metal unavailable");
        auto d = [MTLFXTemporalScalerDescriptor new];
        d.inputWidth = 1280; d.inputHeight = 720;
        d.outputWidth = 1920; d.outputHeight = 1080;
        d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatRGBA16Float;
        d.motionTextureFormat = MTLPixelFormatRG16Float;
        d.depthTextureFormat = MTLPixelFormatR32Float;
        auto scaler = [d newTemporalScalerWithDevice:device];
        require(scaler != nil, "no temporal scaler");
        auto in = inputs(device, 1280, 720, 123, false);
        auto td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:d.outputTextureFormat
                     width:1920 height:1080 mipmapped:NO];
        td.storageMode = MTLStorageModePrivate;
        td.usage = scaler.outputTextureUsage | MTLTextureUsageShaderRead;
        auto output = [device newTextureWithDescriptor:td];
        scaler.inputContentWidth = d.inputWidth; scaler.inputContentHeight = d.inputHeight;
        scaler.colorTexture = in.color; scaler.depthTexture = in.depth;
        scaler.motionTexture = in.motion; scaler.outputTexture = output;
        scaler.motionVectorScaleX = 1; scaler.motionVectorScaleY = 1;
        scaler.preExposure = 1; scaler.reset = YES; scaler.depthReversed = YES;
        auto cb = [queue commandBuffer];
        [scaler encodeToCommandBuffer:cb];
        commit_timed(cb);
        auto pixels = readback(queue, output, 8, true);
        require(!pixels.empty(), "empty output");
        require(fwrite(pixels.data(), 1, pixels.size(), stdout) == pixels.size(), "write failed");
    }
}
