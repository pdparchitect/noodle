// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#ifndef CSURFACERECORDING_H
#define CSURFACERECORDING_H

#include <stdint.h>

/// An Opus encoder for a recording's sound: 48 kHz stereo, in frames of 20 ms.
typedef struct nr_opus nr_opus;

/// Returns NULL when libopus cannot make one. `*pre_skip` is how many samples a decoder drops from the start.
nr_opus *nr_opus_open(int bit_rate, int *pre_skip);
/// Encodes 960 interleaved stereo samples into `out`, returning the packet's length, or -1.
int nr_opus_encode(nr_opus *encoder, const int16_t *pcm, uint8_t *out, int capacity);
void nr_opus_close(nr_opus *encoder);

#endif
