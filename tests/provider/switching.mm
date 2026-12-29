// SPDX-License-Identifier: MIT
// Change generators while a game keeps rendering. Each argument after the
// store is an installed stub: two with prepare, then one built without it.
#import <MetalFX/MetalFX.h>
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchProvider.h"
#include "../../src/common/fsr4_fg_settings.h"
#include "stub_generator.h"
#include <cassert>
#include <chrono>
#include <dlfcn.h>
#include <pthread.h>
#include <string>

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 7);
        const std::string root = argv[3];
        const auto path = fsr4_fg::settings_path(root.c_str(), nullptr);
        auto choose = [&](const std::string &mode) {
            const bool saved = [@(("mode=" + mode + "\n").c_str()) writeToFile:@(path.c_str())
                atomically:YES encoding:NSUTF8StringEncoding error:nil];
            assert(saved);
        };
        auto plugin = [&](int i) { return "plugin:" + std::string(argv[4 + i]); };
        // Open the installed copies first, so the test and the provider share them.
        StubLog *logs[3];
        for (int i = 0; i < 3; ++i) {
            const auto binary = [@((root + "/FrameGenerators/" + argv[4 + i] + "/Contents/MacOS/Generator").c_str()) stringByResolvingSymlinksInPath];
            auto handle = dlopen(binary.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
            assert(handle);
            logs[i] = (StubLog *)dlsym(handle, "stub_log");
            assert(logs[i]);
        }
        auto &a = *logs[0], &b = *logs[1], &old = *logs[2];

        choose(plugin(0));
        auto handle = dlopen(argv[1], RTLD_LOCAL | RTLD_NOW);
        assert(handle);
        auto entry = (MFXSwitchProviderEntry)dlsym(handle, "mfxswitch_get_provider");
        auto provider = entry(MFXSWITCH_PROVIDER_ABI, [@(argv[2]) stringByResolvingSymlinksInPath].fileSystemRepresentation);
        assert(provider && provider->interpolation);
        auto api = provider->interpolation;
        assert(api->multiplier() == 2);

        auto device = MTLCreateSystemDefaultDevice();
        auto queue = [device newCommandQueue];
        auto create = [&](NSUInteger width, NSUInteger height) {
            auto d = [MTLFXFrameInterpolatorDescriptor new];
            d.inputWidth = d.outputWidth = width;
            d.inputHeight = d.outputHeight = height;
            d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatBGRA8Unorm;
            d.depthTextureFormat = MTLPixelFormatR32Float;
            d.motionTextureFormat = MTLPixelFormatRG16Float;
            id<MTLFXFrameInterpolator> fg = [d newFrameInterpolatorWithDevice:device];
            assert(fg);
            auto texture = [&](MTLPixelFormat format) {
                auto t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:width height:height mipmapped:NO];
                t.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
                t.storageMode = MTLStorageModePrivate;
                return [device newTextureWithDescriptor:t];
            };
            fg.colorTexture = texture(d.colorTextureFormat);
            fg.depthTexture = texture(d.depthTextureFormat);
            fg.motionTexture = texture(d.motionTextureFormat);
            fg.outputTexture = texture(d.outputTextureFormat);
            return fg;
        };
        auto fg = create(1280, 720);
        void *state = nullptr;
        double slowest = 0;
        // The runtime's side of the contract, at about 100 frames per second.
        auto draw = [&]() -> int {
            @autoreleasepool {
                auto buffer = [queue commandBuffer];
                MFXSwitchInterpolationFrame frame = {sizeof(frame), (__bridge void *)device, (__bridge void *)fg,
                    (__bridge void *)buffer, false, false, !state, false, {}};
                const auto start = std::chrono::steady_clock::now();
                int result = -1;
                if (api->multiplier() == 1) {
                    if (state) api->releaseState(state);
                    state = nullptr;
                    api->observeSystemEncode(&frame, [](void *, void *) {}, &state);
                } else {
                    result = api->encode(&frame, &state);
                    if (result == MFXSwitchUseSystem && state) {
                        api->releaseState(state);
                        state = nullptr;
                    }
                }
                slowest = std::max(slowest, std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count());
                [buffer commit];
                usleep(10000);
                return result;
            }
        };
        auto until = [&](auto done, auto each, int line = __builtin_LINE()) {
            for (int i = 0; i < 500; ++i) {
                const int result = draw();
                if (done(result)) return;
                each(result);
            }
            fprintf(stderr, "Timed out from line %d. Prepares %u/%u, starts %u/%u/%u\n", line,
                    a.prepares.load(), b.prepares.load(), a.starts.load(), b.starts.load(), old.starts.load());
            abort();
        };

        // At launch MetalFX draws until the first setup is ready.
        assert(!a.prepares && draw() == MFXSwitchUseSystem && !a.encodes);
        until([](int r) { return r == MFXSwitchPriming; }, [](int r) { assert(r == MFXSwitchUseSystem); });
        assert(a.prepares == 1 && a.width == 1280 && a.starts == 1);
        assert(draw() == MFXSwitchGenerated);

        // The old generator draws every frame until the new one takes over.
        choose(plugin(1));
        until([](int r) { return r == MFXSwitchPriming; }, [](int r) { assert(r == MFXSwitchGenerated); });
        assert(b.prepares == 1 && b.starts == 1 && a.releases == a.starts && draw() == MFXSwitchGenerated);

        // Changing your mind while a plugin prepares never shows that plugin.
        const unsigned before = a.encodes, prepares = a.prepares;
        choose(plugin(0));
        until([&](int) { return a.preparing.load(); }, [](int r) { assert(r == MFXSwitchGenerated); });
        choose(plugin(1));
        for (int i = 0; i < 120; ++i) assert(draw() == MFXSwitchGenerated);
        assert(a.encodes == before && a.prepares == prepares + 1);

        // A new size prepares again. A refused one stays on MetalFX.
        api->releaseState(state); state = nullptr;
        fg = create(1920, 1080);
        assert(draw() == MFXSwitchUseSystem);
        until([](int r) { return r == MFXSwitchPriming; }, [](int r) { assert(r == MFXSwitchUseSystem); });
        assert(b.width == 1920 && b.prepares == 2);
        api->releaseState(state); state = nullptr;
        fg = create(640, 360);
        const unsigned refused = b.encodes;
        for (int i = 0; i < 100; ++i) assert(draw() == MFXSwitchUseSystem);
        assert(b.prepares == 3 && b.encodes == refused);
        fg = create(1920, 1080);
        assert(draw() == MFXSwitchPriming && b.prepares == 3); // still ready

        // System MetalFX still reports the setup, so turning a plugin on has no gap.
        choose("metalfx");
        until([](int r) { return r == -1; }, [](int r) { assert(r != MFXSwitchUseSystem); });
        assert(b.releases == b.starts);
        choose(plugin(0));
        until([](int r) { return r == MFXSwitchPriming; }, [](int r) { assert(r == -1); });
        assert(a.width == 1920);

        // A plugin without prepare starts at once.
        choose(plugin(2));
        until([](int r) { return r == MFXSwitchPriming; }, [](int r) { assert(r == MFXSwitchGenerated); });
        assert(old.starts == 1 && draw() == MFXSwitchGenerated);
        api->releaseState(state);

        const unsigned render = pthread_mach_thread_np(pthread_self());
        for (auto log : logs)
            assert(!log->overlaps && !log->leaks && !log->dirtyStarts && log->thread != render && log->releases == log->starts);
        printf("Live switching passed. Slowest encode: %.2f ms\n", slowest * 1000);
        assert(slowest < 0.2); // prepare takes 400 ms
    }
}
