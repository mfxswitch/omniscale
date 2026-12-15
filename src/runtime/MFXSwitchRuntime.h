// SPDX-License-Identifier: MIT
// Static Apple platform runtime SDK. Calls use UTF-8. Serialize configuration and discovery
// on the application thread. Rendering can continue during provider selection.
#pragma once
#ifdef __APPLE__
#include <TargetConditionals.h>
#endif
#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MFXSwitchModel {
    const char *identifier;
    const char *name;
    const char *derivedFrom; // optional, never an alias
} MFXSwitchModel;

// Initialize before creating MetalFX scalers or interpolators. macOS tries
// the default provider. iOS uses only the bundled implementation.
void MFXSwitchInitialize(void);

// One entry per exact ID, provider first. Enumerate again after loading a provider.
// Entries are borrowed for the lifetime of the process.
uint32_t MFXSwitchGetModelCount(void);
const MFXSwitchModel *MFXSwitchGetModel(uint32_t index);
// NULL follows the provider (otherwise bundled default), "system" uses MetalFX.
// Rejected selections leave the active choice unchanged.
bool MFXSwitchSelectModel(const char *identifier);

typedef enum MFXSwitchSource {
    MFXSwitchSourceAutomatic, MFXSwitchSourceBundled, MFXSwitchSourceProvider
} MFXSwitchSource;

// Source of a combined catalog entry, or Automatic for an invalid index.
MFXSwitchSource MFXSwitchGetModelSource(uint32_t index);
// Provider and Bundled each expose their complete catalog, including duplicate IDs across sources.
uint32_t MFXSwitchGetModelCountEx(MFXSwitchSource source);
const MFXSwitchModel *MFXSwitchGetModelEx(MFXSwitchSource source, uint32_t index);
// Pin an implementation for duplicate IDs. NULL and "system" require Automatic.
bool MFXSwitchSelectModelEx(MFXSwitchSource source, const char *identifier);

#if !TARGET_OS_IOS
typedef struct MFXSwitchProviderInfo MFXSwitchProviderInfo;
typedef struct MFXSwitchProviderList MFXSwitchProviderList;
typedef bool (*MFXSwitchProviderSelector)(const MFXSwitchProviderInfo *, void *context);

// Synchronous, default first. Returning true stops enumeration and attempts
// that provider once. Do not reenter initialization or loading from a selector.
void MFXSwitchInitializeWithSelector(MFXSwitchProviderSelector selector, void *context);
void MFXSwitchInitializeWithoutProvider(void);

// Metadata inspection never loads code. List entries and selector arguments
// are borrowed. InspectProvider accepts an absolute provider directory or
// its lib/libMFXSwitchProvider.dylib path and returns an owned result.
MFXSwitchProviderList *MFXSwitchListProviders(void);
uint32_t MFXSwitchGetProviderCount(const MFXSwitchProviderList *list);
const MFXSwitchProviderInfo *MFXSwitchGetProvider(const MFXSwitchProviderList *list, uint32_t index);
void MFXSwitchReleaseProviderList(MFXSwitchProviderList *list);
MFXSwitchProviderInfo *MFXSwitchInspectProvider(const char *path);
void MFXSwitchReleaseProviderInfo(MFXSwitchProviderInfo *info);

// Strings live as long as the info. Manifest names and IDs are self-reported.
const char *MFXSwitchProviderID(const MFXSwitchProviderInfo *info);
const char *MFXSwitchProviderName(const MFXSwitchProviderInfo *info);
const char *MFXSwitchProviderVersion(const MFXSwitchProviderInfo *info);
// Absolute path through the provider's lib directory. May be a symlink.
// Pass this path directly to MFXSwitchInspectProvider() to inspect again.
const char *MFXSwitchProviderPath(const MFXSwitchProviderInfo *info);
// NULL when no verified signing team is available.
const char *MFXSwitchProviderTeamID(const MFXSwitchProviderInfo *info);

// After initialization, load at most one external provider for process lifetime.
// Without a bundled implementation, MetalFX stays unhooked until this succeeds.
// Finish loading before creating scalers or interpolators that should use the
// provider. Recreate any existing ones to opt them in.
// A stale inspection or incompatible provider fails without changing selection.
bool MFXSwitchLoadProvider(const MFXSwitchProviderInfo *info);
#endif

#ifdef __cplusplus
}
#endif
