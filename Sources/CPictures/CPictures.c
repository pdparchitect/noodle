// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// Wuffs (wuffs/, v0.4.0-alpha.13, google/wuffs at d78e1363, MIT) decodes and stb_image_write (stb/, v1.19,
// nothings/stb at 21866938, MIT) encodes; both are compiled here, only with the parts used.

#include "CPictures.h"

#include <stdlib.h>
#include <string.h>

#define WUFFS_IMPLEMENTATION
#define WUFFS_CONFIG__STATIC_FUNCTIONS
#define WUFFS_CONFIG__MODULES
#define WUFFS_CONFIG__MODULE__BASE
#define WUFFS_CONFIG__MODULE__ADLER32
#define WUFFS_CONFIG__MODULE__CRC32
#define WUFFS_CONFIG__MODULE__DEFLATE
#define WUFFS_CONFIG__MODULE__ZLIB
#define WUFFS_CONFIG__MODULE__PNG
#define WUFFS_CONFIG__MODULE__JPEG
#define WUFFS_CONFIG__MODULE__LZW
#define WUFFS_CONFIG__MODULE__GIF
#include "wuffs/wuffs-v0.4.c"

#define STB_IMAGE_WRITE_IMPLEMENTATION
#define STB_IMAGE_WRITE_STATIC
#define STBI_WRITE_NO_STDIO
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-function"
#endif
#include "stb/stb_image_write.h"
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic pop
#endif

int cpictures_decode(const uint8_t *data, size_t length, uint64_t max_pixels,
                     uint8_t **pixels, uint32_t *width, uint32_t *height) {
    *pixels = NULL;
    wuffs_base__slice_u8 prefix = wuffs_base__make_slice_u8((uint8_t *)data, length);
    wuffs_base__image_decoder *decoder = NULL;
    switch (wuffs_base__magic_number_guess_fourcc(prefix, true)) {
    case WUFFS_BASE__FOURCC__PNG: decoder = wuffs_png__decoder__alloc_as__wuffs_base__image_decoder(); break;
    case WUFFS_BASE__FOURCC__JPEG: decoder = wuffs_jpeg__decoder__alloc_as__wuffs_base__image_decoder(); break;
    case WUFFS_BASE__FOURCC__GIF: decoder = wuffs_gif__decoder__alloc_as__wuffs_base__image_decoder(); break;
    default: return -1;
    }
    if (!decoder) return -1;

    int result = -1;
    uint8_t *into = NULL, *work = NULL;
    wuffs_base__io_buffer source = wuffs_base__ptr_u8__reader((uint8_t *)data, length, true);
    wuffs_base__image_config config = {0};
    wuffs_base__status status = wuffs_base__image_decoder__decode_image_config(decoder, &config, &source);
    if (!wuffs_base__status__is_ok(&status) || !wuffs_base__image_config__is_valid(&config)) goto done;
    uint32_t w = wuffs_base__pixel_config__width(&config.pixcfg), h = wuffs_base__pixel_config__height(&config.pixcfg);
    // Its size comes from its header: anything too big, or empty, is refused before memory is taken for it.
    if (w == 0 || h == 0 || (uint64_t)w * h > max_pixels) goto done;
    wuffs_base__pixel_config__set(&config.pixcfg, WUFFS_BASE__PIXEL_FORMAT__RGBA_NONPREMUL,
                                  WUFFS_BASE__PIXEL_SUBSAMPLING__NONE, w, h);
    size_t bytes = (size_t)w * h * 4;
    into = calloc(bytes, 1);
    uint64_t work_length = wuffs_base__image_decoder__workbuf_len(decoder).max_incl;
    if (!into || work_length > SIZE_MAX) goto done;
    work = work_length ? malloc((size_t)work_length) : NULL;
    if (work_length && !work) goto done;
    wuffs_base__pixel_buffer buffer = {0};
    status = wuffs_base__pixel_buffer__set_from_slice(&buffer, &config.pixcfg, wuffs_base__make_slice_u8(into, bytes));
    if (!wuffs_base__status__is_ok(&status)) goto done;
    status = wuffs_base__image_decoder__decode_frame(decoder, &buffer, &source, WUFFS_BASE__PIXEL_BLEND__SRC,
                                                     wuffs_base__make_slice_u8(work, (size_t)work_length), NULL);
    if (!wuffs_base__status__is_ok(&status)) goto done;
    *pixels = into;
    *width = w;
    *height = h;
    into = NULL;
    result = 0;
done:
    free(into);
    free(work);
    free(decoder);
    return result;
}

void cpictures_shrink(const uint8_t *pixels, uint32_t width, uint32_t height,
                      uint8_t *into, uint32_t into_width, uint32_t into_height) {
    for (uint32_t y = 0; y < into_height; y++) {
        uint32_t top = (uint32_t)((uint64_t)y * height / into_height);
        uint32_t bottom = (uint32_t)((uint64_t)(y + 1) * height / into_height);
        if (bottom <= top) bottom = top + 1;
        for (uint32_t x = 0; x < into_width; x++) {
            uint32_t left = (uint32_t)((uint64_t)x * width / into_width);
            uint32_t right = (uint32_t)((uint64_t)(x + 1) * width / into_width);
            if (right <= left) right = left + 1;
            // Colours weighted by their opacity, so a see-through pixel's colour does not bleed into its neighbours.
            uint64_t red = 0, green = 0, blue = 0, alpha = 0, count = 0;
            for (uint32_t row = top; row < bottom; row++) {
                const uint8_t *pixel = pixels + ((size_t)row * width + left) * 4;
                for (uint32_t column = left; column < right; column++, pixel += 4) {
                    red += (uint64_t)pixel[0] * pixel[3];
                    green += (uint64_t)pixel[1] * pixel[3];
                    blue += (uint64_t)pixel[2] * pixel[3];
                    alpha += pixel[3];
                    count++;
                }
            }
            uint8_t *out = into + ((size_t)y * into_width + x) * 4;
            out[0] = alpha ? (uint8_t)((red + alpha / 2) / alpha) : 0;
            out[1] = alpha ? (uint8_t)((green + alpha / 2) / alpha) : 0;
            out[2] = alpha ? (uint8_t)((blue + alpha / 2) / alpha) : 0;
            out[3] = (uint8_t)((alpha + count / 2) / count);
        }
    }
}

void cpictures_orient(const uint8_t *pixels, uint32_t width, uint32_t height, int orientation, uint8_t *into) {
    int swaps = orientation >= 5 && orientation <= 8;
    uint32_t out_width = swaps ? height : width;
    for (uint32_t y = 0; y < height; y++) {
        for (uint32_t x = 0; x < width; x++) {
            uint32_t ox, oy;
            switch (orientation) {
            case 2: ox = width - 1 - x; oy = y; break;
            case 3: ox = width - 1 - x; oy = height - 1 - y; break;
            case 4: ox = x; oy = height - 1 - y; break;
            case 5: ox = y; oy = x; break;
            case 6: ox = height - 1 - y; oy = x; break;
            case 7: ox = height - 1 - y; oy = width - 1 - x; break;
            case 8: ox = y; oy = width - 1 - x; break;
            default: ox = x; oy = y; break;
            }
            memcpy(into + ((size_t)oy * out_width + ox) * 4, pixels + ((size_t)y * width + x) * 4, 4);
        }
    }
}

int cpictures_opaque(const uint8_t *pixels, uint32_t width, uint32_t height) {
    size_t count = (size_t)width * height;
    for (size_t index = 0; index < count; index++) {
        if (pixels[index * 4 + 3] != 255) return 0;
    }
    return 1;
}

void cpictures_flatten(uint8_t *pixels, uint32_t width, uint32_t height) {
    size_t count = (size_t)width * height;
    for (size_t index = 0; index < count; index++) {
        uint8_t *pixel = pixels + index * 4;
        unsigned alpha = pixel[3];
        for (int channel = 0; channel < 3; channel++) {
            pixel[channel] = (uint8_t)((pixel[channel] * alpha + 255 * (255 - alpha) + 127) / 255);
        }
        pixel[3] = 255;
    }
}

typedef struct {
    uint8_t *bytes;
    size_t length, capacity;
    int failed;
} Output;

static void append(void *context, void *data, int size) {
    Output *output = context;
    if (output->failed || size <= 0) return;
    if (output->length + (size_t)size > output->capacity) {
        size_t capacity = (output->capacity ? output->capacity * 2 : 65536);
        while (capacity < output->length + (size_t)size) capacity *= 2;
        uint8_t *bytes = realloc(output->bytes, capacity);
        if (!bytes) { output->failed = 1; return; }
        output->bytes = bytes;
        output->capacity = capacity;
    }
    memcpy(output->bytes + output->length, data, (size_t)size);
    output->length += (size_t)size;
}

static uint8_t *finish(Output *output, int written, size_t *length) {
    if (!written || output->failed) { free(output->bytes); return NULL; }
    *length = output->length;
    return output->bytes;
}

uint8_t *cpictures_jpeg(const uint8_t *pixels, uint32_t width, uint32_t height, int quality, size_t *length) {
    if (width > 65535 || height > 65535) return NULL;
    Output output = {0};
    int written = stbi_write_jpg_to_func(append, &output, (int)width, (int)height, 4, pixels, quality);
    return finish(&output, written, length);
}

uint8_t *cpictures_png(const uint8_t *pixels, uint32_t width, uint32_t height, size_t *length) {
    if (width > 65535 || height > 65535) return NULL;
    Output output = {0};
    int written = stbi_write_png_to_func(append, &output, (int)width, (int)height, 4, pixels, (int)width * 4);
    return finish(&output, written, length);
}

void cpictures_free(void *memory) { free(memory); }
