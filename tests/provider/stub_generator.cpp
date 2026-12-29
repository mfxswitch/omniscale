// SPDX-License-Identifier: MIT
// A generator that records how the host drives it. Copies share no state.
#include "../../third_party/mfxswitch/src/runtime/MFXSwitchFrameGenerator.h"
#include "stub_generator.h"
#include <cstddef>
#include <pthread.h>
#include <unistd.h>

extern "C" __attribute__((visibility("default"))) StubLog stub_log;
StubLog stub_log;

static MFXSwitchInterpolationResult encode(const MFXSwitchFrameGeneratorFrame *frame, void **state) {
    for (auto byte : frame->reserved) if (byte) ++stub_log.leaks;
    if (!*state) {
        if (!frame->reset) ++stub_log.dirtyStarts;
        ++stub_log.starts;
        *state = new int(0);
    }
    ++stub_log.encodes;
    return frame->reset ? MFXSwitchPriming : MFXSwitchGenerated;
}
static void release(void *state) {
    delete static_cast<int *>(state);
    ++stub_log.releases;
}
#ifndef STUB_WITHOUT_PREPARE
static bool prepare(const MFXSwitchFrameGeneratorSetup *setup) {
    if (stub_log.preparing.exchange(true)) ++stub_log.overlaps;
    stub_log.thread = pthread_mach_thread_np(pthread_self());
    usleep(400000);
    ++stub_log.prepares;
    stub_log.width = setup->outputWidth;
    stub_log.preparing = false;
    return setup->device && setup->colorFormat && setup->outputWidth != 640;
}
#endif

extern "C" __attribute__((visibility("default")))
const MFXSwitchFrameGenerator *mfxswitch_get_frame_generator(uint32_t abi) {
#ifdef STUB_WITHOUT_PREPARE
    // Built before prepare existed.
    static const MFXSwitchFrameGenerator api = {
        offsetof(MFXSwitchFrameGenerator, prepare), 1, STUB_NAME, encode, release, nullptr
    };
#else
    static const MFXSwitchFrameGenerator api = {sizeof(api), 1, STUB_NAME, encode, release, prepare};
#endif
    return abi == 1 ? &api : nullptr;
}
