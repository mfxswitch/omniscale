// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import "../../hook/fsr4_temporal.h"
#include "MFXSwitchRuntime.h"
#include "../../tools/bench/bench_gpu.h"
#include "../../third_party/mfxswitch/src/common/mfxswitch_weights.h"
#include <dlfcn.h>
#include <unistd.h>

using namespace bench;

int main(int argc, char **argv) {
    @autoreleasepool {
        try {
            require(argc == 3, "expected provider path and case");
            MFXSwitchInitializeWithoutProvider();
            auto info = MFXSwitchInspectProvider(argv[1]);
            require(info, "provider not found");
            bool loaded = MFXSwitchLoadProvider(info);
            MFXSwitchReleaseProviderInfo(info);
            bool extraModel = !strcmp(argv[2], "production");
            bool plugin = extraModel || !strcmp(argv[2], "packaged");
            require(loaded, "provider load failed");
            require(!dlsym(RTLD_DEFAULT, "mfxswitch_get_upscaler"), "exported plugin symbol");
            bool empty = !strcmp(argv[2], "empty");
            require(MFXSwitchGetModelCount() == (empty ? 0 : 4), "unexpected plugin catalog");
            const char *fullID = extraModel ? "org.fsr4mac.test.full" : "mfx.amd.fsr.4.1.1";
            require(MFXSwitchSelectModel("fsr.4.1.1.rg") == !empty, "Full RG availability");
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
            auto render = [&](id<MTLFXTemporalScaler> scaler, bool reset) {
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
            auto draw = [&](bool reset = false) { return render(scaler, reset); };
            auto initial = draw(true);
            require(MFXSwitchSelectModel("system"), "system selection");
            auto system = draw(empty);
            if (empty) {
                require(system == initial, "empty provider must use system MetalFX");
                puts("Empty plugin catalog matched system MetalFX");
                const char *home = getenv("FSR4_TEST_HOME");
                require(home && [NSHomeDirectory() isEqualToString:@(home)], "expected isolated test home");
                NSString *path = [@(home) stringByAppendingPathComponent:
                    @"Library/Application Support/fsr4-native-macos/override-mode"];
                for (NSString *variant in @[@"V3", @"V4", @"BBR"]) {
                    auto reference = fsr4_temporal(variant, device, d);
                    if (!reference) continue;
                    auto expected = render(reference, true);
                    require([variant writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil],
                            "write test mode");
                    usleep(300000);
                    require(draw(true) == system, "explicit system selection must ignore manager");
                    require(MFXSwitchSelectModel(nullptr), "follow provider");
                    require(draw(true) == expected, "managed MetalFX output mismatch");
                    printf("Empty plugin catalog matched MetalFX %s\n", variant.UTF8String);
                    require(MFXSwitchSelectModel("system"), "restore system selection");
                }
                return 0;
            }
            require(system != initial, "initial model fell back to system");
            require(MFXSwitchSelectModel("fsr.4.1.1.rg") && draw() == initial, "switch back failed");
            auto history = draw();
            require(draw(true) == initial, "reset mismatch");
            require(MFXSwitchSelectModel("fsr.4.1.2.rg"), "select Lite RG");
            auto lite = draw();
            require(lite != initial && lite != system, "Lite RG did not render");
            auto liteHistory = draw();
            require(draw(true) == lite, "Lite RG reset mismatch");
            require(MFXSwitchSelectModel("fsr.4.1.1.rg") && draw() == initial && draw() == history,
                    "Full RG history leaked across switch");
            require(MFXSwitchSelectModel(fullID), "select Full");
            auto full = draw();
            auto fullHistory = draw();
            require(full != initial && full != system && draw(true) == full, "Full did not render");
            require(MFXSwitchSelectModel("fsr.4.1.1.rg") && draw() == initial, "return to Full RG");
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
                auto modernDraw = [&] {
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
                    return readback(queue, output, 8, true);
                };
                require(modernDraw() == initial, "Metal 4 output mismatch");
                require(MFXSwitchSelectModel(fullID) && modernDraw() == full, "Metal 4 Full plugin switch");
                require(MFXSwitchSelectModel("fsr.4.1.2.rg") && modernDraw() == lite, "Metal 4 Lite switch");
                require(MFXSwitchSelectModel("fsr.4.1.1.rg") && modernDraw() == initial, "Metal 4 Full switch");
                fprintf(stderr, "Metal 4 matched classic Metal\n");
            }
            if (plugin) {
                NSString *modePath = nil;
                NSString *folder = [NSHomeDirectory() stringByAppendingPathComponent:
                    @"Library/Caches/fsr4-native-macos/activity-v1"];
                if ([NSBundle.mainBundle.bundleIdentifier isEqual:@"org.fsr4mac.pluginfixture"]) {
                    require([NSHomeDirectory() containsString:@"/Containers/org.fsr4mac.pluginfixture/"],
                            "expected App Sandbox container");
                    char cache[PATH_MAX];
                    require(confstr(_CS_DARWIN_USER_CACHE_DIR, cache, sizeof(cache)), "no sandbox cache");
                    if ([@(cache).lastPathComponent isEqual:NSBundle.mainBundle.bundleIdentifier])
                        folder = [@(cache) stringByAppendingPathComponent:@"fsr4-native-macos/activity-v1"];
                }
                NSArray *records = [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil];
                NSString *prefix = [NSString stringWithFormat:@"%d-", getpid()];
                records = [records filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:
                    @"SELF BEGINSWITH %@ AND SELF ENDSWITH '.live'", prefix]];
                if (records.count != 1) NSLog(@"Activity folder %@", folder);
                require(records.count == 1, "missing activity record");
                if ([NSBundle.mainBundle.bundleIdentifier isEqual:@"org.fsr4mac.pluginfixture"]) {
                    modePath = [folder stringByAppendingPathComponent:[records.firstObject stringByAppendingString:@".mode"]];
                } else if (getenv("CFFIXED_USER_HOME") && [NSHomeDirectory() isEqual:@(getenv("CFFIXED_USER_HOME"))]
                           && [NSHomeDirectory().lastPathComponent isEqual:@"home"]) {
                    modePath = [NSHomeDirectory() stringByAppendingPathComponent:
                        @"Library/Application Support/fsr4-native-macos/override-mode"];
                }
                require(modePath != nil, "need isolated preference path");
                auto publish = [&](NSString *mode) {
                    require([mode writeToFile:modePath atomically:YES encoding:NSUTF8StringEncoding error:nil],
                            "publish mode");
                };
                publish(@"liteRG");
                usleep(50000);
                require(draw(true) == initial, "manager overrode explicit selection");
                require(MFXSwitchSelectModel(nullptr), "follow provider");
                auto checkProfile = [&](uint64_t profile) {
                    NSData *record = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:records.firstObject]];
                    uint64_t fields[10] = {};
                    require(record.length == sizeof(fields), "invalid activity record");
                    [record getBytes:fields length:sizeof(fields)];
                    require(fields[0] && fields[1] && !fields[3] && fields[9] == profile, "wrong active plugin");
                };
                checkProfile(1004);
                auto expectSwitch = [&](const auto &expected, const auto &next) {
                    for (int i = 0; i < 60; ++i) {
                        usleep(10000);
                        if (draw() == expected) {
                            require(draw() == next, "manager switch history mismatch");
                            return;
                        }
                    }
                    require(false, "manager switch timed out");
                };
                expectSwitch(lite, liteHistory);
                checkProfile(1007);
                publish(extraModel ? @"plugin:org.fsr4mac.test.full" : @"full");
                expectSwitch(full, fullHistory);
                checkProfile(extraModel ? 1000 : 1002);
                publish(@"fullRG");
                expectSwitch(initial, history);
                checkProfile(1004);
                publish(@"liteRG");
                expectSwitch(lite, liteHistory);
                checkProfile(1007);
                fprintf(stderr, "Live switching matched all three models, activity labels and history\n");
            }
            for (const auto &pixels : {initial, history, lite, liteHistory, full, fullHistory})
                puts(mfxswitch_weights::sha256_bytes(pixels.data(), pixels.size()).c_str());
        } catch (const std::exception &e) {
            fprintf(stderr, "%s\n", e.what());
            return 1;
        }
    }
}
