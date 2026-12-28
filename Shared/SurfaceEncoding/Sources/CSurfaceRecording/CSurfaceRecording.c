// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "CSurfaceRecording.h"
#include <opus/opus.h>
#include <stddef.h>

nr_opus *nr_opus_open(int bit_rate, int *pre_skip) {
    int error = 0;
    OpusEncoder *encoder = opus_encoder_create(48000, 2, OPUS_APPLICATION_AUDIO, &error);
    if (error != OPUS_OK || !encoder) return NULL;
    opus_encoder_ctl(encoder, OPUS_SET_BITRATE(bit_rate));
    opus_int32 lookahead = 0;
    opus_encoder_ctl(encoder, OPUS_GET_LOOKAHEAD(&lookahead));
    *pre_skip = lookahead;
    return (nr_opus *)encoder;
}

int nr_opus_encode(nr_opus *encoder, const int16_t *pcm, uint8_t *out, int capacity) {
    return opus_encode((OpusEncoder *)encoder, pcm, 960, out, capacity);
}

void nr_opus_close(nr_opus *encoder) { opus_encoder_destroy((OpusEncoder *)encoder); }
