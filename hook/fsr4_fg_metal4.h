// SPDX-License-Identifier: MIT
#pragma once

// Metal 4 has no command-buffer completion handler. Mark only sampled buffers
// and signal a private event after their actual submission. Never append a
// callback to game-owned commit options (they can be reused across frames).
@interface FSR4ProviderFGSampler4 : FSR4Sampler {
@public
    id<MTL4CounterHeap> heap;
    id<MTLSharedEvent> event;
    uint64_t frequency, sequence;
}
@end
@implementation FSR4ProviderFGSampler4
@end

static char kMetal4Sample;
static void signal_sample(id<MTL4CommandQueue> queue, FSR4ProviderFGSampler4 *sample) {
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
        FSR4ProviderFGSampler4 *sample = objc_getAssociatedObject(buffers[i], &kMetal4Sample);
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
    @synchronized([FSR4ProviderFGSampler4 class]) {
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
            for (FSR4ProviderFGSampler4 *sample in pending) signal_sample(queue, sample);
        });
        IMP second = imp_implementationWithBlock(^(id queue, FSR4Buffers buffers, NSUInteger count, MTL4CommitOptions *opts) {
            NSArray *pending = take_samples(buffers, count);
            configured(queue, options, buffers, count, opts);
            for (FSR4ProviderFGSampler4 *sample in pending) signal_sample(queue, sample);
        });
        class_replaceMethod(cls, plain, first, method_getTypeEncoding(a));
        class_replaceMethod(cls, options, second, method_getTypeEncoding(b));
        observed = cls;
        return YES;
    }
}

static FSR4ProviderFGSampler4 *begin_metal4_sample(FSR4FGMonitor *owner, id<MTLDevice> device, id<MTL4CommandBuffer> cb) {
    if (!owner->sampler) {
        FSR4ProviderFGSampler4 *s = [FSR4ProviderFGSampler4 new];
        owner->sampler = s;
        s->frequency = [device queryTimestampFrequency];
        MTL4CounterHeapDescriptor *d = [MTL4CounterHeapDescriptor new];
        d.type = MTL4CounterHeapTypeTimestamp;
        d.count = 2;
        s->heap = [device newCounterHeapWithDescriptor:d error:NULL];
        s->event = [device newSharedEvent];
        if (!s->frequency || !s->event || !s->heap || !observe_metal4_commits(device)) s->heap = nil;
    }
    FSR4ProviderFGSampler4 *s = (FSR4ProviderFGSampler4 *)owner->sampler;
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    if (!s->heap || atomic_load(&s->busy) || s->cost || now - s->time < 50000000 ||
        objc_getAssociatedObject(cb, &kMetal4Sample)) return nil;
    atomic_store(&s->busy, true);
    s->time = now;
    [s->heap invalidateCounterRange:NSMakeRange(0, 2)];
    [cb writeTimestampIntoHeap:s->heap atIndex:0];
    return s;
}

static void finish_metal4_sample(FSR4ProviderFGSampler4 *s, id<MTL4CommandBuffer> cb) {
    [cb writeTimestampIntoHeap:s->heap atIndex:1];
    objc_setAssociatedObject(cb, &kMetal4Sample, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
