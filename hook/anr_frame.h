// SPDX-License-Identifier: MIT
static NSUInteger optionalExtent(id object, const char *name) {
    SEL sel = sel_registerName(name);
    if (![object respondsToSelector:sel]) return 0;
    return ((NSUInteger(*)(id, SEL))objc_msgSend)(object, sel);
}

static bool byteColor(MTLPixelFormat fmt) {
    return fmt == MTLPixelFormatBGRA8Unorm_sRGB || fmt == MTLPixelFormatRGBA8Unorm_sRGB
        || fmt == MTLPixelFormatRGBA8Unorm || fmt == MTLPixelFormatBGRA8Unorm;
}

// 0 linear, 1 SDR, 2 PQ10, or -1 for an unsupported output format.
static int colorEncoding(MTLPixelFormat format) {
    if (format == MTLPixelFormatRGB10A2Unorm) return 2;
    if (byteColor(format)) return 1;
    return format == MTLPixelFormatRGBA16Float || format == MTLPixelFormatRGB9E5Float
        || format == MTLPixelFormatRG11B10Float ? 0 : -1;
}

static int encodeInterpolation(id object, id command, bool distortion, bool reset) {
    id<MTLFXFrameInterpolatorBase> fg = object;
    if (distortion) {
        fsr4_anr_set_inactive("ANR: distortion texture unsupported");
        return 0;
    }
    Fsr4AnrFrame f = {};
    auto offset = [&](const char *name) {
        // Saturate rather than narrowing an invalid NSUInteger into a valid rect.
        return (uint32_t)MIN(optionalExtent(object, name), (NSUInteger)UINT32_MAX);
    };
    f.colorOffsetX = offset("colorContentOffsetX");
    f.colorOffsetY = offset("colorContentOffsetY");
    f.depthOffsetX = offset("depthContentOffsetX");
    f.depthOffsetY = offset("depthContentOffsetY");
    f.motionOffsetX = offset("motionContentOffsetX");
    f.motionOffsetY = offset("motionContentOffsetY");
    f.outputOffsetX = offset("outputOffsetX");
    f.outputOffsetY = offset("outputOffsetY");
    auto srgbView = [](MTLPixelFormat fmt) {
        return fmt == MTLPixelFormatBGRA8Unorm_sRGB || fmt == MTLPixelFormatRGBA8Unorm_sRGB;
    };
    f.colorIsSrgbView = srgbView(fg.colorTexture.pixelFormat);
    f.outputIsSrgbView = srgbView(fg.outputTexture.pixelFormat);
    f.uiIsSrgbView = srgbView(fg.uiTexture.pixelFormat);
    f.structSize = sizeof(f);
    f.abiVersion = FSR4_ANR_FG_ABI;
    f.owner = (__bridge void *)object;
    f.commandBuffer = (__bridge void *)command;
    f.color = (__bridge void *)fg.colorTexture;
    f.previousColor = (__bridge void *)fg.prevColorTexture;
    f.depth = (__bridge void *)fg.depthTexture;
    f.motion = (__bridge void *)fg.motionTexture;
    f.output = (__bridge void *)fg.outputTexture;
    f.ui = (__bridge void *)fg.uiTexture;
    f.uiComposited = fg.isUITextureComposited;
    f.fence = (__bridge void *)fg.fence;
    f.device = (__bridge void *)fg.colorTexture.device;
    NSUInteger rw = optionalExtent(object, "contentWidth"), rh = optionalExtent(object, "contentHeight");
    if (!rw && !rh) { rw = fg.inputWidth; rh = fg.inputHeight; }
    if (rw > UINT32_MAX || rh > UINT32_MAX || fg.outputWidth > UINT32_MAX || fg.outputHeight > UINT32_MAX) return 0;
    f.rw = (uint32_t)rw;
    f.rh = (uint32_t)rh;
    f.uw = (uint32_t)fg.outputWidth;
    f.uh = (uint32_t)fg.outputHeight;
    f.motionScaleX = fg.motionVectorScaleX;
    f.motionScaleY = fg.motionVectorScaleY;
    f.jitterX = fg.jitterOffsetX;
    f.jitterY = fg.jitterOffsetY;
    f.nearPlane = fg.nearPlane;
    f.farPlane = fg.farPlane;
    f.fieldOfView = fg.fieldOfView;
    f.aspectRatio = fg.aspectRatio;
    f.deltaTime = fg.deltaTime;
    f.reset = reset || fg.shouldResetHistory;
    f.depthReversed = fg.isDepthReversed;
    MTLPixelFormat inputFormat = fg.colorTexture.pixelFormat;
    MTLPixelFormat format = fg.outputTexture.pixelFormat;
    // Only the precomposited adapter can determine a float hudless input's
    // transfer function from the backbuffer. Keep ambiguous mixtures out.
    bool matchedHudless = f.ui && f.uiComposited && inputFormat == MTLPixelFormatRGBA16Float
        && (byteColor(format) || format == MTLPixelFormatRGB10A2Unorm);
    if (inputFormat != format && !(byteColor(inputFormat) && byteColor(format)) && !matchedHudless) {
        fsr4_anr_set_inactive("ANR: input/output color formats differ");
        return 0;
    }
    f.colorEncoding = colorEncoding(format);
    if (f.colorEncoding < 0) {
        fsr4_anr_set_inactive("ANR: color format unsupported");
        return 0;
    }
    if (const char *encoding = getenv("FSR4_ANR_COLOR")) {
        if (*encoding) {
            if (!strcmp(encoding, "linear")) f.colorEncoding = 0;
            else if (!strcmp(encoding, "srgb")) f.colorEncoding = 1;
            else if (!strcmp(encoding, "pq10")) f.colorEncoding = 2;
            else {
                fsr4_anr_set_inactive("ANR: FSR4_ANR_COLOR must be linear, srgb or pq10");
                return 0;
            }
        }
    }
    return fsr4_anr_encode_frame(&f);
}
