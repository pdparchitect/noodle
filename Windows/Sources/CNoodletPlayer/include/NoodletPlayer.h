// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2
#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// All callbacks run on the initiating UI thread. Text arguments are UTF-8 and borrowed.
typedef void (*PlayerEvent)(uint64_t window, const char *event, uint64_t request, const char *text);
int PlayerOpen(uint64_t window, const char *title, const char *profile, const char *entry,
               const char *script, PlayerEvent notify);
void PlayerClose(uint64_t window);
void PlayerReply(uint64_t window, const char *json);
void PlayerResource(uint64_t window, uint64_t request, const char *mime, const uint8_t *bytes, uint32_t count);
void PlayerCamera(uint64_t window, uint64_t request, int allow);

#ifdef __cplusplus
}
#endif
