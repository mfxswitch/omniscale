// SPDX-License-Identifier: MIT
// Exercise the real descriptor, scaler, command buffer and system fallback.
#import <MetalFX/MetalFX.h>
#include "MFXSwitchProvider.h"
#include "../../tools/bench/bench_gpu.h"

using namespace bench;
static unsigned calls;
static bool encode(uint32_t, const MFXSwitchTemporalFrame *frame, void **) {
    require(!frame->metal4 && frame->reset == (calls != 1), "unexpected reset");
    ++calls;
    id<MTLFXTemporalScaler> scaler = (__bridge id)frame->scaler;
    id<MTLCommandBuffer> cb = (__bridge id)frame->commandBuffer;
    // Blit a known rectangle so readback distinguishes this route from MetalFX.
    auto blit = [cb blitCommandEncoder];
    [blit copyFromTexture:scaler.colorTexture sourceSlice:0 sourceLevel:0
             sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(1280,720,1)
                toTexture:scaler.outputTexture destinationSlice:0 destinationLevel:0
        destinationOrigin:MTLOriginMake(0,0,0)];
    [blit endEncoding];
    return true;
}

static unsigned denoisedCalls, retired;
static bool expectMetal4;
static bool denoise(const MFXSwitchDenoisedFrame *frame, void **state) {
    auto s = (__bridge id<MTLFXTemporalDenoisedScalerBase>)frame->scaler;
    auto d = (__bridge MTLFXTemporalDenoisedScalerDescriptor *)frame->descriptor;
    require(frame->metal4 == expectMetal4 && d.inputWidth == 1280 && s.roughnessTexture && s.normalTexture &&
            s.specularAlbedoTexture && s.diffuseAlbedoTexture, "missing denoising guides");
    require(frame->reset == !*state, "denoiser reset");
    if (++denoisedCalls == 3) return false;
    *state = &retired;
    id blit = frame->metal4 ? (id)[(__bridge id<MTL4CommandBuffer>)frame->commandBuffer computeCommandEncoder]
                            : (id)[(__bridge id<MTLCommandBuffer>)frame->commandBuffer blitCommandEncoder];
    [blit copyFromTexture:s.colorTexture sourceSlice:0 sourceLevel:0
             sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(1280,720,1)
                toTexture:s.outputTexture destinationSlice:0 destinationLevel:0
        destinationOrigin:MTLOriginMake(0,0,0)];
    [blit endEncoding];
    return true;
}

static void testDenoised(id<MTLDevice> device, id<MTLCommandQueue> queue, const Inputs &in, bool modern) {
    if (![MTLFXTemporalDenoisedScalerDescriptor supportsDevice:device]) {
        puts("MetalFX denoised scaling unsupported on this GPU");
        return;
    }
    auto d = [MTLFXTemporalDenoisedScalerDescriptor new];
    d.inputWidth = 1280; d.inputHeight = 720;
    d.outputWidth = 1920; d.outputHeight = 1080;
    d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatRGBA16Float;
    d.depthTextureFormat = MTLPixelFormatR32Float;
    d.motionTextureFormat = MTLPixelFormatRG16Float;
    d.diffuseAlbedoTextureFormat = d.specularAlbedoTextureFormat = MTLPixelFormatRGBA16Float;
    d.normalTextureFormat = MTLPixelFormatRGBA16Float;
    d.roughnessTextureFormat = MTLPixelFormatR32Float;
    d.autoExposureEnabled = YES;
    d.requiresSynchronousInitialization = YES;
    expectMetal4 = modern;
    denoisedCalls = 0;
    unsigned initial = retired;
    id<MTLFXTemporalDenoisedScalerBase> s;
    Mtl4 metal;
    if (modern) {
        mtl4_open(metal, device);
        auto compiler = [device newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:nil];
        s = [d newTemporalDenoisedScalerWithDevice:device compiler:compiler];
    } else s = [d newTemporalDenoisedScalerWithDevice:device];
    require(s != nil, "missing denoised scaler");
    auto td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:d.outputTextureFormat
        width:1920 height:1080 mipmapped:NO];
    td.usage = s.outputTextureUsage | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModePrivate;
    auto out = [device newTextureWithDescriptor:td];
    id<MTLResidencySet> residency = nil;
    if (modern) {
        residency = [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:nil];
        for (id<MTLTexture> tex in @[in.color, in.motion, in.depth, out]) [residency addAllocation:tex];
        [residency commit];
    }
    auto reference = readback(queue, in.color, 8, true);
    for (int i = 0; i < 4; ++i) {
        s.colorTexture = in.color; s.depthTexture = in.depth; s.motionTexture = in.motion;
        s.diffuseAlbedoTexture = in.color; s.specularAlbedoTexture = in.color;
        s.normalTexture = in.color; s.roughnessTexture = in.depth;
        s.outputTexture = out; s.preExposure = 1;
        s.worldToViewMatrix = s.viewToClipMatrix = matrix_identity_float4x4;
        s.motionVectorScaleX = s.motionVectorScaleY = 1;
        s.shouldResetHistory = NO;
        if (modern) {
            mtl4_encode(metal, device, [&](id<MTL4CommandBuffer> cb) {
                [cb useResidencySet:residency];
                [(id<MTL4FXTemporalDenoisedScaler>)s encodeToCommandBuffer:cb];
                return true;
            });
        } else {
            auto cb = [queue commandBuffer];
            [(id<MTLFXTemporalDenoisedScaler>)s encodeToCommandBuffer:cb];
            commit_timed(cb);
        }
        auto pixels = readback(queue, out, 8, true);
        bool copied = !memcmp(pixels.data(), reference.data(), 1280*8);
        require(copied == (i != 2) && !s.shouldResetHistory, "denoised routing");
    }
    require(denoisedCalls == 4 && retired == initial + 1, "denoised fallback lifecycle");
    printf("MFXSwitch runtime: %s denoised replacement, native fallback and resume passed\n", modern ? "Metal 4" : "classic");
}

int main() {
    @autoreleasepool {
        try {
            static const MFXSwitchProviderModel model = {sizeof(model), "test.blit", "Test", nullptr};
            static const MFXSwitchDenoisingAPI dn = {sizeof(dn), denoise, [](void *) { ++retired; }};
            static const MFXSwitchProviderAPI api = {
                sizeof(api), MFXSWITCH_PROVIDER_ABI, [](uint32_t i) { return i ? nullptr : &model; }, 1, [] {return 0u;}, encode, [](void *) {}, nullptr, &dn
            };
            require(MFXSwitchRegisterBundledModels(&api), "register");
            MFXSwitchInitializeWithoutProvider();
            id<MTLDevice> device;
            auto queue = device_queue(device, (MTLGPUFamily)0, "Metal unavailable");
            auto d = [MTLFXTemporalScalerDescriptor new];
            d.inputWidth = 1280; d.inputHeight = 720;
            d.outputWidth = 1920; d.outputHeight = 1080;
            d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatRGBA16Float;
            d.motionTextureFormat = MTLPixelFormatRG16Float;
            d.depthTextureFormat = MTLPixelFormatR32Float;
            d.autoExposureEnabled = NO;
            auto scaler = [d newTemporalScalerWithDevice:device];
            require(scaler != nil, "no temporal scaler");
            auto in = inputs(device,1280,720,123,false);
            auto td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:d.outputTextureFormat
                         width:1920 height:1080 mipmapped:NO];
            td.storageMode = MTLStorageModePrivate;
            td.usage = scaler.outputTextureUsage | MTLTextureUsageShaderRead;
            auto output = [device newTextureWithDescriptor:td];
            auto draw = [&] {
                scaler.inputContentWidth = 1280; scaler.inputContentHeight = 720;
                scaler.colorTexture = in.color; scaler.depthTexture = in.depth;
                scaler.motionTexture = in.motion; scaler.outputTexture = output;
                scaler.motionVectorScaleX = 1; scaler.motionVectorScaleY = 1;
                scaler.preExposure = 1; scaler.reset = NO;
                auto cb = [queue commandBuffer];
                [scaler encodeToCommandBuffer:cb];
                commit_timed(cb);
                require(!scaler.reset, "leaked reset");
                return readback(queue,output,8,true);
            };
            auto reference = readback(queue,in.color,8,true);
            auto check = [&](const std::vector<uint8_t> &pixels) {
                for (size_t y=0; y<720; ++y)
                    require(!memcmp(&pixels[y*1920*8], &reference[y*1280*8], 1280*8), "blit mismatch");
            };
            check(draw());
            check(draw());
            require(MFXSwitchSelectModel("system"), "system");
            auto system = draw();
            require(calls == 2 && memcmp(system.data(), reference.data(), 1280*8), "system fallback");
            require(MFXSwitchSelectModel(nullptr), "default");
            check(draw());
            require(calls == 3, "resume");
            puts("MFXSwitch runtime: MetalFX GPU round trip passed");
            testDenoised(device, queue, in, false);
            if ([MTLFXTemporalDenoisedScalerDescriptor supportsMetal4FX:device])
                testDenoised(device, queue, in, true);
        } catch (const std::exception &e) {
            fprintf(stderr, "%s\n", e.what());
            return 1;
        }
    }
}
