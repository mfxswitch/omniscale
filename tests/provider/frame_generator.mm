// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchProvider.h"
#include "../../src/common/fsr4_fg_settings.h"
#include "../../hook/fsr4_channels.h"
#include <dlfcn.h>
#include <cassert>
int main(int argc,char **argv) {
    @autoreleasepool {
        assert(argc==4);
        NSString *root=[NSHomeDirectory() stringByAppendingPathComponent:@FSR4_SUPPORT_PATH];
        if (![root.stringByResolvingSymlinksInPath isEqual:[@(argv[3]) stringByResolvingSymlinksInPath]]) { NSLog(@"unexpected home %@ vs %s",root,argv[3]); return 1; }
        auto path=fsr4_fg::settings_path(argv[3],nullptr);
        auto selected=fsr4_fg::read_settings(path);
        assert(selected.valid && !selected.generator.empty());
        assert(!fsr4_fg::parse_settings("mode=plugin:../bad").valid);
        assert(!fsr4_fg::parse_settings("mode=metalfx\nmode=plugin:"+selected.generator).valid);
        auto handle=dlopen(argv[1],RTLD_LOCAL|RTLD_NOW);
        if (!handle) { puts(dlerror()); return 1; }
        auto entry=(MFXSwitchProviderEntry)dlsym(handle,"mfxswitch_get_provider");
        assert(entry);
        auto provider=entry(MFXSWITCH_PROVIDER_ABI,[@(argv[2]) stringByResolvingSymlinksInPath].fileSystemRepresentation); assert(provider);
        auto api=provider->interpolation;
        assert(api && api->multiplier()==2);
        auto dev=MTLCreateSystemDefaultDevice();
        auto q=[dev newCommandQueue];
        auto desc=[MTLFXFrameInterpolatorDescriptor new];
        desc.inputWidth=desc.outputWidth=512;
        desc.inputHeight=desc.outputHeight=288;
        desc.colorTextureFormat=desc.outputTextureFormat=MTLPixelFormatBGRA8Unorm_sRGB;
        desc.depthTextureFormat=MTLPixelFormatR32Float;
        desc.motionTextureFormat=MTLPixelFormatRG16Float;
        auto fg=[desc newFrameInterpolatorWithDevice:dev];
        assert(fg);
        auto texture=[&](MTLPixelFormat fmt) {
            auto d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:512 height:288 mipmapped:NO];
            d.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite|MTLTextureUsageRenderTarget;
            return [dev newTextureWithDescriptor:d];
        };
        fg.colorTexture=texture(desc.colorTextureFormat);
        fg.depthTexture=texture(desc.depthTextureFormat);
        fg.motionTexture=texture(desc.motionTextureFormat);
        fg.outputTexture=texture(desc.outputTextureFormat);
        fg.nearPlane=.1; fg.farPlane=1000; fg.deltaTime=1.f/60; fg.fieldOfView=60;
        fg.motionVectorScaleX=fg.motionVectorScaleY=1;
        void *state=nullptr;
        auto encode=[&](bool distortion,bool reset) {
            auto cb=[q commandBuffer];
            MFXSwitchInterpolationFrame input={sizeof(input),(__bridge void *)dev,(__bridge void *)fg,
                (__bridge void *)cb,false,distortion,reset,false,{}};
            auto result=api->encode(&input,&state);
            [cb commit]; [cb waitUntilCompleted]; assert(!cb.error);
            return result;
        };
        // MetalFX draws until the plugin's optional prepare finishes in the background.
        auto ready=encode(false,true);
        for (int i=0;i<200 && ready==MFXSwitchUseSystem;i++) { usleep(50000); ready=encode(false,true); }
        assert(ready==MFXSwitchPriming);
        for (int i=0;i<6;i++) {
            fg.depthReversed=i>=3;
            auto result=encode(i==5,i==0||i==2);
            assert(result==(i==5?MFXSwitchUseSystem:i==1||i==4?MFXSwitchGenerated:MFXSwitchPriming));
        }
        api->releaseState(state);
        assert(fsr4_fg::write_settings(path,fsr4_fg::Mode::MetalFX));
        for (int i=0;i<30 && api->multiplier()!=1;i++) usleep(50000);
        assert(api->multiplier()==1);
        // An added resource changes the approved bundle, as does the executable.
        auto file=[root stringByAppendingFormat:@"/FrameGenerators/%s/Contents/Resources/added",selected.generator.c_str()];
        assert([@"corrupt" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        assert([[@"mode=plugin:" stringByAppendingString:@(selected.generator.c_str())]
            writeToFile:@(path.c_str()) atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        usleep(1100000);
        assert(api->multiplier()==1);
        puts("Frame generator install, priming, generation, reset, reverse depth, fallback and tamper checks passed");
    }
}
