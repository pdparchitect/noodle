// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#ifndef CPICTURES_H
#define CPICTURES_H

#include <stddef.h>
#include <stdint.h>

// Pictures where the system has no ImageIO: Linux and Windows. Pixels are 8-bit RGBA, not premultiplied, rows packed.

// The first frame of a PNG, JPEG or GIF, decoded with Wuffs, which is written for untrusted files. Refuses a picture
// of more than max_pixels before reading its pixels. Returns 0 and the pixels, to free with cpictures_free, or -1.
int cpictures_decode(const uint8_t *data, size_t length, uint64_t max_pixels,
                     uint8_t **pixels, uint32_t *width, uint32_t *height);

// The picture scaled down to width by height, each pixel the average of those it covers.
void cpictures_shrink(const uint8_t *pixels, uint32_t width, uint32_t height,
                      uint8_t *into, uint32_t into_width, uint32_t into_height);

// The picture as EXIF's orientation (1 to 8) says to show it, into a buffer of the same size; orientations 5 to 8
// swap its width and height.
void cpictures_orient(const uint8_t *pixels, uint32_t width, uint32_t height, int orientation, uint8_t *into);

// Whether every pixel is fully opaque.
int cpictures_opaque(const uint8_t *pixels, uint32_t width, uint32_t height);

// The picture over white, in place, for a format without transparency.
void cpictures_flatten(uint8_t *pixels, uint32_t width, uint32_t height);

// The picture as JPEG or PNG, encoded with stb_image_write; to free with cpictures_free. NULL when it cannot be.
uint8_t *cpictures_jpeg(const uint8_t *pixels, uint32_t width, uint32_t height, int quality, size_t *length);
uint8_t *cpictures_png(const uint8_t *pixels, uint32_t width, uint32_t height, size_t *length);

void cpictures_free(void *memory);

#endif
