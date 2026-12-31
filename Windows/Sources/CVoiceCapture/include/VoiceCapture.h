// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// One WASAPI capture on the caller's worker thread. Return zero to stop, including between buffers.
typedef int32_t (*VoiceSamples)(void *context, const int16_t *samples, uint32_t count);
int32_t VoiceCaptureRun(void *context, VoiceSamples receive);

#ifdef __cplusplus
}
#endif
