// Loaded by D3DMetal (LC_LOAD_DYLIB): either the bottle's copy (CrossOver
// 24/25) or CrossOver's own framework (26+). Swizzles only the temporal
// scaler D3DMetal creates for DLSS. Spatial and denoise stay on MetalFX;
// optional frame generation is handled separately by anr_metalfx.mm.
// FSR4_ROOT must be set (only FSR 4 bottles set it), then FSR4_REPLACE=1 is
// the switch; until the encoder returns success the original encode still
// runs, so a bad build does not black the frame.
// Optional Netal SR uses the same router, not a second swizzle.

#import "fsr4_temporal_bridge.h"
#import "fsr4_variants.h"
extern void fsr4_display_attach_device(void *) __attribute__((weak_import));

static UpscalerMode current_mode(void);

static IMP g_orig_new = NULL;
static IMP g_orig_new4 = NULL;
static BOOL g_replace_enabled = YES;
static const void *kLifetimeAssoc = &kLifetimeAssoc;

typedef struct { Class cls; IMP imp; } EncodeSlot;
static EncodeSlot g_encode[4];

static IMP orig_encode(Class cls) {
    @synchronized([MTLFXTemporalScalerDescriptor class]) {
        for(Class current=cls;current;current=class_getSuperclass(current))
            for (int i = 0; i < 4; i++)
                if (g_encode[i].cls == current) return g_encode[i].imp;
    }
    return NULL;
}

static void remember_flags(id scaler, id desc, id<MTLDevice> device) {
    if (!scaler) return;
    if (fsr4_display_attach_device && device) fsr4_display_attach_device((__bridge void *)device);
    Fsr4OwnerLifetime *lifetime = make_lifetime(scaler, desc, device);
    objc_setAssociatedObject(scaler, kLifetimeAssoc, lifetime, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Metal 4 has no command-buffer completion handler. Mark only sampled buffers
// and signal a private event after their actual submission. Never append a
// callback to game-owned commit options (they can be reused across frames).
@interface FSR4Metal4Sampler : FSR4Sampler {
@public
    id<MTL4CounterHeap> heap;
    id<MTLSharedEvent> event;
    uint64_t frequency, sequence;
}
@end
@implementation FSR4Metal4Sampler
@end

static char kMetal4Sample;
static void signal_sample(id<MTL4CommandQueue> queue, FSR4Metal4Sampler *sample) {
    static MTLSharedEventListener *listener;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ listener = [MTLSharedEventListener new]; });
    uint64_t token = ++sample->sequence;
    [sample->event notifyListener:listener atValue:token block:^(id<MTLSharedEvent> ev, uint64_t value) {
        NSData *data = [sample->heap resolveCounterRange:NSMakeRange(0, 2)];
        if (data.length == 2 * sizeof(MTL4TimestampHeapEntry)) {
            const MTL4TimestampHeapEntry *t = data.bytes;
            uint64_t a = t[0].timestamp, b = t[1].timestamp;
            if (a && b > a && b - a < sample->frequency)
                sample->cost = (uint64_t)((b - a) * 1e9 / sample->frequency);
        }
        atomic_store(&sample->busy, false);
    }];
    [queue signalEvent:sample->event value:token];
}

typedef const id<MTL4CommandBuffer> *FSR4Buffers;
static NSArray *take_samples(FSR4Buffers buffers, NSUInteger count) {
    NSMutableArray *pending = nil;
    for (NSUInteger i = 0; i < count; ++i) {
        FSR4Metal4Sampler *sample = objc_getAssociatedObject(buffers[i], &kMetal4Sample);
        if (!sample) continue;
        if (!pending) pending = [NSMutableArray array];
        [pending addObject:sample];
        // Detach before calling Metal. One commit overload can call the other.
        objc_setAssociatedObject(buffers[i], &kMetal4Sample, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return pending;
}

static BOOL observe_metal4_commits(id<MTLDevice> device) {
    static Class observed;
    @synchronized([FSR4Metal4Sampler class]) {
        if (observed) return YES;
        Class cls = object_getClass([device newMTL4CommandQueue]);
        SEL plain = @selector(commit:count:), options = @selector(commit:count:options:);
        Method a = class_getInstanceMethod(cls, plain), b = class_getInstanceMethod(cls, options);
        if (!a || !b) return NO;
        typedef void (*Commit)(id, SEL, FSR4Buffers, NSUInteger);
        typedef void (*CommitOptions)(id, SEL, FSR4Buffers, NSUInteger, MTL4CommitOptions *);
        Commit original = (Commit)method_getImplementation(a);
        CommitOptions configured = (CommitOptions)method_getImplementation(b);
        IMP first = imp_implementationWithBlock(^(id queue, FSR4Buffers buffers, NSUInteger count) {
            NSArray *pending = take_samples(buffers, count);
            original(queue, plain, buffers, count);
            for (FSR4Metal4Sampler *sample in pending) signal_sample(queue, sample);
        });
        IMP second = imp_implementationWithBlock(^(id queue, FSR4Buffers buffers, NSUInteger count, MTL4CommitOptions *opts) {
            NSArray *pending = take_samples(buffers, count);
            configured(queue, options, buffers, count, opts);
            for (FSR4Metal4Sampler *sample in pending) signal_sample(queue, sample);
        });
        class_replaceMethod(cls, plain, first, method_getTypeEncoding(a));
        class_replaceMethod(cls, options, second, method_getTypeEncoding(b));
        observed = cls;
        return YES;
    }
}

static FSR4Metal4Sampler *begin_metal4_sample(Fsr4OwnerLifetime *owner, id<MTL4CommandBuffer> cb) {
    if (!owner->sampler) {
        FSR4Metal4Sampler *s = [FSR4Metal4Sampler new];
        owner->sampler = s;
        s->frequency = [owner.device queryTimestampFrequency];
        MTL4CounterHeapDescriptor *d = [MTL4CounterHeapDescriptor new];
        d.type = MTL4CounterHeapTypeTimestamp;
        d.count = 2;
        s->heap = [owner.device newCounterHeapWithDescriptor:d error:NULL];
        s->event = [owner.device newSharedEvent];
        if (!s->frequency || !s->event || !s->heap || !observe_metal4_commits(owner.device)) s->heap = nil;
    }
    FSR4Metal4Sampler *s = (FSR4Metal4Sampler *)owner->sampler;
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    if (!s->heap || atomic_load(&s->busy) || s->cost || now - s->time < 50000000 ||
        objc_getAssociatedObject(cb, &kMetal4Sample)) return nil;
    atomic_store(&s->busy, true);
    s->time = now;
    [s->heap invalidateCounterRange:NSMakeRange(0, 2)];
    [cb writeTimestampIntoHeap:s->heap atIndex:0];
    return s;
}

static void finish_metal4_sample(FSR4Metal4Sampler *s, id<MTL4CommandBuffer> cb) {
    [cb writeTimestampIntoHeap:s->heap atIndex:1];
    objc_setAssociatedObject(cb, &kMetal4Sample, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void hooked_encode(id self, SEL _cmd, id commandBuffer) {
    Fsr4OwnerLifetime *lifetime=objc_getAssociatedObject(self,kLifetimeAssoc);
    IMP orig=lifetime&&lifetime->original?lifetime->original:orig_encode(object_getClass(self));
    if (!orig) {
        hook_log("encode: no original IMP on %s", class_getName(object_getClass(self)));
        return;
    }
    // Other instances of a swizzled class, including alternate scalers, pass through.
    if (!lifetime) {
        ((void (*)(id, SEL, id))orig)(self, _cmd, commandBuffer);
        return;
    }
    UpscalerMode mode = current_mode();
    BOOL changed = lifetime->mode != mode;
    BOOL reset = changed && lifetime->mode != ModeUnmanaged;
    if (changed) switch_mode(self, lifetime, mode);
    FSR4TimedCommands *timed = nil;
    FSR4Metal4Sampler *metal4 = nil;
    if (activity && lifetime.descriptor && [commandBuffer respondsToSelector:@selector(addCompletedHandler:)]) {
        if (!lifetime->sampler) lifetime->sampler = fsr4_sampler(lifetime.device);
        timed = begin_sample(lifetime->sampler, commandBuffer);
        if (timed) commandBuffer = timed;
    } else if (activity && !lifetime.descriptor && [commandBuffer respondsToSelector:@selector(writeTimestampIntoHeap:atIndex:)]) {
        metal4 = begin_metal4_sample(lifetime, commandBuffer);
    }
    if (mode >= 0 && g_replace_enabled && fsr4_replace_encode(self,commandBuffer,lifetime,reset)) {
        lifetime->fallback = NO;
        if (metal4) finish_metal4_sample(metal4, commandBuffer);
        if (timed) fsr4_finish_sample(lifetime->sampler, timed);
        if (activity) report_activity(lifetime);
        lifetime->replaced=YES;
        return;
    }
    if (lifetime->replaced) {
        if (fsr4_invalidate_live_owner)
            fsr4_invalidate_live_owner((__bridge void*)lifetime.device,(__bridge void*)self);
        lifetime->replaced=NO;
        reset = YES;
    }
    id<MTLFXTemporalScaler> s = self;
    if (mode > 0) lifetime->fallback = YES;
    if (lifetime.alternate && !prepare_alternate(s, lifetime, changed)) {
        lifetime.alternate = nil;
        lifetime->fallback = YES;
        reset = YES;
    }
    if (lifetime.alternate) {
        [lifetime.alternate encodeToCommandBuffer:commandBuffer];
    } else {
        BOOL force = reset && !s.reset;
        if (force) s.reset = YES;
        ((void (*)(id, SEL, id))orig)(self, _cmd, commandBuffer);
        if (force) s.reset = NO;
    }
    if (metal4) finish_metal4_sample(metal4, commandBuffer);
    if (timed) fsr4_finish_sample(lifetime->sampler, timed);
    if (activity) {
        NSUInteger rw = s.inputContentWidth ?: s.inputWidth, rh = s.inputContentHeight ?: s.inputHeight;
        lifetime->input.dimensions = rw | (rh << 16) | (s.outputWidth << 32) | (s.outputHeight << 48);
        report_activity(lifetime);
    }
}

static void install_encode(Class cls) {
    @synchronized([MTLFXTemporalScalerDescriptor class]) {
    if (!cls || orig_encode(cls)) return;
    SEL sel = @selector(encodeToCommandBuffer:);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        hook_log("no encodeToCommandBuffer: on %s", class_getName(cls));
        return;
    }
    int slot = -1;
    for (int i = 0; i < 4; i++)
        if (!g_encode[i].cls) { slot = i; break; }
    if (slot < 0) {
        hook_log("encode swizzle table full");
        return;
    }
    g_encode[slot].cls = cls;
    g_encode[slot].imp = method_getImplementation(m);
    class_addMethod(cls,sel,g_encode[slot].imp,method_getTypeEncoding(m));
    method_setImplementation(class_getInstanceMethod(cls,sel), (IMP)hooked_encode);
    hook_log("swizzled %s encodeToCommandBuffer:", class_getName(cls));
    }
}

static id hooked_new(id self, SEL _cmd, id device) {
    id scaler = ((id (*)(id, SEL, id))g_orig_new)(self, _cmd, device);
    if (scaler) {
        remember_flags(scaler, self, device);
        install_encode(object_getClass(scaler));
        Fsr4OwnerLifetime *lifetime=objc_getAssociatedObject(scaler,kLifetimeAssoc);
        lifetime->original=orig_encode(object_getClass(scaler));
        if (getenv("FSR4_GLOBAL_MODE")) lifetime.descriptor = self;
    }
    return scaler;
}

static id hooked_new4(id self, SEL _cmd, id device, id compiler) {
    id scaler = ((id (*)(id, SEL, id, id))g_orig_new4)(self, _cmd, device, compiler);
    if (scaler) {
        remember_flags(scaler, self, device);
        install_encode(object_getClass(scaler));
        Fsr4OwnerLifetime *lifetime=objc_getAssociatedObject(scaler,kLifetimeAssoc);
        lifetime->original=orig_encode(object_getClass(scaler));
    }
    return scaler;
}

static void swizzle_new(Class cls, SEL sel, IMP repl, IMP *slot) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    *slot = method_getImplementation(m);
    method_setImplementation(m, repl);
    hook_log("swizzled %s %s", class_getName(cls), sel_getName(sel));
}


static _Atomic(int) appliedMode;

static UpscalerMode current_mode(void) {
    UpscalerMode mode = atomic_load(&requestedMode);
    if (mode != atomic_load(&appliedMode)) {
        @synchronized([MTLFXTemporalScalerDescriptor class]) {
            mode = atomic_load(&requestedMode);
            if (mode != atomic_load(&appliedMode)) {
                if (mode > 0) fsr4_live_select_global_profile(mode);
                atomic_store(&appliedMode, mode);
            }
        }
    }
    return mode;
}

static void start_global_mode(void) {
    NSString *directory = [NSHomeDirectory() stringByAppendingPathComponent:
        @"Library/Application Support/fsr4-native-macos"];
    if (getenv("FSR4_BOTTLE_ASSETS")) directory = @(getenv("FSR4_ROOT"));
    UpscalerMode mode = watch_global_mode(directory, @(getenv("FSR4_GLOBAL_MODE")));
    atomic_store(&appliedMode, mode);
    if (mode < 0) return;
    BOOL lite = mode == ModeLite || mode == ModeLiteRG;
    BOOL rg = mode == ModeFullRG || mode == ModeLiteRG;
    setenv("FSR4_VERSION", lite ? "4.1.2" : "4.1.1", 1);
    setenv("FSR4_PROFILE", lite ? (rg ? "int8-lite-lossy" : "int8-lite") :
                                (rg ? "lossy2" : "exact-fast"), 1);
    if (rg) setenv("FSR4_LOSSY_GRID", "1", 1);
}

__attribute__((constructor))
static void fsr4_hook_init(void) {
    // CrossOver 26 needs the hook inside its own D3DMetal, so the library is
    // loaded in every bottle. Only a bottle with our keys may swizzle; the
    // rest must keep stock MetalFX behavior.
    const char *root = getenv("FSR4_ROOT");
    if (!root || !root[0]) return;
    @autoreleasepool {
    if (getenv("FSR4_GLOBAL_MODE")) start_activity();
    hook_log("loaded pid=%d", getpid());
    const char *replace=getenv("FSR4_REPLACE");g_replace_enabled=!(replace&&replace[0]=='0');
    if(!g_replace_enabled){hook_log("SR native passthrough: FSR4_REPLACE=0, original methods retained");return;}
    Class desc = objc_getClass("MTLFXTemporalScalerDescriptor");
    if (!desc) {
        hook_log("MTLFXTemporalScalerDescriptor missing");
        return;
    }
    if (getenv("FSR4_GLOBAL_MODE")) start_global_mode();
    announce_activity();
    swizzle_new(desc, @selector(newTemporalScalerWithDevice:), (IMP)hooked_new, &g_orig_new);
    swizzle_new(desc, @selector(newTemporalScalerWithDevice:compiler:), (IMP)hooked_new4, &g_orig_new4);
    }
}
