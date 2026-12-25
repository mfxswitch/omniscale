// SPDX-License-Identifier: MIT
#import <MetalFX/MetalFX.h>
#import <objc/runtime.h>
#include "MFXSwitchProvider.h"
#include <cassert>
#include <cstring>

static int releases;
static int result;
@interface TestScaler : NSObject
@property BOOL reset;
@end
@implementation TestScaler
- (void)encodeToCommandBuffer:(id)buffer {
    (void)buffer;
    result = self.reset ? -2 : -1;
}
@end

@interface TestInterpolator : NSObject
@property BOOL shouldResetHistory;
@end
@implementation TestInterpolator
- (void)encodeToCommandBuffer:(id)buffer {
    (void)buffer;
    result = self.shouldResetHistory ? -2 : -1;
}
@end

static id makeFG(id, SEL, id) __attribute__((ns_returns_retained)) { return [TestInterpolator new]; }
static uint32_t multiplier = 2;
static bool rejectFrame;
static const MFXSwitchInterpolationAPI fg = {
    offsetof(MFXSwitchInterpolationAPI, observeSystem), [] { return multiplier; },
    [](const MFXSwitchInterpolationFrame *frame, void **state) {
        assert(frame->device && frame->interpolator && !frame->metal4);
        assert(frame->structSize == sizeof(*frame));
        for (auto byte : frame->reserved) assert(byte == 0);
        assert(frame->reset == !*state);
        *state = &result;
        if (rejectFrame) return MFXSwitchUseSystem;
        result = 3;
        return frame->reset ? MFXSwitchPriming : MFXSwitchGenerated;
    },
    [](void *state) { assert(state == &result); ++releases; }, nullptr, [] { assert(false && "read beyond interpolation prefix"); }, nullptr
};

static void testInterpolation(const MFXSwitchProviderInfo *info) {
    auto d = [MTLFXFrameInterpolatorDescriptor new];
    method_setImplementation(class_getInstanceMethod(d.class, @selector(newFrameInterpolatorWithDevice:)), (IMP)makeFG);
    static const MFXSwitchProviderAPI onlyFG = {
        offsetof(MFXSwitchProviderAPI, denoising), MFXSWITCH_PROVIDER_ABI, nullptr, 0, nullptr, nullptr, nullptr, &fg, nullptr
    };
    auto bad = onlyFG;
    bad.structSize = offsetof(MFXSwitchProviderAPI, interpolation);
    assert(!MFXSwitchRegisterBundledModels(&bad));
    auto broken = fg;
    MFXSwitchPresentation shortTable{};
    shortTable.structSize = offsetof(MFXSwitchPresentation, reportStall);
    broken.presentation = &shortTable;
    bad = onlyFG;
    bad.interpolation = &broken;
    assert(!MFXSwitchRegisterBundledModels(&bad));
    assert(MFXSwitchRegisterBundledModels(&onlyFG));
    MFXSwitchInitializeWithoutProvider();
    assert(!MFXSwitchGetModelCount());
    TestInterpolator *obj = (TestInterpolator *)[d newFrameInterpolatorWithDevice:(id)d];
    auto run = [&] {
        result = 0;
        [obj encodeToCommandBuffer:d];
        assert(!obj.shouldResetHistory);
        return result;
    };
    assert(run() == -2 && run() == 3);
    assert(MFXSwitchLoadProvider(info) && MFXSwitchSelectModel("system"));
    assert(run() == 3); // SR-only provider leaves bundled interpolation active.
    rejectFrame = true;
    assert(run() == -2 && releases == 1);
    rejectFrame = false;
    assert(run() == -2 && run() == 3);
    multiplier = 1;
    assert(run() == -2 && run() == -1 && releases == 2);
    multiplier = 3;
    assert(run() == -1); // No presentation callbacks.
}

static id make(id, SEL, id) __attribute__((ns_returns_retained)) { return [TestScaler new]; }
static id make4(id, SEL, id, id) __attribute__((ns_returns_retained)) { return [TestScaler new]; }

static int draw(TestScaler *scaler) {
    result = 0;
    [scaler encodeToCommandBuffer:[NSValue valueWithPointer:&result]];
    return result;
}

static id makeDN(id, SEL, id) __attribute__((ns_returns_retained)) { return [TestInterpolator new]; }
static id makeDN4(id, SEL, id, id) __attribute__((ns_returns_retained)) { return [TestInterpolator new]; }

static void testDenoising(const MFXSwitchProviderInfo *info, bool hybrid) {
    auto d = [MTLFXTemporalDenoisedScalerDescriptor new];
    auto classic = @selector(newTemporalDenoisedScalerWithDevice:);
    auto modern = @selector(newTemporalDenoisedScalerWithDevice:compiler:);
    method_setImplementation(class_getInstanceMethod(d.class, classic), (IMP)makeDN);
    method_setImplementation(class_getInstanceMethod(d.class, modern), (IMP)makeDN4);
    static const MFXSwitchDenoisingAPI dn = {
        sizeof(dn), [](const MFXSwitchDenoisedFrame *frame, void **state) {
            assert(frame->reset == !*state);
            assert(frame->structSize == sizeof(*frame));
            for (auto byte : frame->reserved) assert(byte == 0);
            result = 50;
            *state = &result;
            return true;
        }, [](void *state) { assert(state == &result); ++releases; }
    };
    static const MFXSwitchProviderAPI api = {
        sizeof(api), MFXSWITCH_PROVIDER_ABI, nullptr, 0, nullptr, nullptr, nullptr, nullptr, &dn
    };
    auto bad = api;
    bad.structSize = offsetof(MFXSwitchProviderAPI, denoising);
    assert(!MFXSwitchRegisterBundledModels(&bad));
    auto broken = dn;
    bad = api;
    bad.denoising = &broken;
    broken.structSize = sizeof(uint32_t);
    assert(!MFXSwitchRegisterBundledModels(&bad));
    broken = dn;
    broken.releaseState = nullptr;
    assert(!MFXSwitchRegisterBundledModels(&bad));
    if (hybrid) assert(MFXSwitchRegisterBundledModels(&api));
    MFXSwitchInitializeWithoutProvider();
    auto run = [](TestInterpolator *s) {
        result = 0;
        [s encodeToCommandBuffer:[NSValue valueWithPointer:&result]];
        return result;
    };
    auto scaler = (TestInterpolator *)[d newTemporalDenoisedScalerWithDevice:(id)d];
    assert(run(scaler) == (hybrid ? 50 : -1));
    setenv("MFX_TEST_DENOISE", "1", 1);
    assert(MFXSwitchLoadProvider(info) && MFXSwitchGetModelCount() == 0);
    if (!hybrid) {
        assert(run(scaler) == -1); // Created before the first implementation.
        auto original = scaler;
        scaler = (TestInterpolator *)[d newTemporalDenoisedScalerWithDevice:(id)d];
        assert(run(original) == -1); // Same class, no associated stream.
    }
    assert(run(scaler) == 210 && run(scaler) == 200 && releases == int(hybrid));
    scaler.shouldResetHistory = YES;
    assert(run(scaler) == 210 && scaler.shouldResetHistory);
    scaler.shouldResetHistory = NO;
    auto four = (TestInterpolator *)[d newTemporalDenoisedScalerWithDevice:(id)d compiler:(id)d];
    assert(run(four) == 230 && run(four) == 220);
    assert(run(scaler) == 200);
    setenv("MFX_TEST_FAIL", "1", 1);
    assert(run(scaler) == -2 && !scaler.shouldResetHistory && run(scaler) == -1);
    unsetenv("MFX_TEST_FAIL");
    assert(run(scaler) == 210 && run(four) == 220);
    auto ordinary = [MTLFXTemporalScalerDescriptor new];
    assert(draw((TestScaler *)[ordinary newTemporalScalerWithDevice:(id)d]) == -1);
}

static const MFXSwitchProviderModel local[] = {
    {sizeof(MFXSwitchProviderModel), "mfx.amd.fsr.4.1.1", "Bundled Full", nullptr}, {sizeof(MFXSwitchProviderModel), "local", "Only bundled", nullptr},
    {sizeof(MFXSwitchProviderModel), "custom", "Bundled variant", nullptr}
};
static const MFXSwitchProviderAPI bundled = {
    sizeof(bundled), MFXSWITCH_PROVIDER_ABI, [](uint32_t i) { return i < 3 ? &local[i] : nullptr; }, 3, []() -> uint32_t { return 0; },
    [](uint32_t i, const MFXSwitchTemporalFrame *frame, void **state) {
        result = 1 + i + 10 * frame->reset;
        *state = &result;
        return true;
    },
    [](void *state) { assert(state == &result); ++releases; }, nullptr, nullptr
};

static bool choose(const MFXSwitchProviderInfo *info, void *context) {
    int &count = *static_cast<int *>(context);
    assert(!getenv("MFX_TEST_LOADED"));
    assert(!strcmp(MFXSwitchProviderID(info), count++ ? "org.test.a" : "org.test.z"));
    return count == 2;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 3);
        assert(getenv("MFX_TEST_PROBE") && !strcmp(getenv("MFX_TEST_PROBE"), "runtime"));
        auto mode = [&](const char *s) { return !strcmp(argv[1], s); };
        Class cls = MTLFXTemporalScalerDescriptor.class;
        method_setImplementation(class_getInstanceMethod(cls, @selector(newTemporalScalerWithDevice:)), (IMP)make);
        method_setImplementation(class_getInstanceMethod(cls, @selector(newTemporalScalerWithDevice:compiler:)), (IMP)make4);
        assert(!MFXSwitchGetLoadedProvider());
        assert(MFXSwitchGetSelectedModel() == MFXSWITCH_MODEL_DEFAULT);
        assert(MFXSwitchGetSelectedModelSource() == MFXSwitchSourceAutomatic);
        auto list = MFXSwitchListProviders();
        assert(MFXSwitchGetProviderCount(list) == 2 && !MFXSwitchGetProvider(list, 2));
        auto info = MFXSwitchGetProvider(list, 0);
        assert(!strcmp(MFXSwitchProviderID(info), "org.test.z"));
        assert(!strcmp(MFXSwitchProviderName(info), "Test") && !strcmp(MFXSwitchProviderVersion(info), "1"));
        assert(!MFXSwitchProviderTeamID(info));
        assert(!MFXSwitchLoadProvider(info) && !getenv("MFX_TEST_LOADED"));
        auto copy = MFXSwitchInspectProvider(MFXSwitchProviderPath(info));
        assert(copy && !strcmp(MFXSwitchProviderPath(copy), MFXSwitchProviderPath(info)));
        MFXSwitchReleaseProviderInfo(copy);
        auto unhooked = [&] {
            return class_getMethodImplementation(cls, @selector(newTemporalScalerWithDevice:)) == (IMP)make &&
                   class_getMethodImplementation(cls, @selector(newTemporalScalerWithDevice:compiler:)) == (IMP)make4;
        };
        if (mode("denoising") || mode("denoising-hybrid")) {
            testDenoising(info, mode("denoising-hybrid"));
        } else if (mode("interpolation")) {
            testInterpolation(info);
        } else if (mode("legacy")) {
            MFXSwitchInitialize();
            assert(!MFXSwitchGetLoadedProvider() && !MFXSwitchGetModelCount() && unhooked());
        } else if (mode("legacy-bundled")) {
            assert(MFXSwitchRegisterBundledModels(&bundled));
            MFXSwitchInitialize();
            assert(MFXSwitchGetModelCountEx(MFXSwitchSourceProvider) == 3 && !unhooked());
        } else if (mode("selection")) {
            MFXSwitchInitializeWithoutProvider();
            assert(MFXSwitchSelectModel(MFXSWITCH_MODEL_SYSTEM) && unhooked());
            assert(MFXSwitchLoadProvider(info) && !unhooked());
            auto d = [MTLFXTemporalScalerDescriptor new];
            auto scaler = (TestScaler *)[d newTemporalScalerWithDevice:(id)d];
            assert(draw(scaler) == -1);
            assert(MFXSwitchSelectModelEx(MFXSwitchSourceProvider, "mfx.amd.fsr.4.1.1"));
            assert(draw(scaler) == 110);
            assert(!MFXSwitchSelectModel("unknown") && draw(scaler) == 100);
            assert(MFXSwitchSelectModel(nullptr) && draw(scaler) == 111);
            assert(MFXSwitchSelectModel("system") && draw(scaler) == -2);
        } else if (mode("abi3")) {
            MFXSwitchInitialize();
            assert(MFXSwitchGetModelCount() == 3);
            auto first = MFXSwitchGetModel(0), second = MFXSwitchGetModel(1);
            assert(!strcmp(first->name, "Short") && !strcmp(second->name, "Long"));
            assert(!strcmp(first->identifier, "short") && !first->derivedFrom);
            assert(!strcmp(second->identifier, "long") && !strcmp(second->derivedFrom, "mfx.amd.fsr.4.1.1"));
            auto third = MFXSwitchGetModel(2);
            assert(!strcmp(third->identifier, "partial") && !third->derivedFrom);
            auto d = [MTLFXTemporalScalerDescriptor new];
            auto scaler = (TestScaler *)[d newTemporalScalerWithDevice:(id)d];
            assert(draw(scaler) == 0 && draw(scaler) == -2); // Frozen callback, then fallback.
        } else if (mode("default")) {
            MFXSwitchInitialize();
            assert(MFXSwitchGetModelCount() == 2 && getenv("MFX_TEST_LOADED"));
        } else if (mode("selector")) {
            int count = 0;
            MFXSwitchInitializeWithSelector(choose, &count);
            assert(count == 2 && getenv("MFX_TEST_LOADED"));
        } else if (mode("reject")) {
            MFXSwitchInitializeWithSelector([](const MFXSwitchProviderInfo *, void *) {return false;}, nullptr);
            assert(!getenv("MFX_TEST_LOADED") && !MFXSwitchGetModelCount());
            assert(!MFXSwitchGetLoadedProvider());
            assert(unhooked() && MFXSwitchLoadProvider(info) && !unhooked());
        } else if (mode("invalid")) {
            MFXSwitchInitializeWithoutProvider();
            setenv("MFX_TEST_INVALID", "1", 1);
            assert(!MFXSwitchLoadProvider(info) && !MFXSwitchGetModelCount());
            assert(unhooked());
            unsetenv("MFX_TEST_INVALID");
            assert(MFXSwitchLoadProvider(MFXSwitchGetProvider(list, 1)));
        } else if (mode("deferred")) {
            assert(MFXSwitchRegisterBundledModels(&bundled));
            MFXSwitchInitializeWithoutProvider();
            auto d = [MTLFXTemporalScalerDescriptor new];
            TestScaler *s = (TestScaler *)[d newTemporalScalerWithDevice:(id)d];
            assert(draw(s) == 11);
            assert(MFXSwitchLoadProvider(info));
            assert(draw(s) == 111);
        } else if (mode("stale")) {
            MFXSwitchInitializeWithoutProvider();
            NSString *manifest = [[[@(MFXSwitchProviderPath(info)) stringByDeletingLastPathComponent]
                stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"manifest.json"];
            NSData *original = [NSData dataWithContentsOfFile:manifest];
            assert(original);
            for (NSString *key in @[@"name", @"version"]) {
                NSMutableDictionary *changed = [NSJSONSerialization JSONObjectWithData:original
                    options:NSJSONReadingMutableContainers error:nil];
                changed[key] = @"changed";
                NSData *data = [NSJSONSerialization dataWithJSONObject:changed options:0 error:nil];
                assert([data writeToFile:manifest atomically:YES]);
                assert(!MFXSwitchLoadProvider(info) && !getenv("MFX_TEST_LOADED") && unhooked());
                assert([original writeToFile:manifest atomically:YES]);
            }
            assert(!rename(argv[2], MFXSwitchProviderPath(info)));
            assert(!MFXSwitchLoadProvider(info) && !getenv("MFX_TEST_LOADED"));
        } else {
            assert(MFXSwitchRegisterBundledModels(&bundled));
            MFXSwitchInitializeWithoutProvider();
            MFXSwitchInitialize();
            assert(!MFXSwitchRegisterBundledModels(&bundled));
            assert(!getenv("MFX_TEST_LOADED") && MFXSwitchGetModelCount() == 3);
            MTLFXTemporalScalerDescriptor *d = [MTLFXTemporalScalerDescriptor new];
            TestScaler *s = (TestScaler *)[d newTemporalScalerWithDevice:(id)d];
            assert(draw(s) == 11 && draw(s) == 1);
            assert(MFXSwitchSelectModel("local") && draw(s) == 12);
            assert(!MFXSwitchSelectModel("invalid") && draw(s) == 2);
            assert(MFXSwitchSelectModel("mfx.amd.fsr.4.1.1"));
            assert(draw(s) == 11);
            assert(MFXSwitchLoadProvider(info) && !MFXSwitchLoadProvider(MFXSwitchGetProvider(list, 1)));
            assert(MFXSwitchGetModelCount() == 3 && !MFXSwitchGetModel(3));
            assert(MFXSwitchGetModelSource(0) == MFXSwitchSourceProvider);
            assert(MFXSwitchGetModelSource(1) == MFXSwitchSourceProvider);
            assert(!strcmp(MFXSwitchGetModel(1)->name, "External variant"));
            assert(MFXSwitchGetModelCountEx(MFXSwitchSourceProvider) == 2);
            assert(MFXSwitchGetModelCountEx(MFXSwitchSourceBundled) == 3);
            assert(!strcmp(MFXSwitchGetModelEx(MFXSwitchSourceBundled, 2)->name, "Bundled variant"));
            assert(MFXSwitchGetModelSource(2) == MFXSwitchSourceBundled);
            assert(!strcmp(MFXSwitchGetModel(0)->name, "External Full"));
            assert(!strcmp(MFXSwitchGetModelEx(MFXSwitchSourceBundled, 0)->name, "Bundled Full"));
            assert(MFXSwitchGetSelectedModelSource() == MFXSwitchSourceBundled);
            assert(!strcmp(MFXSwitchGetSelectedModel(), "mfx.amd.fsr.4.1.1"));
            assert(draw(s) == 1 && releases == 2);
            assert(MFXSwitchSelectModel("mfx.amd.fsr.4.1.1"));
            assert(MFXSwitchGetSelectedModelSource() == MFXSwitchSourceProvider);
            assert(draw(s) == 110 && draw(s) == 100 && releases == 3);
            assert(MFXSwitchSelectModel(nullptr) && draw(s) == 111);
            setenv("MFX_TEST_SYSTEM", "1", 1);
            assert(draw(s) == -2 && !s.reset && draw(s) == -1);
            assert(MFXSwitchSelectModel("custom") && draw(s) == 111);
            setenv("MFX_TEST_FAIL", "1", 1);
            assert(draw(s) == -2 && draw(s) == -1);
            unsetenv("MFX_TEST_FAIL");
            assert(draw(s) == 111);
            assert(MFXSwitchSelectModel(MFXSWITCH_MODEL_SYSTEM) && draw(s) == -2);
            assert(!strcmp(MFXSwitchGetSelectedModel(), MFXSWITCH_MODEL_SYSTEM));
            assert(MFXSwitchGetSelectedModelSource() == MFXSwitchSourceAutomatic);
            assert(MFXSwitchSelectModelEx(MFXSwitchSourceBundled, "mfx.amd.fsr.4.1.1") && draw(s) == 11);
            s = nil;
            assert(releases == 4);
            assert(MFXSwitchSelectModelEx(MFXSwitchSourceBundled, "custom"));
            TestScaler *variant = [d newTemporalScalerWithDevice:(id)d];
            assert(draw(variant) == 13);
            assert(MFXSwitchSelectModel("custom"));
            assert(draw(variant) == 111);
            TestScaler *four = (TestScaler *)[d newTemporalScalerWithDevice:(id)d compiler:(id)d];
            assert(draw(four) == 131 && draw(four) == 121);
        }
        MFXSwitchReleaseProviderList(list);
        auto loaded = MFXSwitchGetLoadedProvider();
        if (mode("stale") || mode("legacy")) assert(!loaded);
        else {
            const char *expected = mode("selector") || mode("invalid") ? "org.test.a" : "org.test.z";
            assert(loaded && !strcmp(MFXSwitchProviderID(loaded), expected));
        }
    }
}
