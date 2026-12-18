// SPDX-License-Identifier: MIT
// Shared by the game-side provider and the manager's metadata-only helper.
// This layer never executes plugin code.
#pragma once
#import <Foundation/Foundation.h>

namespace fsr4_plugins {
struct Candidate {
    NSString *binary = nil;
    NSString *resources = nil;
    NSDictionary<NSString *, NSData *> *weights = nil;
    // Display/approval metadata includes the executable digest and any unmet requirements.
    NSDictionary *info = nil;
    bool ready() const { return info && !info[@"issue"]; }
};

bool validModelID(id value);
NSString *weightRegistry();
NSString *store(NSString *providerID);
NSString *providerID(NSString *providerDirectory);
NSString *bundlePath(NSString *store, NSString *digest);
NSArray<NSDictionary *> *receipts(NSString *store, NSUUID **bootSession = nullptr, NSDictionary **defaults = nullptr);
NSArray<NSDictionary *> *catalog(NSString *provider);
Candidate inspect(NSString *bundle, NSDictionary *receipt = nil);
}
