// SPDX-License-Identifier: MIT
// Packaged OmniScale through the public static runtime. Use an isolated home.
#import <MetalFX/MetalFX.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <unistd.h>
#include "MFXSwitchProvider.h"
#include "../../hook/fsr4_channels.h"
#include "../../tools/bench/bench_gpu.h"

using namespace bench;
int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 4, "expected home, provider and test case");
            bool bundled = !strcmp(argv[3], "bundled");
            bool savedFull = !strcmp(argv[3], "full");
            require(bundled || savedFull || !strcmp(argv[3], "default"), "unknown test case");
            require([NSHomeDirectory().stringByResolvingSymlinksInPath isEqualToString:@(argv[1]).stringByResolvingSymlinksInPath], "isolated home required");
            require(!getenv("FSR4_ROOT"), "legacy constructor activated in static game");
            auto preference = [NSHomeDirectory() stringByAppendingPathComponent:
                               @FSR4_SUPPORT_PATH "/override-mode"];
            auto setMode = [&](NSString *value) {
                require([value writeToFile:preference atomically:YES encoding:NSUTF8StringEncoding error:NULL],
                        "save mode");
            };
            // A bundled game ignores manager state. Test the provider with
            // both an absent preference and an explicit Full selection.
            if (bundled) setMode(@"system");
            else if (savedFull) setMode(@"full");
            else require(![NSFileManager.defaultManager fileExistsAtPath:preference], "expected fresh settings");
            if (!bundled) {
                // The static Runtime marker suppresses standalone provider startup.
                auto factory = class_getInstanceMethod(MTLFXTemporalScalerDescriptor.class,
                                                       @selector(newTemporalScalerWithDevice:));
                IMP original = method_getImplementation(factory);
                auto handle = dlopen(argv[2], RTLD_FIRST | RTLD_LOCAL | RTLD_NOW);
                if (!handle) throw std::runtime_error(dlerror());
                auto entry = (MFXSwitchProviderEntry)dlsym(handle, "mfxswitch_get_provider");
                require(entry && !entry(1, "/") && !entry(2, "/") && !entry(MFXSWITCH_PROVIDER_ABI, nullptr), "ABI guards");
                require(!dlsym(handle, "mfxswitch_get_api") && method_getImplementation(factory) == original,
                        "provider installed a hook or exported the legacy API");
            }
            auto cache = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/" FSR4_ACTIVITY_PATH];
            auto records = [&] { return [NSFileManager.defaultManager contentsOfDirectoryAtPath:cache error:NULL]; };
            require(records().count == 0, "early activity");
            if (bundled) MFXSwitchInitializeWithoutProvider();
            else MFXSwitchInitialize();
            require((bundled ? MFXSwitchGetModelCount() == 2 : MFXSwitchGetLoadedProvider() != nullptr) && records().count == (bundled ? 0 : 1), "registration");
            require(!MFXSwitchGetModelCount() || MFXSwitchGetModelSource(0) == (bundled ? MFXSwitchSourceBundled : MFXSwitchSourceProvider),
                    "wrong initial implementation");
            require(!getenv("FSR4_ROOT") && !getenv("FSR4_GLOBAL_MODE") && !getenv("FSR4_PROFILE"),
                    "provider modified game environment");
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
            auto draw = [&](bool reset = false) {
                scaler.inputContentWidth = 1280; scaler.inputContentHeight = 720;
                scaler.colorTexture = in.color; scaler.depthTexture = in.depth;
                scaler.motionTexture = in.motion; scaler.outputTexture = output;
                scaler.motionVectorScaleX = 1; scaler.motionVectorScaleY = 1;
                scaler.preExposure = 1; scaler.reset = reset; scaler.depthReversed = YES;
                auto cb = [queue commandBuffer];
                [scaler encodeToCommandBuffer:cb];
                commit_timed(cb);
                return readback(queue,output,8,true);
            };
            auto initial = draw(true);
            require(MFXSwitchSelectModel("system"), "system selection");
            auto system = draw(true);
            // A clean installation can have no plugins. Only exercise known FSR
            // models here, since unrelated plugins can require different inputs.
            std::vector<const char *> ids;
            auto installed = [](const char *id, MFXSwitchSource source) {
                for (uint32_t i = 0; i < MFXSwitchGetModelCountEx(source); ++i)
                    if (!strcmp(MFXSwitchGetModelEx(source, i)->identifier, id)) return true;
                return false;
            };
            auto source = bundled ? MFXSwitchSourceBundled : MFXSwitchSourceProvider;
            const char *preferred = bundled ? "fsr.4.1.1.rg" : savedFull ? "mfx.amd.fsr.4.1.1" : "mfx.amd.fsr.4.1.2";
            if (!installed(preferred, source)) require(initial == system, "missing plugin must use MetalFX");
            std::vector<std::vector<uint8_t>> results;
            for (auto id : {"mfx.amd.fsr.4.1.2", "mfx.amd.fsr.4.1.1", "fsr.4.1.2.rg", "fsr.4.1.1.rg"}) {
                if (!installed(id, source)) continue;
                ids.push_back(id);
                require(MFXSwitchSelectModel(id), "pin model");
                auto pixels = draw();
                require(pixels != system && pixels == draw(true), "fallback or stale state");
                for (auto &prior : results) require(prior != pixels, "two model outputs matched");
                results.push_back(std::move(pixels));
                if (!strcmp(id, preferred)) require(results.back() == initial, "unexpected initial model");
                printf("%s passed\n", id);
            }
            if (ids.empty()) return 0;
            if (!bundled) {
                setMode(@"lite");
                usleep(300000);
                require(draw(true) == results.back(), "manager overrode pin");
                require(MFXSwitchSelectModel(nullptr) && draw(true) == (installed("mfx.amd.fsr.4.1.2", source) ? results[0] : system), "resume manager");
                setMode(@"system");
                usleep(300000);
                require(draw() == system, "manager system selection");
                auto path = [cache stringByAppendingPathComponent:records().firstObject];
                NSData *record = [NSData dataWithContentsOfFile:path];
                uint64_t fields[10] = {};
                require(record.length == sizeof(fields), "activity record");
                [record getBytes:fields length:sizeof(fields)];
                require(fields[0] && fields[1] && !fields[3], "missing activity or fallback");
            }
            if ([MTLFXTemporalScalerDescriptor supportsMetal4FX:device]) {
                auto compiler = [device newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:nil];
                auto modern = [d newTemporalScalerWithDevice:device compiler:compiler];
                require(modern != nil, "missing Metal 4 scaler");
                auto residency = [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:nil];
                for (id<MTLTexture> texture in @[in.color, in.depth, in.motion, output])
                    [residency addAllocation:texture];
                [residency commit];
                Mtl4 m;
                mtl4_open(m, device);
                for (uint32_t i = 0; i < results.size(); ++i) {
                    require(MFXSwitchSelectModel(ids[i]), "Metal 4 selection");
                    mtl4_encode(m, device, [&](id<MTL4CommandBuffer> buffer) {
                        [buffer useResidencySet:residency];
                        modern.inputContentWidth = 1280; modern.inputContentHeight = 720;
                        modern.colorTexture = in.color; modern.depthTexture = in.depth;
                        modern.motionTexture = in.motion; modern.outputTexture = output;
                        modern.motionVectorScaleX = 1; modern.motionVectorScaleY = 1;
                        modern.preExposure = 1; modern.depthReversed = YES;
                        [modern encodeToCommandBuffer:buffer];
                        return true;
                    });
                    require(readback(queue,output,8,true) == results[i], "Metal 4 output mismatch");
                }
                puts("All Metal 4 outputs matched classic Metal");
            }
            if (bundled) {
                require(records().count == 0 && !getenv("FSR4_ROOT") && !getenv("FSR4_PROFILE"), "bundle IPC");
                require(MFXSwitchSelectModel("mfx.amd.fsr.4.1.1") && draw(true) == results[0], "bundle pin");
                auto initialInfo = MFXSwitchInspectProvider(argv[2]);
                require(initialInfo, "inspect packaged provider");
                auto provider = MFXSwitchInspectProvider(MFXSwitchProviderPath(initialInfo));
                require(provider && !strcmp(MFXSwitchProviderID(initialInfo), MFXSwitchProviderID(provider)),
                        "reinspect packaged provider through its library symlink");
                MFXSwitchReleaseProviderInfo(initialInfo);
                require(provider && MFXSwitchLoadProvider(provider), "late provider");
                MFXSwitchReleaseProviderInfo(provider);
                require(MFXSwitchGetLoadedProvider() && MFXSwitchGetSelectedModelSource() == MFXSwitchSourceBundled,
                        "late provider changed the pinned source");
                auto count = MFXSwitchGetModelCountEx(MFXSwitchSourceProvider);
                bool full = installed("mfx.amd.fsr.4.1.1", MFXSwitchSourceProvider);
                bool rg = installed("fsr.4.1.1.rg", MFXSwitchSourceProvider);
                require(MFXSwitchGetModelCount() == count + !full + !rg &&
                        MFXSwitchGetModelCountEx(MFXSwitchSourceBundled) == 2, "hybrid deduplication");
                for (uint32_t i = 0; i < count; ++i)
                    require(MFXSwitchGetModel(i) == MFXSwitchGetModelEx(MFXSwitchSourceProvider, i),
                            "provider precedence");
                require(draw(true) == results[0], "late provider overrode explicit choice");
                require(MFXSwitchSelectModelEx(MFXSwitchSourceBundled, "fsr.4.1.1.rg") && draw(true) == results[1],
                        "bundled Full RG");
                // Build 5 uses FP16 history while the bundled SDK uses RGB10A2.
                // Compare automatic routing with an explicit draw from the expected source.
                auto expectedRG = results[1];
                if (rg) {
                    require(MFXSwitchSelectModelEx(MFXSwitchSourceProvider, "fsr.4.1.1.rg"), "pin provider Full RG");
                    expectedRG = draw(true);
                    require(expectedRG != system && expectedRG != results[0], "provider Full RG fallback");
                    require(MFXSwitchSelectModelEx(MFXSwitchSourceBundled, "fsr.4.1.1.rg") &&
                            draw(true) == results[1], "restore bundled Full RG");
                }
                require(MFXSwitchSelectModel("fsr.4.1.1.rg") &&
                        MFXSwitchGetSelectedModelSource() == (rg ? MFXSwitchSourceProvider : MFXSwitchSourceBundled) &&
                        draw(true) == expectedRG, "provider Full RG");
                require(MFXSwitchSelectModel(nullptr) && draw(true) == (count ? system : results[1]), "late manager default");
                require(MFXSwitchSelectModelEx(MFXSwitchSourceBundled, "mfx.amd.fsr.4.1.1") &&
                        draw() == results[0], "return to bundled Full");
                puts("Bundled and hybrid runtime passed");
            } else puts("OmniScale provider passed");
        } catch (const std::exception &error) {
            fprintf(stderr,"%s\n",error.what());
            return 1;
        }
    }
}
