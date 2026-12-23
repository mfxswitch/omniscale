// SPDX-License-Identifier: MIT
#pragma once

// Match ProviderChannels in NativeLaunch.swift. The host game has its own
// bundle identifier, so select channels when building the provider.
#ifdef OMNISCALE_LOCAL
#define FSR4_CHANNEL_ROOT "fsr4-native-macos-local"
#define FSR4_NOTIFICATION_ROOT "org.fsr4mac.local"
#else
#define FSR4_CHANNEL_ROOT "fsr4-native-macos"
#define FSR4_NOTIFICATION_ROOT "org.fsr4mac"
#endif

#define FSR4_SUPPORT_PATH "Library/Application Support/" FSR4_CHANNEL_ROOT
#define FSR4_ACTIVITY_PATH FSR4_CHANNEL_ROOT "/activity-v1"
