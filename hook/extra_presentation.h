// SPDX-License-Identifier: MIT
static std::mutex presentMutex;
static thread_local bool g_inExtraPresent = false;

struct ScopedExtraPresentGuard {
    bool prev;
    ScopedExtraPresentGuard() : prev(g_inExtraPresent) { g_inExtraPresent = true; }
    ~ScopedExtraPresentGuard() { g_inExtraPresent = prev; }
};

// ---------- 3x Extra-Frame Presentation Blit & Queue Hooks ----------

constexpr unsigned kPresentSlots = 8u;

struct Metal4PresentSlot {
    id<MTL4CommandAllocator> allocator = nil;
    id<MTL4CommandBuffer> command = nil;
    id<MTL4ArgumentTable> argTable = nil;
    id<MTLResidencySet> residency = nil;
    MTL4RenderPassDescriptor *renderPassDesc = nil;
    std::array<uintptr_t, 2> residencyKey = {};
    id<MTLTexture> retainedSrc = nil;
    id<MTLTexture> retainedDst = nil;
    uint64_t signalValue = 0;
    PresentTicket ticket = {};
    bool inFlight = false;
};

struct PresentResources {
    id<MTLLibrary> helperLib = nil;
    std::map<MTLPixelFormat, id<MTLRenderPipelineState>> renderPSOs;
    id<MTLSharedEvent> event = nil;
    uint64_t nextSignal = 1;
    Metal4PresentSlot m4Slots[kPresentSlots];
    unsigned nextM4Slot = 0;
};

static std::map<uintptr_t, PresentResources> g_presentRes;
// Metal 4: drawable ptr -> queue4, and device ptr -> last active queue4
static std::map<uintptr_t, __weak id<MTL4CommandQueue>> g_drawableQueue4;
static std::map<uintptr_t, __weak id<MTL4CommandQueue>> g_deviceQueue4;
// Metal 3: commandBuffer ptr -> pending extra frame to commit right after originalCommit
struct Metal3PendingCommit {
    id drawable1 = nil;
    id<MTLTexture> extraTex = nil;
    double stepSec = 0.0;
    PresentTicket ticket = {};
};
static std::map<uintptr_t, Metal3PendingCommit> g_m3PendingCommit;

static std::atomic<bool> g_drawableHooked{false};
static IMP g_origDrawablePresent = NULL;
static IMP g_origDrawablePresentAfter = NULL;

static std::map<Class, IMP> g_origQueue4SignalDrawable;
static std::map<Class, IMP> g_origCB3Present;
static std::map<Class, IMP> g_origCB3PresentAfter;
static std::map<Class, IMP> g_origCB3Commit;

static id<MTLRenderPipelineState> getPresentPSO(id<MTLDevice> device, MTLPixelFormat fmt, PresentResources &res) {
    auto it = res.renderPSOs.find(fmt);
    if (it != res.renderPSOs.end()) return it->second;
    if (!res.helperLib) {
        res.helperLib = presentationLibrary(device);
        if (!res.helperLib) return nil;
    }
    id<MTLFunction> vs = [res.helperLib newFunctionWithName:@"anr_present_vs"];
    id<MTLFunction> fs = [res.helperLib newFunctionWithName:@"anr_present_fs"];
    if (!vs || !fs) return nil;
    MTLRenderPipelineDescriptor *rpd = [MTLRenderPipelineDescriptor new];
    rpd.vertexFunction = vs;
    rpd.fragmentFunction = fs;
    rpd.colorAttachments[0].pixelFormat = fmt;
    NSError *err = nil;
    id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:rpd error:&err];
    if (pso) res.renderPSOs[fmt] = pso;
    return pso;
}

static bool initMetal4PresentResources(id<MTLDevice> device, PresentResources &res) {
    if (!res.event) {
        res.event = [device newSharedEvent];
        if (!res.event) return false;
    }
    for (auto &s : res.m4Slots) {
        if (s.allocator) continue;
        NSError *err = nil;
        s.allocator = [device newCommandAllocator];
        s.command = [device newCommandBuffer];
        MTL4ArgumentTableDescriptor *td = [MTL4ArgumentTableDescriptor new];
        td.maxTextureBindCount = 1;
        s.argTable = [device newArgumentTableWithDescriptor:td error:&err];
        MTLResidencySetDescriptor *rd = [MTLResidencySetDescriptor new];
        rd.initialCapacity = 4;
        s.residency = [device newResidencySetWithDescriptor:rd error:&err];
        s.renderPassDesc = [MTL4RenderPassDescriptor new];
        s.renderPassDesc.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        s.renderPassDesc.colorAttachments[0].storeAction = MTLStoreActionStore;
        if (!s.allocator || !s.command || !s.argTable || !s.residency || !s.renderPassDesc) return false;
    }
    return true;
}

static void retireCompletedM4SlotsLocked(PresentResources &res, PresentTicket *retiredTickets, unsigned &retiredCount) {
    if (!res.event) return;
    const uint64_t signaled = res.event.signaledValue;
    for (auto &s : res.m4Slots) {
        if (s.inFlight && signaled >= s.signalValue) {
            if (retiredCount < kPresentSlots) retiredTickets[retiredCount++] = s.ticket;
            s.inFlight = false;
            s.ticket = {};
            s.retainedSrc = nil;
            s.retainedDst = nil;
        }
    }
}

static void retireCompletedM4SlotsForDevice(id<MTLDevice> device) {
    if (!device) return;
    PresentTicket retired[kPresentSlots] = {};
    unsigned retiredCount = 0;
    {
        std::lock_guard<std::mutex> lock(presentMutex);
        auto it = g_presentRes.find((uintptr_t)(__bridge void *)device);
        if (it != g_presentRes.end()) retireCompletedM4SlotsLocked(it->second, retired, retiredCount);
    }
    for (unsigned i = 0; i < retiredCount; ++i) releaseExtraTicket(retired[i], 1);
}

static id acquireExtraDrawable(id drawable1, id<MTLDevice> device, double *outWaitSec) {
    if (outWaitSec) *outWaitSec = 0.0;
    SEL layerSel = @selector(layer);
    if (!drawable1 || ![drawable1 respondsToSelector:layerSel]) return nil;
    id layer = ((id(*)(id, SEL))objc_msgSend)(drawable1, layerSel);
    if (!layer) return nil;
    SEL maxCountSel = @selector(maximumDrawableCount);
    SEL setMaxCountSel = @selector(setMaximumDrawableCount:);
    if ([layer respondsToSelector:maxCountSel] && [layer respondsToSelector:setMaxCountSel]) {
        NSUInteger cur = ((NSUInteger(*)(id, SEL))objc_msgSend)(layer, maxCountSel);
        if (cur < 3) {
            @try {
                ((void(*)(id, SEL, NSUInteger))objc_msgSend)(layer, setMaxCountSel, (NSUInteger)3);
            } @catch (NSException *) {}
        }
    }
    SEL nextSel = @selector(nextDrawable);
    if (![layer respondsToSelector:nextSel]) return nil;
    const auto t0 = std::chrono::steady_clock::now();
    id d2 = ((id(*)(id, SEL))objc_msgSend)(layer, nextSel);
    const double waitSec = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    if (outWaitSec) *outWaitSec = waitSec;
    if (waitSec > 0.0015) {
        reportPresentStall((__bridge void *)device, waitSec);
    }
    if (!d2) return nil;
    SEL texSel = @selector(texture);
    id<MTLTexture> dst = [d2 respondsToSelector:texSel] ? ((id<MTLTexture>(*)(id, SEL))objc_msgSend)(d2, texSel) : nil;
    if (!dst || dst.device != device || dst.width < 64 || dst.height < 64) return nil;
    return d2;
}

static bool layerFramebufferOnly(id drawable) {
    SEL layerSel = @selector(layer);
    if (!drawable || ![drawable respondsToSelector:layerSel]) return true;
    id layer = ((id(*)(id, SEL))objc_msgSend)(drawable, layerSel);
    SEL fbSel = @selector(framebufferOnly);
    if (layer && [layer respondsToSelector:fbSel]) {
        return ((BOOL(*)(id, SEL))objc_msgSend)(layer, fbSel) != NO;
    }
    return true;
}

static void submitExtraMetal4(id<MTLDevice> device, id<MTL4CommandQueue> queue4, id drawable1,
                              id<MTLTexture> extraTex, double stepSec, PresentTicket ticket) {
    if (!device || !queue4 || !drawable1 || !extraTex) {
        releaseExtraTicket(ticket, 0);
        return;
    }
    ScopedExtraPresentGuard guard;
    double waitSec = 0.0;
    id d2 = acquireExtraDrawable(drawable1, device, &waitSec);
    if (!d2) {
        releaseExtraTicket(ticket, 0);
        return;
    }
    // If nextDrawable already blocked heavily, present immediately to drain backlog.
    if (waitSec > 0.012) stepSec = 0.0;
    id<MTLTexture> dst = ((id<MTLTexture>(*)(id, SEL))objc_msgSend)(d2, @selector(texture));

    PresentTicket retired[kPresentSlots] = {};
    unsigned retiredCount = 0;
    id<MTL4CommandBuffer> cmd = nil;
    id<MTLSharedEvent> ev = nil;
    uint64_t sigVal = 0;
    bool ready = false;
    {
        std::lock_guard<std::mutex> lock(presentMutex);
        auto &res = g_presentRes[(uintptr_t)(__bridge void *)device];
        if (initMetal4PresentResources(device, res)) {
            retireCompletedM4SlotsLocked(res, retired, retiredCount);

            Metal4PresentSlot *slot = nullptr;
            for (unsigned i = 0; i < kPresentSlots; ++i) {
                auto &cand = res.m4Slots[(res.nextM4Slot + i) % kPresentSlots];
                if (!cand.inFlight) {
                    slot = &cand;
                    res.nextM4Slot = (res.nextM4Slot + i + 1) % kPresentSlots;
                    break;
                }
            }
            if (slot) {
                const bool fbOnly = layerFramebufferOnly(d2);
                const bool exactCopy = !fbOnly && extraTex.pixelFormat == dst.pixelFormat
                    && extraTex.width == dst.width && extraTex.height == dst.height;

                id<MTLRenderPipelineState> pso = exactCopy ? nil : getPresentPSO(device, dst.pixelFormat, res);
                if (exactCopy || pso) {
                    const std::array<uintptr_t, 2> nextKey = {
                        (uintptr_t)(__bridge void *)extraTex,
                        (uintptr_t)(__bridge void *)dst,
                    };
                    if (slot->residencyKey != nextKey) {
                        [slot->residency removeAllAllocations];
                        [slot->residency addAllocation:extraTex];
                        [slot->residency addAllocation:dst];
                        [slot->residency commit];
                        slot->residencyKey = nextKey;
                    }

                    [slot->allocator reset];
                    [slot->command beginCommandBufferWithAllocator:slot->allocator];
                    [slot->command useResidencySet:slot->residency];

                    bool encoded = false;
                    if (exactCopy) {
                        id<MTL4ComputeCommandEncoder> cenc = [slot->command computeCommandEncoder];
                        if (cenc) {
                            [cenc barrierAfterQueueStages:MTLStageDispatch beforeStages:MTLStageBlit visibilityOptions:MTL4VisibilityOptionDevice];
                            [cenc copyFromTexture:extraTex toTexture:dst];
                            [cenc endEncoding];
                            encoded = true;
                        }
                    } else {
                        slot->renderPassDesc.colorAttachments[0].texture = dst;
                        id<MTL4RenderCommandEncoder> renc = [slot->command renderCommandEncoderWithDescriptor:slot->renderPassDesc];
                        if (renc) {
                            [renc barrierAfterQueueStages:MTLStageDispatch beforeStages:MTLStageFragment visibilityOptions:MTL4VisibilityOptionDevice];
                            [renc setRenderPipelineState:pso];
                            [slot->argTable setTexture:extraTex.gpuResourceID atIndex:0];
                            [renc setArgumentTable:slot->argTable atStages:MTLRenderStageFragment];
                            [renc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                            [renc endEncoding];
                            encoded = true;
                        }
                    }
                    [slot->command endCommandBuffer];
                    if (encoded) {
                        sigVal = res.nextSignal++;
                        slot->retainedSrc = extraTex;
                        slot->retainedDst = dst;
                        slot->signalValue = sigVal;
                        slot->ticket = ticket;
                        slot->inFlight = true;
                        cmd = slot->command;
                        ev = res.event;
                        ready = true;
                    }
                }
            }
        }
    }
    // Release completed tickets and submit to Metal 4 queue AFTER unlocking presentMutex
    // (signalDrawable: re-enters hookedQueue4SignalDrawable which locks presentMutex).
    for (unsigned i = 0; i < retiredCount; ++i) releaseExtraTicket(retired[i], 1);
    if (!ready) {
        releaseExtraTicket(ticket, 0);
        return;
    }

    [queue4 waitForDrawable:d2];
    id<MTL4CommandBuffer> cbs[] = {cmd};
    [queue4 commit:cbs count:1];
    [queue4 signalEvent:ev value:sigVal];
    [queue4 signalDrawable:d2];
    if (stepSec > 0.0 && [d2 respondsToSelector:@selector(presentAfterMinimumDuration:)]) {
        ((void(*)(id, SEL, CFTimeInterval))objc_msgSend)(d2, @selector(presentAfterMinimumDuration:), stepSec);
    } else {
        ((void(*)(id, SEL))objc_msgSend)(d2, @selector(present));
    }
}

static void submitExtraMetal3(id<MTLCommandQueue> queue3, id drawable1,
                              id<MTLTexture> extraTex, double stepSec, PresentTicket ticket) {
    if (!queue3 || !drawable1 || !extraTex) {
        releaseExtraTicket(ticket, 0);
        return;
    }
    ScopedExtraPresentGuard guard;
    id<MTLDevice> device = queue3.device;
    double waitSec = 0.0;
    id d2 = acquireExtraDrawable(drawable1, device, &waitSec);
    if (!d2) {
        releaseExtraTicket(ticket, 0);
        return;
    }
    if (waitSec > 0.012) stepSec = 0.0;
    id<MTLTexture> dst = ((id<MTLTexture>(*)(id, SEL))objc_msgSend)(d2, @selector(texture));
    const bool fbOnly = layerFramebufferOnly(d2);
    const bool exactCopy = !fbOnly && extraTex.pixelFormat == dst.pixelFormat
        && extraTex.width == dst.width && extraTex.height == dst.height;

    id<MTLRenderPipelineState> pso = nil;
    if (!exactCopy) {
        std::lock_guard<std::mutex> lock(presentMutex);
        auto &res = g_presentRes[(uintptr_t)(__bridge void *)device];
        pso = getPresentPSO(device, dst.pixelFormat, res);
        if (!pso) {
            releaseExtraTicket(ticket, 0);
            return;
        }
    }

    id<MTLCommandBuffer> cb2 = [queue3 commandBuffer];
    if (!cb2) {
        releaseExtraTicket(ticket, 0);
        return;
    }
    bool encoded = false;
    if (exactCopy) {
        id<MTLBlitCommandEncoder> benc = [cb2 blitCommandEncoder];
        if (benc) {
            [benc copyFromTexture:extraTex toTexture:dst];
            [benc endEncoding];
            encoded = true;
        }
    } else {
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = dst;
        rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> renc = [cb2 renderCommandEncoderWithDescriptor:rp];
        if (renc) {
            [renc setRenderPipelineState:pso];
            [renc setFragmentTexture:extraTex atIndex:0];
            [renc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [renc endEncoding];
            encoded = true;
        }
    }
    if (!encoded) {
        releaseExtraTicket(ticket, 0);
        return;
    }

    id<MTLTexture> keepSrc = extraTex;
    [cb2 addCompletedHandler:^(id<MTLCommandBuffer> done) {
        (void)keepSrc;
        releaseExtraTicket(ticket, done.status == MTLCommandBufferStatusCompleted ? 1 : 0);
    }];
    if (stepSec > 0.0) {
        [cb2 presentDrawable:d2 afterMinimumDuration:stepSec];
    } else {
        [cb2 presentDrawable:d2];
    }
    [cb2 commit];
}

// Metal 4 hooks: queue4 signalDrawable: + CAMetalDrawable present / presentAfterMinimumDuration:
static void hookedQueue4SignalDrawable(id self, SEL sel, id drawable) {
    IMP orig = NULL;
    {
        std::lock_guard<std::mutex> lock(presentMutex);
        for (Class c = object_getClass(self); c && !orig; c = class_getSuperclass(c)) {
            auto it = g_origQueue4SignalDrawable.find(c);
            if (it != g_origQueue4SignalDrawable.end()) orig = it->second;
        }
        if (!g_inExtraPresent && presentationActive() && drawable) {
            id<MTL4CommandQueue> q4 = self;
            g_drawableQueue4[(uintptr_t)(__bridge void *)drawable] = q4;
            if (q4.device) {
                g_deviceQueue4[(uintptr_t)(__bridge void *)q4.device] = q4;
            }
        }
    }
    if (orig) ((void(*)(id, SEL, id))orig)(self, sel, drawable);
}

static void handleDrawablePresent(id self, SEL, bool hasDuration, CFTimeInterval duration) {
    auto callOriginal = [&](bool useDur, CFTimeInterval dur) {
        if (useDur && g_origDrawablePresentAfter) {
            ((void(*)(id, SEL, CFTimeInterval))g_origDrawablePresentAfter)(self, @selector(presentAfterMinimumDuration:), dur);
        } else if (g_origDrawablePresent) {
            ((void(*)(id, SEL))g_origDrawablePresent)(self, @selector(present));
        }
    };

    if (g_inExtraPresent || !presentationActive()) {
        callOriginal(hasDuration, duration);
        return;
    }

    id<MTLTexture> tex = [self respondsToSelector:@selector(texture)]
        ? ((id<MTLTexture>(*)(id, SEL))objc_msgSend)(self, @selector(texture)) : nil;
    id<MTLDevice> dev = tex ? tex.device : nil;
    if (!dev || tex.width < 64 || tex.height < 64) {
        callOriginal(hasDuration, duration);
        return;
    }

    id<MTL4CommandQueue> q4 = nil;
    {
        std::lock_guard<std::mutex> lock(presentMutex);
        auto it = g_drawableQueue4.find((uintptr_t)(__bridge void *)self);
        if (it != g_drawableQueue4.end()) {
            q4 = it->second;
            g_drawableQueue4.erase(it);
        } else {
            auto dit = g_deviceQueue4.find((uintptr_t)(__bridge void *)dev);
            if (dit != g_deviceQueue4.end()) q4 = dit->second;
        }
    }
    // If no Metal 4 queue signaled this drawable, Metal 3 handles it via MTLCommandBuffer hooks.
    if (!q4) {
        callOriginal(hasDuration, duration);
        return;
    }

    void *extraRaw = nullptr;
    double stepSec = 0.0;
    PresentTicket ticket = {};
    const int event = onPresentEvent((__bridge void *)dev, &extraRaw, &stepSec, &ticket);
    if (event == 1 && extraRaw) {
        id<MTLTexture> extraTex = (__bridge_transfer id<MTLTexture>)extraRaw;
        // Present I_{1/3} with 1/3 pacing, then immediately submit & present I_{2/3}.
        const double pace = stepSec > 0.0 ? stepSec : duration;
        callOriginal(pace > 0.0, pace);
        submitExtraMetal4(dev, q4, self, extraTex, stepSec, ticket);
        return;
    }
    if (event == 2 && stepSec > 0.0) {
        // OutputReal (R_n) following inserted I_{2/3}: pace with stepSec.
        callOriginal(true, stepSec);
        return;
    }
    callOriginal(hasDuration, duration);
}

static void hookedDrawablePresent(id self, SEL sel) {
    handleDrawablePresent(self, sel, false, 0.0);
}

static void hookedDrawablePresentAfter(id self, SEL sel, CFTimeInterval duration) {
    handleDrawablePresent(self, sel, true, duration);
}

// Metal 3 hooks: MTLCommandBuffer presentDrawable* + commit
static IMP findCB3Orig(const std::map<Class, IMP> &table, id obj) {
    for (Class c = object_getClass(obj); c; c = class_getSuperclass(c)) {
        auto it = table.find(c);
        if (it != table.end()) return it->second;
    }
    return NULL;
}

static void handleCB3Present(id self, SEL, id drawable, bool hasDuration, CFTimeInterval duration) {
    IMP origPlain = NULL, origAfter = NULL;
    {
        std::lock_guard<std::mutex> lock(presentMutex);
        origPlain = findCB3Orig(g_origCB3Present, self);
        origAfter = findCB3Orig(g_origCB3PresentAfter, self);
    }
    auto callOriginal = [&](bool useDur, CFTimeInterval dur) {
        if (useDur && origAfter) {
            ((void(*)(id, SEL, id, CFTimeInterval))origAfter)(self, @selector(presentDrawable:afterMinimumDuration:), drawable, dur);
        } else if (origPlain) {
            ((void(*)(id, SEL, id))origPlain)(self, @selector(presentDrawable:), drawable);
        }
    };

    if (g_inExtraPresent || !presentationActive() || !drawable) {
        callOriginal(hasDuration, duration);
        return;
    }

    id<MTLCommandBuffer> cb = self;
    id<MTLDevice> dev = cb.device;
    void *extraRaw = nullptr;
    double stepSec = 0.0;
    PresentTicket ticket = {};
    const int event = onPresentEvent((__bridge void *)dev, &extraRaw, &stepSec, &ticket);
    if (event == 1 && extraRaw) {
        id<MTLTexture> extraTex = (__bridge_transfer id<MTLTexture>)extraRaw;
        const double pace = stepSec > 0.0 ? stepSec : duration;
        callOriginal(pace > 0.0, pace);
        std::lock_guard<std::mutex> lock(presentMutex);
        g_m3PendingCommit[(uintptr_t)(__bridge void *)self] = {drawable, extraTex, stepSec, ticket};
        return;
    }
    if (event == 2 && stepSec > 0.0) {
        callOriginal(true, stepSec);
        return;
    }
    callOriginal(hasDuration, duration);
}

static void hookedCB3Present(id self, SEL sel, id drawable) {
    handleCB3Present(self, sel, drawable, false, 0.0);
}

static void hookedCB3PresentAfter(id self, SEL sel, id drawable, CFTimeInterval duration) {
    handleCB3Present(self, sel, drawable, true, duration);
}

static void hookedCB3Commit(id self, SEL sel) {
    IMP orig = NULL;
    Metal3PendingCommit pending = {};
    bool hasPending = false;
    {
        std::lock_guard<std::mutex> lock(presentMutex);
        orig = findCB3Orig(g_origCB3Commit, self);
        auto it = g_m3PendingCommit.find((uintptr_t)(__bridge void *)self);
        if (it != g_m3PendingCommit.end()) {
            pending = it->second;
            hasPending = true;
            g_m3PendingCommit.erase(it);
        }
    }
    if (orig) ((void(*)(id, SEL))orig)(self, sel);
    if (hasPending) {
        id<MTLCommandBuffer> cb = self;
        submitExtraMetal3(cb.commandQueue, pending.drawable1, pending.extraTex, pending.stepSec, pending.ticket);
    }
}

static void ensurePresentHooks(id<MTLDevice> device, id commandBuffer) {
    if (!presentationActive() || !device) return;
    std::lock_guard<std::mutex> lock(presentMutex);

    if (!g_drawableHooked.load(std::memory_order_relaxed)) {
        Class dCls = objc_getClass("CAMetalDrawable");
        if (dCls) {
            Method m1 = class_getInstanceMethod(dCls, @selector(present));
            Method m2 = class_getInstanceMethod(dCls, @selector(presentAfterMinimumDuration:));
            if (m1 && method_getImplementation(m1) != (IMP)hookedDrawablePresent) {
                g_origDrawablePresent = method_getImplementation(m1);
                method_setImplementation(m1, (IMP)hookedDrawablePresent);
            }
            if (m2 && method_getImplementation(m2) != (IMP)hookedDrawablePresentAfter) {
                g_origDrawablePresentAfter = method_getImplementation(m2);
                method_setImplementation(m2, (IMP)hookedDrawablePresentAfter);
            }
            g_drawableHooked.store(true, std::memory_order_release);
            logHook("3x presentation hook ready on", dCls);
        }
    }

    const bool isM4 = commandBuffer && [commandBuffer respondsToSelector:@selector(useResidencySet:)]
        && ![commandBuffer respondsToSelector:@selector(addCompletedHandler:)];
    if (isM4) {
        if ([device respondsToSelector:@selector(newMTL4CommandQueue)]) {
            id<MTL4CommandQueue> probeQ4 = [device newMTL4CommandQueue];
            if (probeQ4) {
                Class q4Cls = object_getClass(probeQ4);
                if (q4Cls && !g_origQueue4SignalDrawable.count(q4Cls)) {
                    SEL sigSel = @selector(signalDrawable:);
                    Method ms = class_getInstanceMethod(q4Cls, sigSel);
                    if (ms && method_getImplementation(ms) != (IMP)hookedQueue4SignalDrawable) {
                        IMP orig = method_getImplementation(ms);
                        g_origQueue4SignalDrawable[q4Cls] = orig;
                        class_addMethod(q4Cls, sigSel, orig, method_getTypeEncoding(ms));
                        method_setImplementation(class_getInstanceMethod(q4Cls, sigSel), (IMP)hookedQueue4SignalDrawable);
                        logHook("3x Metal 4 queue hook ready on", q4Cls);
                    }
                }
            }
        }
    } else if (commandBuffer) {
        Class cbCls = object_getClass(commandBuffer);
        if (cbCls && !g_origCB3Commit.count(cbCls)) {
            auto hookM = [&](SEL s, IMP repl, std::map<Class, IMP> &store) {
                Method m = class_getInstanceMethod(cbCls, s);
                if (m && method_getImplementation(m) != repl) {
                    IMP orig = method_getImplementation(m);
                    store[cbCls] = orig;
                    class_addMethod(cbCls, s, orig, method_getTypeEncoding(m));
                    method_setImplementation(class_getInstanceMethod(cbCls, s), repl);
                }
            };
            hookM(@selector(presentDrawable:), (IMP)hookedCB3Present, g_origCB3Present);
            hookM(@selector(presentDrawable:afterMinimumDuration:), (IMP)hookedCB3PresentAfter, g_origCB3PresentAfter);
            hookM(@selector(commit), (IMP)hookedCB3Commit, g_origCB3Commit);
            logHook("3x Metal 3 commandBuffer hook ready on", cbCls);
        }
    }
}
