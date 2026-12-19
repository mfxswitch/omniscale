// Bundled native frameworks only. The macOS provider loads plugins.
#include "fsr4_live.h"
#import <Metal/Metal.h>
#include <cstdio>
#include <mutex>

// FSR4.mm selects the profile and encodes under the same lock.
static int selectedProfile = 2;
static Fsr4LiveStatus g_status;
static std::mutex g_status_mu;

void fsr4_live_select_global_profile(int profile) {
    selectedProfile = profile;
}

int fsr4_live_profile(void) {
    return selectedProfile;
}

extern "C" void fsr4_live_get_status(Fsr4LiveStatus *out) {
    if (!out) return;
    std::lock_guard<std::mutex> lk(g_status_mu);
    *out = g_status;
}

extern "C" void fsr4_live_set_status(const Fsr4LiveStatus *status) {
    if (!status) return;
    {
        std::lock_guard<std::mutex> lk(g_status_mu);
        g_status = *status;
        g_status.reason[sizeof(g_status.reason) - 1] = 0;
        g_status.preset[sizeof(g_status.preset) - 1] = 0;
        g_status.model[sizeof(g_status.model) - 1] = 0;
        g_status.variant[sizeof(g_status.variant) - 1] = 0;
    }
}

extern "C" void fsr4_live_set_inactive(const char *reason) {
    {
        std::lock_guard<std::mutex> lk(g_status_mu);
        g_status.active = 0;
        snprintf(g_status.reason, sizeof g_status.reason, "%s", reason ? reason : "");
        g_status.encodes++;
    }
}

// Record the reason for an inactive encoder.
static int fail_reason(const char *reason) {
    fsr4_live_set_inactive(reason);
    return 0;
}

extern "C" int fsr411_encode_live_frame(const Fsr4LiveFrameV2 *) __attribute__((weak_import));
extern "C" void fsr411_invalidate_owner(void *, void *) __attribute__((weak_import));
extern "C" void fsr411_release_owner(void *, void *) __attribute__((weak_import));
#if defined(MFXSWITCH_BUNDLED_FSR4) && !defined(MFXSWITCH_IOS_LITE)
// Release SDKs ship only the Full encoder. Never bind Lite symbols from another image.
static constexpr int (*fsr412_encode_live_frame)(const Fsr4LiveFrameV2 *) = nullptr;
static constexpr void (*fsr412_invalidate_owner)(void *, void *) = nullptr;
static constexpr void (*fsr412_release_owner)(void *, void *) = nullptr;
#else
extern "C" int fsr412_encode_live_frame(const Fsr4LiveFrameV2 *) __attribute__((weak_import));
extern "C" void fsr412_invalidate_owner(void *, void *) __attribute__((weak_import));
extern "C" void fsr412_release_owner(void *, void *) __attribute__((weak_import));
#endif

void fsr4_invalidate_live_owner(void *device, void *owner) {
    if (fsr411_invalidate_owner) fsr411_invalidate_owner(device, owner);
    if (fsr412_invalidate_owner) fsr412_invalidate_owner(device, owner);
}

void fsr4_release_live_owner(void *device, void *owner) {
    if (fsr411_release_owner) fsr411_release_owner(device, owner);
    if (fsr412_release_owner) fsr412_release_owner(device, owner);
}

static int fail_input_frame(const Fsr4LiveFrame *frame, const char *reason) {
    if (frame) fsr4_invalidate_live_owner(frame->device, frame->owner);
    return fail_reason(reason);
}

static bool surface_matches_texture(Fsr4InputSurface surface, id<MTLTexture> texture, id<MTLDevice> device) {
    return texture && texture.device == device && texture.width == surface.width && texture.height == surface.height;
}

int fsr4_encode_live_frame_v2(const Fsr4LiveFrameV2 *v2) {
    if (!fsr4_live_frame_v2_valid(v2)) return fail_reason("unsupported live frame ABI or truncated frame");
    const Fsr4LiveFrame *f = &v2->frame;
    if (!f->device || !f->commandBuffer || !f->color || !f->depth || !f->motion || !f->output)
        return fail_input_frame(f, "missing scaler textures or command buffer");
    id<MTLDevice> dev = (__bridge id<MTLDevice>)f->device;
    if (!surface_matches_texture(v2->geometry.color, (__bridge id<MTLTexture>)f->color, dev)
        || !surface_matches_texture(v2->geometry.depth, (__bridge id<MTLTexture>)f->depth, dev)
        || !surface_matches_texture(v2->geometry.motion, (__bridge id<MTLTexture>)f->motion, dev)
        || !surface_matches_texture(v2->geometry.output, (__bridge id<MTLTexture>)f->output, dev))
        return fail_input_frame(f, "input geometry/device disagrees with actual textures");
    if (f->exposure && [(__bridge id<MTLTexture>)f->exposure device] != dev)
        return fail_input_frame(f, "exposure texture belongs to a different device");
    // Run a routed bridge encode: 1 = consumed, 0 = the bridge published its
    // own failure status (preserve its reason, do not count the encode
    // twice), -1 = rejected without a status of its own.
    auto runBridge = [&](int (*encode)(const Fsr4LiveFrameV2 *)) -> int {
        Fsr4LiveStatus before = {};
        fsr4_live_get_status(&before);
        if (encode(v2)) return 1;
        Fsr4LiveStatus after = {};
        fsr4_live_get_status(&after);
        return !after.active && after.reason[0] && after.encodes != before.encodes ? 0 : -1;
    };
    if (selectedProfile == 5 || selectedProfile == 7) {
        if (fsr411_invalidate_owner) fsr411_invalidate_owner(f->device, f->owner);
        if (!fsr412_encode_live_frame) return fail_reason("FSR 4.1.2 encoder is not linked");
        const int result = runBridge(fsr412_encode_live_frame);
        if (result >= 0) return result;
        return fail_reason("FSR 4.1.2 rejected frame (see hook.log)");
    }
    if (selectedProfile == 2 || selectedProfile == 4) {
        if (fsr412_invalidate_owner) fsr412_invalidate_owner(f->device, f->owner);
        if (!fsr411_encode_live_frame) return fail_reason("FSR 4.1.1 encoder is not linked");
        const int result = runBridge(fsr411_encode_live_frame);
        if (result >= 0) return result;
        return fail_reason("FSR 4.1.1 rejected frame (see hook.log)");
    }
    return fail_input_frame(f, "Unknown bundled model");
}
