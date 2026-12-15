// SPDX-License-Identifier: MIT
// Frozen ABI 3 prefixes for independent compatibility clients. Do not include
// the current SDK here, or grow these declarations when optional fields ship.
#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint32_t structSize;
    const char *identifier, *name;
} Model3;

typedef struct {
    uint32_t structSize;
    void *descriptor, *scaler, *commandBuffer;
    bool metal4, reset;
} Frame3;

typedef struct {
    uint32_t structSize, abiVersion;
    const Model3 *(*getModel)(uint32_t);
    uint32_t modelCount;
    uint32_t (*defaultModel)(void);
    bool (*encode)(uint32_t, const Frame3 *, void **);
    void (*releaseState)(void *);
} Provider3;

const Provider3 *mfxswitch_get_provider(uint32_t abi, const char *directory);
