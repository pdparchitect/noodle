// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#pragma once
#include <stdint.h>

typedef struct TerminalCanvas TerminalCanvas;
TerminalCanvas *TerminalCanvasCreate(int width, int height, int fontHeight, int *cellWidth, int *cellHeight);
void TerminalCanvasDestroy(TerminalCanvas *canvas);
void TerminalCanvasClear(TerminalCanvas *canvas);
void TerminalCanvasDraw(TerminalCanvas *canvas, int column, int row, int cells, const uint16_t *text, int length,
                        uint32_t foreground, uint32_t background, int bold, int underline);
void TerminalCanvasCopy(TerminalCanvas *canvas, uint8_t *destination, uint32_t capacity);
