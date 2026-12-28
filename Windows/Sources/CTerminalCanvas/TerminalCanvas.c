// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include "TerminalCanvas.h"
#include <windows.h>
#include <stdlib.h>

// A top-down DIB in the same pixel order as WinUI's WriteableBitmap. Sizes here are physical pixels.
struct TerminalCanvas {
    HDC dc;
    HBITMAP bitmap;
    HFONT fonts[4];
    uint32_t *pixels;
    int width, height, cellWidth, cellHeight;
};

void TerminalCanvasDestroy(TerminalCanvas *canvas) {
    if (!canvas) return;
    if (canvas->dc) DeleteDC(canvas->dc);
    if (canvas->bitmap) DeleteObject(canvas->bitmap);
    for (int i = 0; i < 4; i++)
        if (canvas->fonts[i]) DeleteObject(canvas->fonts[i]);
    free(canvas);
}

TerminalCanvas *TerminalCanvasCreate(int width, int height, int fontHeight, int *cellWidth, int *cellHeight) {
    if (width <= 0 || height <= 0 || width > 16384 || height > 16384 || width * height > 33554432) return NULL;
    TerminalCanvas *canvas = calloc(1, sizeof(TerminalCanvas));
    if (!canvas) return NULL;
    canvas->width = width;
    canvas->height = height;
    canvas->dc = CreateCompatibleDC(NULL);
    if (!canvas->dc) goto failed;
    BITMAPINFO info = {0};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = width;
    info.bmiHeader.biHeight = -height;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    canvas->bitmap = CreateDIBSection(canvas->dc, &info, DIB_RGB_COLORS, (void **)&canvas->pixels, NULL, 0);
    if (!canvas->bitmap || !SelectObject(canvas->dc, canvas->bitmap)) goto failed;
    for (int i = 0; i < 4; i++) {
        canvas->fonts[i] = CreateFontW(-fontHeight, 0, 0, 0, i & 1 ? FW_BOLD : FW_NORMAL, FALSE, (i & 2) != 0,
                                      FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                                      CLEARTYPE_QUALITY, FIXED_PITCH | FF_MODERN, L"Consolas");
        if (!canvas->fonts[i]) goto failed;
    }
    TEXTMETRICW metrics;
    if (!SelectObject(canvas->dc, canvas->fonts[0]) || !GetTextMetricsW(canvas->dc, &metrics)) goto failed;
    *cellWidth = canvas->cellWidth = metrics.tmAveCharWidth;
    *cellHeight = canvas->cellHeight = metrics.tmHeight + metrics.tmExternalLeading;
    if (*cellWidth < 1 || *cellHeight < 1) goto failed;
    return canvas;
failed:
    TerminalCanvasDestroy(canvas);
    return NULL;
}

void TerminalCanvasClear(TerminalCanvas *canvas) {
    PatBlt(canvas->dc, 0, 0, canvas->width, canvas->height, BLACKNESS);
}

void TerminalCanvasDraw(TerminalCanvas *canvas, int column, int row, int cells, const uint16_t *text, int length,
                        uint32_t foreground, uint32_t background, int bold, int underline) {
    int x = column * canvas->cellWidth, y = row * canvas->cellHeight;
    RECT bounds = {x, y, x + cells * canvas->cellWidth, y + canvas->cellHeight};
    SelectObject(canvas->dc, canvas->fonts[(bold ? 1 : 0) + (underline ? 2 : 0)]);
    SetTextColor(canvas->dc, foreground);
    SetBkColor(canvas->dc, background);
    ExtTextOutW(canvas->dc, x, y, ETO_CLIPPED | ETO_OPAQUE, &bounds, text, length, NULL);
}

void TerminalCanvasCopy(TerminalCanvas *canvas, uint8_t *destination, uint32_t capacity) {
    int count = canvas->width * canvas->height;
    if (capacity < count * sizeof(uint32_t)) return;
    GdiFlush();
    uint32_t *out = (uint32_t *)destination;
    for (int i = 0; i < count; i++) out[i] = canvas->pixels[i] | 0xff000000;
}
