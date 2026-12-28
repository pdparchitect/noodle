// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#ifndef CSURFACEENCODING_H
#define CSURFACEENCODING_H

#include <stddef.h>
#include <stdint.h>

/// An H.264 encoder for a desktop's pictures, through openh264: screen content, real time, a key frame only when asked.
typedef struct nc_h264 nc_h264;

/// Loads Cisco's openh264 from `path`. Returns 0, -1 when it is not a library with openh264's functions, or -2 when it
/// is another release than the headers this is built with.
int nc_h264_load(const char *path);
/// Whether openh264 is loaded, so encoders can open.
int nc_h264_loaded(void);

/// `width` and `height` are even. Returns NULL when openh264 is not loaded or cannot make one.
nc_h264 *nc_h264_open(int width, int height, int fps, int bit_rate);
void nc_h264_close(nc_h264 *encoder);
void nc_h264_set_bit_rate(nc_h264 *encoder, int bit_rate);

/// Encodes a picture of BGRX pixels, `stride` bytes a row, as large as the encoder. On success `*out` holds its NAL
/// units with start codes, valid until the next call, and the result is their length: 0 when openh264 skipped the
/// picture. `*key` says whether it is a key frame. Returns -1 on failure.
int nc_h264_encode(nc_h264 *encoder, const uint8_t *bgrx, int stride, int force_key, uint64_t milliseconds,
                   const uint8_t **out, int *key);

/// A JPEG of BGRX pixels. Returns 0 and sets `*out` and `*size`, to free with nc_jpeg_free, or -1.
int nc_jpeg_encode(const uint8_t *bgrx, int width, int height, int stride, int quality, uint8_t **out, unsigned long *size);
void nc_jpeg_free(uint8_t *data);

/// BGRX pixels made smaller, each a box average of the pixels it covers.
void nc_bgrx_shrink(const uint8_t *from, int width, int height, int stride, uint8_t *to, int toWidth, int toHeight);

/// RGB pixels, three bytes each, as BGRX, four bytes each with X set, for `count` pixels.
void nc_rgb_to_bgrx(const uint8_t *rgb, uint8_t *bgrx, size_t count);

/// Draws a screen of `columns` by `rows` code points, light grey on what is there, into BGRX pixels `width` wide, each
/// cell 8 by 16 pixels times `scale`, from `margin` pixels in. Code points the font lacks show as their nearest, or ?.
void nc_terminal_draw(const uint32_t *codes, int columns, int rows, uint8_t *bgrx, int width, int margin, int scale);

#endif
