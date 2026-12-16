// SPDX-License-Identifier: MIT
#pragma once
#import <objc/runtime.h>
#include <memory>
#include <mutex>
#include <set>

namespace mfxruntime {
using Encode = void (*)(id, SEL, id);
// Capture C++ ownership in an associated block. No process-global ObjC classes.
template<class Stream>
void attach(id scaler, id descriptor, id device, bool metal4) {
    using GetStream = Stream *(^)(void);
    static char stateKey;
    if (!scaler) return;
    Class cls = object_getClass(scaler);
    SEL sel = @selector(encodeToCommandBuffer:);
    static std::mutex lock;
    static std::set<IMP> wrappers;
    std::lock_guard guard(lock);
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;
    IMP current = method_getImplementation(method);
    if (!wrappers.count(current)) {
        Encode original = reinterpret_cast<Encode>(current);
        IMP wrapper = imp_implementationWithBlock(^(id object, id buffer) {
            GetStream get = objc_getAssociatedObject(object, &stateKey);
            if (get) get()->encode(object, buffer, original);
            else original(object, sel, buffer);
        });
        wrappers.insert(wrapper);
        // Override inherited methods on the concrete class only.
        class_replaceMethod(cls, sel, wrapper, method_getTypeEncoding(method));
    }
    auto stream = std::make_shared<Stream>(descriptor, device, metal4);
    GetStream get = ^{ return stream.get(); };
    objc_setAssociatedObject(scaler, &stateKey, get, OBJC_ASSOCIATION_COPY_NONATOMIC);
}
}
