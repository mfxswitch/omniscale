// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import <QuartzCore/CAMetalLayer.h>
#include "MFXSwitchProvider.h"
#include "../../src/common/fsr4_fg_settings.h"
#include <cassert>
#include <atomic>
#include <dlfcn.h>
#include <vector>

@interface CountingLayer : CAMetalLayer
@property NSUInteger requests;
@end
@implementation CountingLayer
- (id<CAMetalDrawable>)nextDrawable {
    self.requests++;
    return [super nextDrawable];
}
@end

// A final 3x frame must be retired even if the game never encodes again.
static dispatch_semaphore_t finished;
static std::atomic<unsigned> issued{0}, releases{0};
static id<MTLTexture> extra;
static const MFXSwitchPresentation presentation = {
    sizeof(presentation),
    [](void *, void **texture, double *step, uint64_t *ticket) {
        *texture = (__bridge_retained void *)extra;
        *step = 0;
        *ticket = ++issued;
        return 1;
    },
    [](uint64_t ticket, int presented) {
        assert(presented == 1 && ticket == releases.load() + 1);
        ++releases;
        dispatch_semaphore_signal(finished);
    },
    [](void *, double) {}
};
static const MFXSwitchInterpolationAPI testInterpolation = {
    sizeof(testInterpolation), [] { return 3u; },
    [](const MFXSwitchInterpolationFrame *, void **) { return MFXSwitchGenerated; },
    [](void *) {}, &presentation, nullptr
};

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 4 || argc == 5);
        bool lastFrame = !strcmp(argv[3], "last-frame");
        bool modern = lastFrame || !strcmp(argv[3], "metal4");
        if (lastFrame) {
            static const MFXSwitchProviderAPI api = {
                .structSize = sizeof(api), .abiVersion = MFXSWITCH_PROVIDER_ABI, .interpolation = &testInterpolation
            };
            assert(MFXSwitchRegisterBundledModels(&api));
        }
        auto device = MTLCreateSystemDefaultDevice();
        MFXSwitchInitializeWithoutProvider();
        auto d = [MTLFXFrameInterpolatorDescriptor new];
        const unsigned w = 1280, h = 720;
        d.inputWidth = d.outputWidth = w;
        d.inputHeight = d.outputHeight = h;
        d.colorTextureFormat = d.outputTextureFormat = d.uiTextureFormat = MTLPixelFormatBGRA8Unorm_sRGB;
        d.depthTextureFormat = MTLPixelFormatR32Float;
        d.motionTextureFormat = MTLPixelFormatRG16Float;
        id<MTLFXFrameInterpolatorBase> fg;
        auto texture = [&](MTLPixelFormat format, bool output = false) {
            auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
            desc.storageMode = output ? MTLStorageModePrivate : MTLStorageModeShared;
            desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
            auto tex = [device newTextureWithDescriptor:desc];
            assert(tex);
            if (!output) {
                std::vector<uint32_t> pixels(w*h, format == MTLPixelFormatR32Float ? 0x3f000000u : 0);
                if (format == d.colorTextureFormat)
                    for (unsigned i = 0; i < pixels.size(); ++i) pixels[i] = 0xff000000u | (i % 256) | ((i/w % 256) << 8);
                [tex replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:pixels.data() bytesPerRow:w*4];
            }
            return tex;
        };
        auto residency = modern ? [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:nil] : nil;
        auto createInterpolator = [&] {
            if (modern) {
                auto compiler = [device newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:nil];
                fg = [d newFrameInterpolatorWithDevice:device compiler:compiler];
            } else fg = [d newFrameInterpolatorWithDevice:device];
            assert(fg);
            fg.colorTexture = texture(d.colorTextureFormat);
            fg.prevColorTexture = texture(d.colorTextureFormat);
            fg.depthTexture = texture(d.depthTextureFormat);
            fg.motionTexture = texture(d.motionTextureFormat);
            fg.outputTexture = texture(d.outputTextureFormat, true);
            if (modern) {
                assert(residency);
                for (id<MTLTexture> t in @[fg.colorTexture, fg.prevColorTexture, fg.depthTexture,
                                          fg.motionTexture, fg.outputTexture])
                    [residency addAllocation:t];
                [residency commit];
            }
            fg.motionVectorScaleX = fg.motionVectorScaleY = 1;
            fg.nearPlane = .1f;
            fg.farPlane = 1000;
            fg.fieldOfView = 60;
            fg.aspectRatio = float(w)/h;
            fg.deltaTime = 1.f/60;
        };
        auto q = [device newCommandQueue];
        auto q4 = [device newMTL4CommandQueue];
        auto event = [device newSharedEvent];
        uint64_t token = 0;
        auto draw = [&] {
            if (modern) {
                auto allocator = [device newCommandAllocator];
                auto cb = [device newCommandBuffer];
                [cb beginCommandBufferWithAllocator:allocator];
                [cb useResidencySet:residency];
                [(id<MTL4FXFrameInterpolator>)fg encodeToCommandBuffer:cb];
                [cb endCommandBuffer];
                id<MTL4CommandBuffer> buffers[] = {cb};
                [q4 commit:buffers count:1];
                [q4 signalEvent:event value:++token];
                if (![event waitUntilSignaledValue:token timeoutMS:20000]) {
                    fprintf(stderr, "Metal 4 timed out on frame %llu\n", token);
                    abort();
                }
            } else {
                auto cb = [q commandBuffer];
                [(id<MTLFXFrameInterpolator>)fg encodeToCommandBuffer:cb];
                [cb commit];
                [cb waitUntilCompleted];
                assert(cb.status == MTLCommandBufferStatusCompleted);
            }
        };
        createInterpolator();
        if (lastFrame) {
            finished = dispatch_semaphore_create(0);
            extra = texture(d.outputTextureFormat);
            auto layer = [CountingLayer layer];
            layer.device = device;
            layer.pixelFormat = d.outputTextureFormat;
            layer.drawableSize = CGSizeMake(w, h);
            layer.framebufferOnly = YES;
            // Reuse every slot. Each ticket must return before the next draw.
            for (unsigned i = 1; i <= 17; ++i) {
                @autoreleasepool {
                    auto first = [layer nextDrawable];
                    assert(first);
                    draw();
                    [q4 signalDrawable:first];
                    [first present];
                    assert(layer.requests == 2 * i);
                    assert(!dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)));
                    assert(releases == i);
                }
            }
            puts("Metal 4 final ticket released without a subsequent frame");
            return 0;
        }
        fg.shouldResetHistory = YES;
        draw();
        fg.shouldResetHistory = NO;
        auto info = MFXSwitchInspectProvider(argv[1]);
        assert(info && MFXSwitchLoadProvider(info) && MFXSwitchSelectModel("system"));
        MFXSwitchReleaseProviderInfo(info);
        draw(); // The pre-load interpolator still uses system MetalFX.
        createInterpolator();
        void *handle = dlopen(argv[2], RTLD_NOLOAD | RTLD_NOW | RTLD_FIRST);
        assert(handle);
        auto entry = (MFXSwitchProviderEntry)dlsym(handle, "mfxswitch_get_provider");
        auto directory = [NSString stringWithUTF8String:argv[1]].stringByResolvingSymlinksInPath;
        auto api = entry(MFXSWITCH_PROVIDER_ABI, directory.fileSystemRepresentation);
        assert(api && api->structSize >= offsetof(MFXSwitchProviderAPI, interpolation) + sizeof(api->interpolation));
        auto interp = api->interpolation;
        assert(interp && interp->presentation && interp->observeSystem);
        auto support = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/fsr4-native-macos"];
        auto path = fsr4_fg::settings_path(support.fileSystemRepresentation, nullptr);
        auto waitFor = [&](fsr4_fg::Mode mode) {
            for (int i = 0; i < 100 && interp->multiplier() != fsr4_fg::multiplier(mode); ++i) usleep(20000);
            assert(interp->multiplier() == fsr4_fg::multiplier(mode));
        };
        auto change = [&](fsr4_fg::Mode mode) {
            assert(fsr4_fg::write_settings(path, mode));
            waitFor(mode);
        };
        auto cache = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/fsr4-native-macos/activity-v1"];
        auto check = [&](unsigned source) {
            assert(!fg.shouldResetHistory);
            for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:cache error:nil]) {
                if (![name hasPrefix:[NSString stringWithFormat:@"%d-", getpid()]]) continue;
                NSData *record = [NSData dataWithContentsOfFile:[cache stringByAppendingPathComponent:name]];
                uint64_t fields[9] = {};
                [record getBytes:fields length:sizeof(fields)];
                if (fields[8] != source) fprintf(stderr,"expected %u, got %llu\n", source, fields[8]);
                assert(fields[6] && fields[8] == source);
                return;
            }
            assert(false);
        };
        // The fixture requests ANR before launch, with no runtime installed.
        assert(interp->multiplier() == 1);
        draw(); check(1);
        if (argc == 4) {
            puts("MetalFX activity without ANR passed");
            return 0;
        }
        auto current = [support stringByAppendingPathComponent:@"ANR/current"];
        assert(symlink(argv[4], current.fileSystemRepresentation) == 0);
        waitFor(fsr4_fg::Mode::ANR);
        draw(); check(0);
        draw(); check(2);
        change(fsr4_fg::Mode::ANR3x);
        auto layer = [CountingLayer layer];
        layer.device = device;
        layer.pixelFormat = d.outputTextureFormat;
        layer.drawableSize = CGSizeMake(w, h);
        layer.framebufferOnly = YES;
        id<CAMetalDrawable> first = [layer nextDrawable];
        assert(first);
        draw(); check(3);
        auto present = [&](id<CAMetalDrawable> drawable) {
            assert(drawable);
            if (modern) {
                [q4 signalDrawable:drawable];
                [drawable present];
            } else {
                auto cb = [q commandBuffer];
                [cb presentDrawable:drawable];
                [cb commit];
                [cb waitUntilCompleted];
                assert(cb.status == MTLCommandBufferStatusCompleted);
            }
        };
        present(first);
        assert(layer.requests == 2);
        present([layer nextDrawable]);
        assert(layer.requests == 3);
        change(fsr4_fg::Mode::MetalFX);
        draw(); check(1);
        change(fsr4_fg::Mode::ANR);
        draw(); check(0);
        draw(); check(2);
        assert(unlink(current.fileSystemRepresentation) == 0);
        waitFor(fsr4_fg::Mode::MetalFX);
        draw(); check(1);
        assert(!getenv("FSR4_ANR_RUNTIME") && !getenv("FSR4_FG_SETTINGS"));
        printf("MFXSwitch %s late load, ANR 2x, 3x presentation and MetalFX passed\n", argv[3]);
    }
}
