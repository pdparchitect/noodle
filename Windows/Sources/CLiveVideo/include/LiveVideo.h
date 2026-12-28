// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
typedef struct LiveVideo LiveVideo;
typedef struct {
    uint32_t width, height;
    uint8_t *pixels; // Top-down BGRA. Valid until the next decode or close.
    uint64_t sequence;
} LiveFrame;

// Open, decode and close on one worker thread. A negative result is an HRESULT.
int32_t LiveVideoOpen(LiveVideo **decoder);
int32_t LiveVideoDecode(LiveVideo *decoder, const uint8_t *data, uint32_t length, uint64_t sequence, LiveFrame *frame);
void LiveVideoClose(LiveVideo *decoder);
#ifdef __cplusplus
}
#endif
