// Run live_modes.sh on a Mac with the packaged 1080p profiles.
// Keep one game-facing scaler for the whole run. No reset on switch frames.
#import <MetalFX/MetalFX.h>
#include <dlfcn.h>
#include <unistd.h>
#include "bench_gpu.h"
#include "../../../hook/fsr4_channels.h"
#ifdef SANDBOX_HOST
#include "../../../third_party/mfxswitch/src/common/mfxswitch_weights.h"
#include "../../../src/fsr41x/fsr4_resources.h"
#endif

using namespace bench;
int main(int argc, char **argv) {
    @autoreleasepool {
        try {
#ifdef SANDBOX_HOST
            require([NSHomeDirectory() containsString:@"/Containers/org.fsr4mac.SandboxFixture/"],
                    "fixture did not launch in its own container");
            auto weightHome = []() -> NSString * {
                return NSProcessInfo.processInfo.environment[@"MFX_TEST_WEIGHT_HOME"];
            };
            for (auto m : {MFXSwitchFSR411, MFXSwitchFSR412}) {
                for (auto digest : {m.common, m.ultraPerformance}) {
                    require(mfxswitch_weights::resolve(nil, m.modelID, m.bytes, digest, weightHome(),
                            digest == m.common ? m.commonFingerprint : m.ultraFingerprint) != nil,
                            "sandbox could not verify shared weight file");
                }
            }
            auto handle = argc > 1 ? dlopen(argv[1], RTLD_NOW | RTLD_LOCAL | RTLD_FIRST) : RTLD_DEFAULT;
            require(handle, "sandbox provider unavailable");
            puts("ready");
            fflush(stdout);
            require(getchar() == '\n', "waiting for manager");
#else
            require(argc == 3 && [NSHomeDirectory().stringByResolvingSymlinksInPath isEqualToString:[NSString stringWithUTF8String:argv[2]].stringByResolvingSymlinksInPath], "expected isolated home");
            NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@FSR4_SUPPORT_PATH];
            require([NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES
                attributes:nil error:NULL], "create settings directory");
            NSString *path = [dir stringByAppendingPathComponent:@"override-mode"];
            auto selectMode = [&](NSString *mode) {
                require([mode writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL], "write mode");
            };
            selectMode(@"system");
            auto handle = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
            require(handle, "missing hook");
#endif
            id<MTLDevice> dev;
            auto queue = device_queue(dev, (MTLGPUFamily)0, "Metal unavailable");
            constexpr unsigned w = 1280, h = 720;
            auto d = [MTLFXTemporalScalerDescriptor new];
            d.inputWidth = w; d.inputHeight = h;
            d.outputWidth = 1920; d.outputHeight = 1080;
            d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatRGBA16Float;
            d.motionTextureFormat = MTLPixelFormatRG16Float;
            d.depthTextureFormat = MTLPixelFormatR32Float;
            d.autoExposureEnabled = NO;
            auto s = [d newTemporalScalerWithDevice:dev];
            require(s != nil, "no scaler");
            auto in = inputs(dev,w,h,0x4128u,false);
            auto blank = texture(dev,d.colorTextureFormat,w,h);
            std::vector<uint64_t> black(w*h,0);
            [blank replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:black.data() bytesPerRow:w*8];
            auto td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:d.outputTextureFormat
                width:1920 height:1080 mipmapped:NO];
            td.storageMode = MTLStorageModePrivate;
            td.usage = s.outputTextureUsage | MTLTextureUsageShaderRead;
            auto output = [dev newTextureWithDescriptor:td];
            auto encode = [&](id<MTLTexture> color, bool reset) {
                s.inputContentWidth = w; s.inputContentHeight = h;
                s.colorTexture = color; s.depthTexture = in.depth; s.motionTexture = in.motion;
                s.outputTexture = output; s.preExposure = 1; s.depthReversed = YES;
                s.motionVectorScaleX = 1; s.motionVectorScaleY = 1;
                s.jitterOffsetX = .125f; s.jitterOffsetY = -.125f; s.reset = reset;
                auto cb = [queue commandBuffer];
                [s encodeToCommandBuffer:cb];
                commit_timed(cb);
            };
#ifdef SANDBOX_HOST
            // The manager drives the test from outside this app's container.
            std::vector<uint8_t> first;
            std::vector<uint8_t> full;
            for (int step = 0; step < 5; ++step) {
                bool fsr = step % 2 == 1;
                usleep(300000); // the injected runtime has no public selection API
                encode(in.color, true);
                auto pixels = readback(queue, output, 8, true);
                if (first.empty()) first = pixels;
                require((pixels != first) == fsr, "unexpected frame");
                if (step == 1) full = pixels;
                if (step == 3) require(pixels != full, "Lite and Full outputs matched");
                puts("frame");
                fflush(stdout);
                require(getchar() == '\n', "manager disconnected");
            }
#else
            NSString *cache = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/" FSR4_ACTIVITY_PATH];
            NSString *file = [NSFileManager.defaultManager contentsOfDirectoryAtPath:cache error:NULL].firstObject;
            require(file != nil, "no activity file");
            NSMutableDictionary *outputs = [NSMutableDictionary dictionary];
            for (NSString *mode in @[@"system", @"full", @"V4", @"lite", @"BBR", @"fullRG",
                                    @"V3", @"liteRG", @"system", @"full", @"lite", @"fullRG", @"liteRG"]) {
                selectMode(mode);
                usleep(300000);
                encode(in.color,outputs.count == 0);
                auto first = readback(queue,output,8,true);
                encode(in.color,true);
                auto clean = readback(queue,output,8,true);
                require(first == clean, "switch failed to reset: " + std::string(mode.UTF8String));
                NSData *record = [NSData dataWithContentsOfFile:[cache stringByAppendingPathComponent:file]];
                uint64_t fields[10] = {}; // Upscaling, Steam identity and frame generation.
                require(record.length == sizeof(fields), "unexpected activity record");
                [record getBytes:fields length:sizeof(fields)];
                require(fields[0] && fields[1], "missing activity");
                require(!fields[6] && !fields[7] && !fields[8], "unexpected frame generation activity");
                NSData *bytes = [NSData dataWithBytes:clean.data() length:clean.size()];
                if (outputs[mode]) require([outputs[mode] isEqual:bytes], "return to mode changed output");
                outputs[mode] = bytes;
                printf("%s%s: reset matched\n", mode.UTF8String, fields[3] ? " (system fallback)" : "");
                if (![mode isEqualToString:@"V3"] && ![mode isEqualToString:@"V4"] && ![mode isEqualToString:@"BBR"])
                    require(!fields[3], "unexpected system fallback");
                if (!fields[3] && ([mode isEqualToString:@"full"] || [mode isEqualToString:@"V4"])) {
                    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
                    for (unsigned i = 1; i <= 65; ++i) {
                        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
                        uint64_t next = start + i * 20000000ULL;
                        if (next > now) usleep((useconds_t)((next-now)/1000));
                        encode(in.color,false);
                    }
                    record = [NSData dataWithContentsOfFile:[cache stringByAppendingPathComponent:file]];
                    [record getBytes:fields length:sizeof(fields)];
                    printf("Paced 50 FPS: %llu FPS, sampled GPU %.3f ms\n", fields[2], fields[4]/1e6);
                    require(fields[2] > 0, "missing rate");
                    if ([dev supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary])
                        require(fields[4] > 0 && fields[4] < 1000000000, "invalid GPU timing");
                }
                encode(blank,false);
            }
            require(![outputs[@"full"] isEqual:outputs[@"lite"]], "Full and Lite produced identical output");
            if ([MTLFXTemporalScalerDescriptor supportsMetal4FX:dev] && [dev queryTimestampFrequency]) {
                auto compiler = [dev newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:nil];
                auto scaler = [d newTemporalScalerWithDevice:dev compiler:compiler];
                require(scaler != nil, "Metal 4 temporal scaler unavailable");
                scaler.colorTexture = in.color; scaler.depthTexture = in.depth;
                scaler.motionTexture = in.motion; scaler.outputTexture = output;
                scaler.inputContentWidth = w; scaler.inputContentHeight = h;
                scaler.preExposure = 1; scaler.depthReversed = YES;
                scaler.motionVectorScaleX = 1; scaler.motionVectorScaleY = 1;
                Mtl4 m;
                mtl4_open(m, dev);
                auto residency = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:nil];
                for (id<MTLTexture> tex in @[in.color, in.depth, in.motion, output]) [residency addAllocation:tex];
                [residency commit];
                auto allocator = [dev newCommandAllocator];
                auto cb = [dev newCommandBuffer];
                auto feedback = dispatch_semaphore_create(0);
                for (const char *model : {"system", "mfx.amd.fsr.4.1.2"}) {
                    selectMode(!strcmp(model, "system") ? @"system" : @"lite");
                    usleep(300000);
                    bool configured = !strcmp(model, "system");
                    for (int i = 0; i < 48; ++i) { @autoreleasepool {
                        scaler.reset = i == 0;
                        [allocator reset];
                        [cb beginCommandBufferWithAllocator:allocator];
                        [cb useResidencySet:residency];
                        [scaler encodeToCommandBuffer:cb];
                        [cb endCommandBuffer];
                        id<MTL4CommandBuffer> buffers[] = {cb};
                        if (configured) {
                            auto options = [MTL4CommitOptions new];
                            [options addFeedbackHandler:^(id<MTL4CommitFeedback> result) {
                                if (result.error) NSLog(@"Metal 4 frame %d: %@", i, result.error);
                                else dispatch_semaphore_signal(feedback);
                            }];
                            [m.queue commit:buffers count:1 options:options];
                            require(!dispatch_semaphore_wait(feedback, dispatch_time(DISPATCH_TIME_NOW, 5*NSEC_PER_SEC)),
                                    "missing Metal 4 runtime feedback");
                        } else {
                            [m.queue commit:buffers count:1];
                            [m.queue signalEvent:m.event value:++m.value];
                            require([m.event waitUntilSignaledValue:m.value timeoutMS:5000], "Metal 4 timeout");
                        }
                        usleep(16000);
                    }}
                    uint64_t fields[10] = {};
                    NSData *record = [NSData dataWithContentsOfFile:[cache stringByAppendingPathComponent:file]];
                    [record getBytes:fields length:sizeof(fields)];
                    printf("Metal 4 %s: %llu FPS, sampled GPU %.3f ms\n", model, fields[2], fields[4]/1e6);
                    require(fields[2] && !fields[3] && !fields[4], "invalid Metal 4 provider activity");
                }
            }
#endif
            return 0;
        } catch (const std::exception &e) {
            fprintf(stderr,"%s\n",e.what());
            return 1;
        }
    }
}
