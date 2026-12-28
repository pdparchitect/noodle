// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "CSurfaceEncoding.h"
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <turbojpeg.h>
// openh264's own headers, of the release ncomputerd downloads (openh264/wels).
#include <wels/codec_api.h>
#include <wels/codec_ver.h>

// Cisco's library, loaded at run time rather than linked: Cisco's patent licence covers only its own build,
// downloaded to the machine that uses it. A library loaded once stays loaded.
static int (*create_encoder)(ISVCEncoder **);
static void (*destroy_encoder)(ISVCEncoder *);

int nc_h264_load(const char *path) {
    void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!library) return -1;
    int (*create)(ISVCEncoder **) = (int (*)(ISVCEncoder **))dlsym(library, "WelsCreateSVCEncoder");
    void (*destroy)(ISVCEncoder *) = (void (*)(ISVCEncoder *))dlsym(library, "WelsDestroySVCEncoder");
    void (*version)(OpenH264Version *) = (void (*)(OpenH264Version *))dlsym(library, "WelsGetCodecVersionEx");
    if (!create || !destroy || !version) { dlclose(library); return -1; }
    // Its structures are those of the headers it is built with, so only that release will do.
    OpenH264Version found;
    version(&found);
    if (found.uMajor != OPENH264_MAJOR || found.uMinor != OPENH264_MINOR || found.uRevision != OPENH264_REVISION) {
        dlclose(library);
        return -2;
    }
    create_encoder = create;
    destroy_encoder = destroy;
    return 0;
}

int nc_h264_loaded(void) { return create_encoder != NULL; }

struct nc_h264 {
    ISVCEncoder *encoder;
    int width, height;
    uint8_t *planes;
    uint8_t *output;
    size_t capacity;
};

nc_h264 *nc_h264_open(int width, int height, int fps, int bit_rate) {
    if (!create_encoder || width <= 0 || height <= 0 || width % 2 || height % 2) return NULL;
    nc_h264 *self = calloc(1, sizeof(nc_h264));
    if (!self) return NULL;
    self->width = width;
    self->height = height;
    self->planes = malloc((size_t)width * height * 3 / 2);
    if (!self->planes || create_encoder(&self->encoder) != 0 || !self->encoder) { nc_h264_close(self); return NULL; }
    SEncParamExt param;
    memset(&param, 0, sizeof(param));
    (*self->encoder)->GetDefaultParams(self->encoder, &param);
    param.iUsageType = SCREEN_CONTENT_REAL_TIME;
    param.iPicWidth = width;
    param.iPicHeight = height;
    param.iTargetBitrate = bit_rate;
    param.iMaxBitrate = UNSPECIFIED_BIT_RATE;
    param.iRCMode = RC_BITRATE_MODE;
    param.fMaxFrameRate = (float)fps;
    param.iSpatialLayerNum = 1;
    param.iTemporalLayerNum = 1;
    // Key frames only when a viewer needs one.
    param.uiIntraPeriod = 0;
    param.eSpsPpsIdStrategy = CONSTANT_ID;
    param.bEnableFrameSkip = 0;
    param.iMultipleThreadIdc = 2;
    param.iEntropyCodingModeFlag = 0;
    SSpatialLayerConfig *layer = &param.sSpatialLayers[0];
    layer->iVideoWidth = width;
    layer->iVideoHeight = height;
    layer->fFrameRate = (float)fps;
    layer->iSpatialBitrate = bit_rate;
    layer->iMaxSpatialBitrate = UNSPECIFIED_BIT_RATE;
    layer->sSliceArgument.uiSliceMode = SM_SINGLE_SLICE;
    // BT.709 in video range, as the conversion below makes and as the Mac's encoder says.
    layer->bVideoSignalTypePresent = true;
    layer->uiVideoFormat = VF_UNDEF;
    layer->bFullRange = false;
    layer->bColorDescriptionPresent = true;
    layer->uiColorPrimaries = CP_BT709;
    layer->uiTransferCharacteristics = TRC_BT709;
    layer->uiColorMatrix = CM_BT709;
    if ((*self->encoder)->InitializeExt(self->encoder, &param) != 0) { nc_h264_close(self); return NULL; }
    int format = videoFormatI420;
    (*self->encoder)->SetOption(self->encoder, ENCODER_OPTION_DATAFORMAT, &format);
    return self;
}

void nc_h264_close(nc_h264 *self) {
    if (!self) return;
    if (self->encoder) {
        (*self->encoder)->Uninitialize(self->encoder);
        destroy_encoder(self->encoder);
    }
    free(self->planes);
    free(self->output);
    free(self);
}

void nc_h264_set_bit_rate(nc_h264 *self, int bit_rate) {
    SBitrateInfo info = {SPATIAL_LAYER_ALL, bit_rate};
    (*self->encoder)->SetOption(self->encoder, ENCODER_OPTION_BITRATE, &info);
}

static inline uint8_t clamp(int value) { return value < 0 ? 0 : value > 255 ? 255 : (uint8_t)value; }

// BGRX to I420, BT.709 video range, chroma averaged over each 2x2 block.
static void convert(nc_h264 *self, const uint8_t *bgrx, int stride) {
    int w = self->width, h = self->height;
    uint8_t *Y = self->planes, *U = Y + w * h, *V = U + w * h / 4;
    for (int y = 0; y < h; y++) {
        const uint8_t *row = bgrx + (size_t)y * stride;
        for (int x = 0; x < w; x++) {
            int b = row[x * 4], g = row[x * 4 + 1], r = row[x * 4 + 2];
            Y[y * w + x] = clamp(((47 * r + 157 * g + 16 * b + 128) >> 8) + 16);
        }
    }
    for (int y = 0; y < h; y += 2) {
        const uint8_t *a = bgrx + (size_t)y * stride, *c = a + stride;
        for (int x = 0; x < w; x += 2) {
            int b = a[x * 4] + a[x * 4 + 4] + c[x * 4] + c[x * 4 + 4];
            int g = a[x * 4 + 1] + a[x * 4 + 5] + c[x * 4 + 1] + c[x * 4 + 5];
            int r = a[x * 4 + 2] + a[x * 4 + 6] + c[x * 4 + 2] + c[x * 4 + 6];
            U[(y / 2) * (w / 2) + x / 2] = clamp(((-26 * r - 87 * g + 112 * b + 512) >> 10) + 128);
            V[(y / 2) * (w / 2) + x / 2] = clamp(((112 * r - 102 * g - 10 * b + 512) >> 10) + 128);
        }
    }
}

int nc_h264_encode(nc_h264 *self, const uint8_t *bgrx, int stride, int force_key, uint64_t milliseconds,
                   const uint8_t **out, int *key) {
    convert(self, bgrx, stride);
    SSourcePicture picture;
    memset(&picture, 0, sizeof(picture));
    picture.iPicWidth = self->width;
    picture.iPicHeight = self->height;
    picture.iColorFormat = videoFormatI420;
    picture.iStride[0] = self->width;
    picture.iStride[1] = picture.iStride[2] = self->width / 2;
    picture.pData[0] = self->planes;
    picture.pData[1] = self->planes + self->width * self->height;
    picture.pData[2] = picture.pData[1] + self->width * self->height / 4;
    picture.uiTimeStamp = (long long)milliseconds;
    if (force_key) (*self->encoder)->ForceIntraFrame(self->encoder, true);
    SFrameBSInfo info;
    memset(&info, 0, sizeof(info));
    if ((*self->encoder)->EncodeFrame(self->encoder, &picture, &info) != cmResultSuccess) return -1;
    *key = info.eFrameType == videoFrameTypeIDR;
    if (info.eFrameType == videoFrameTypeSkip) return 0;
    size_t total = 0;
    for (int i = 0; i < info.iLayerNum; i++)
        for (int n = 0; n < info.sLayerInfo[i].iNalCount; n++) total += info.sLayerInfo[i].pNalLengthInByte[n];
    if (total > self->capacity) {
        uint8_t *grown = realloc(self->output, total);
        if (!grown) return -1;
        self->output = grown;
        self->capacity = total;
    }
    size_t offset = 0;
    for (int i = 0; i < info.iLayerNum; i++) {
        size_t length = 0;
        for (int n = 0; n < info.sLayerInfo[i].iNalCount; n++) length += info.sLayerInfo[i].pNalLengthInByte[n];
        memcpy(self->output + offset, info.sLayerInfo[i].pBsBuf, length);
        offset += length;
    }
    *out = self->output;
    return (int)total;
}

int nc_jpeg_encode(const uint8_t *bgrx, int width, int height, int stride, int quality, uint8_t **out, unsigned long *size) {
    tjhandle handle = tjInitCompress();
    if (!handle) return -1;
    *out = NULL;
    *size = 0;
    int result = tjCompress2(handle, bgrx, width, stride, height, TJPF_BGRX, out, size, TJSAMP_420, quality, TJFLAG_FASTDCT);
    tjDestroy(handle);
    return result == 0 ? 0 : -1;
}

void nc_jpeg_free(uint8_t *data) { tjFree(data); }

extern const int nc_font_count;
extern const uint32_t nc_font_codes[];
extern const uint8_t nc_font_rows[][16];

static int glyph(uint32_t code) {
    int low = 0, high = nc_font_count - 1;
    while (low <= high) {
        int middle = (low + high) / 2;
        if (nc_font_codes[middle] == code) return middle;
        if (nc_font_codes[middle] < code) low = middle + 1; else high = middle - 1;
    }
    return -1;
}

// Arrows and marks shells' prompts use that the font draws another way.
static uint32_t nearest(uint32_t code) {
    switch (code) {
    case 0x279c: case 0x2794: case 0x27a4: case 0x279e: return 0x2192;
    case 0x276f: return '>';
    case 0x2718: return 'x';
    case 0x2714: case 0x2713: return 'v';
    default: return '?';
    }
}

void nc_terminal_draw(const uint32_t *codes, int columns, int rows, uint8_t *bgrx, int width, int margin, int scale) {
    for (int row = 0; row < rows; row++) {
        for (int column = 0; column < columns; column++) {
            uint32_t code = codes[row * columns + column];
            if (code <= ' ') continue;
            int index = glyph(code);
            if (index < 0) index = glyph(nearest(code));
            if (index < 0) continue;
            for (int y = 0; y < 16 * scale; y++) {
                uint8_t bits = nc_font_rows[index][y / scale];
                uint8_t *line = bgrx + ((size_t)(margin + row * 16 * scale + y) * width + margin + column * 8 * scale) * 4;
                for (int x = 0; x < 8 * scale; x++) {
                    if (bits & (0x80 >> (x / scale))) line[x * 4] = line[x * 4 + 1] = line[x * 4 + 2] = 235;
                }
            }
        }
    }
}

void nc_rgb_to_bgrx(const uint8_t *rgb, uint8_t *bgrx, size_t count) {
    for (size_t i = 0; i < count; i++, rgb += 3, bgrx += 4) {
        bgrx[0] = rgb[2];
        bgrx[1] = rgb[1];
        bgrx[2] = rgb[0];
        bgrx[3] = 255;
    }
}

void nc_bgrx_shrink(const uint8_t *from, int width, int height, int stride, uint8_t *to, int toWidth, int toHeight) {
    for (int y = 0; y < toHeight; y++) {
        int top = (int)((long)y * height / toHeight), bottom = (int)((long)(y + 1) * height / toHeight);
        if (bottom <= top) bottom = top + 1;
        for (int x = 0; x < toWidth; x++) {
            int left = (int)((long)x * width / toWidth), right = (int)((long)(x + 1) * width / toWidth);
            if (right <= left) right = left + 1;
            unsigned long sum[3] = {0, 0, 0}, count = 0;
            for (int row = top; row < bottom; row++) {
                const uint8_t *pixel = from + (size_t)row * stride + (size_t)left * 4;
                for (int column = left; column < right; column++, pixel += 4) {
                    sum[0] += pixel[0]; sum[1] += pixel[1]; sum[2] += pixel[2];
                    count++;
                }
            }
            uint8_t *out = to + ((size_t)y * toWidth + x) * 4;
            out[0] = (uint8_t)(sum[0] / count); out[1] = (uint8_t)(sum[1] / count); out[2] = (uint8_t)(sum[2] / count); out[3] = 255;
        }
    }
}
