// SPDX-License-Identifier: MIT
#pragma once
#import "fsr4_temporal_bridge.h"
#import "fsr4_temporal.h"

// Keep the object the game created. Only a classic scaler can switch to a
// private variant. Metal 4 must keep its compiler and command buffer contract.
static void switch_mode(id scaler, Fsr4OwnerLifetime *owner, UpscalerMode mode) {
    owner->mode = mode;
    memset(&owner->window, 0, sizeof(owner->window));
    owner->sampler = nil;
    owner->fallback = NO;
    owner.alternate = nil;
    if (mode >= ModeSystem) return;
    NSString *variant = mode == ModeV3 ? @"V3" : mode == ModeV4 ? @"V4" : @"BBR";
    if (owner.descriptor) {
        if (object_getClass(scaler) == NSClassFromString([@"_MFXTemporalScalingEffect" stringByAppendingString:variant]))
            return;
        owner.alternate = fsr4_temporal(variant, owner.device, owner.descriptor);
        if (owner.alternate) return;
    }
    owner->fallback = YES;
    hook_log("MetalFX %s unavailable for this scaler, using system MetalFX", variant.UTF8String);
}

static BOOL prepare_alternate(id<MTLFXTemporalScaler> s, Fsr4OwnerLifetime *owner, BOOL switched) {
    id<MTLFXTemporalScaler> t = owner.alternate;
    @try {
        t.inputContentWidth = s.inputContentWidth;
        t.inputContentHeight = s.inputContentHeight;
        t.colorTexture = s.colorTexture;
        t.depthTexture = s.depthTexture;
        t.motionTexture = s.motionTexture;
        t.outputTexture = s.outputTexture;
        t.exposureTexture = s.exposureTexture;
        if (owner.descriptor.reactiveMaskTextureEnabled) t.reactiveMaskTexture = s.reactiveMaskTexture;
        t.preExposure = s.preExposure;
        t.jitterOffsetX = s.jitterOffsetX;
        t.jitterOffsetY = s.jitterOffsetY;
        t.motionVectorScaleX = s.motionVectorScaleX;
        t.motionVectorScaleY = s.motionVectorScaleY;
        if (owner->input.depthReversedSel)
            t.depthReversed = ((BOOL (*)(id, SEL))objc_msgSend)(s, owner->input.depthReversedSel);
        if (owner->input.hasFence) t.fence = s.fence;
        if (@available(macOS 27.0, *)) {
            if (owner->input.offsets[0]) t.colorContentOffsetX = s.colorContentOffsetX;
            if (owner->input.offsets[1]) t.colorContentOffsetY = s.colorContentOffsetY;
            if (owner->input.offsets[2]) t.depthContentOffsetX = s.depthContentOffsetX;
            if (owner->input.offsets[3]) t.depthContentOffsetY = s.depthContentOffsetY;
            if (owner->input.offsets[4]) t.motionContentOffsetX = s.motionContentOffsetX;
            if (owner->input.offsets[5]) t.motionContentOffsetY = s.motionContentOffsetY;
            if (owner->input.offsets[6]) t.outputOffsetX = s.outputOffsetX;
            if (owner->input.offsets[7]) t.outputOffsetY = s.outputOffsetY;
            if (owner.descriptor.reactiveMaskTextureEnabled) {
                t.reactiveMaskContentOffsetX = s.reactiveMaskContentOffsetX;
                t.reactiveMaskContentOffsetY = s.reactiveMaskContentOffsetY;
            }
        }
        t.reset = switched || s.reset;
        return YES;
    } @catch (NSException *error) {
        hook_log("MetalFX variant rejected input: %s", error.reason.UTF8String);
        return NO;
    }
}
