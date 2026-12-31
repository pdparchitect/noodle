// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#include <stdbool.h>
#include <pango/pangocairo.h>

// Single-line labels, including scripts that need shaping and fallback fonts. Return the drawn end for the caret.
static inline double browser_label(cairo_t *context, const char *text, double x, double middle, double width, bool address) {
    PangoLayout *layout = pango_cairo_create_layout(context);
    PangoFontDescription *font = pango_font_description_from_string("Sans 14px");
    pango_layout_set_font_description(layout, font);
    pango_font_description_free(font);
    pango_layout_set_width(layout, (int)(width * PANGO_SCALE));
    pango_layout_set_single_paragraph_mode(layout, TRUE);
    pango_layout_set_auto_dir(layout, FALSE);
    pango_layout_set_ellipsize(layout, address ? PANGO_ELLIPSIZE_MIDDLE : PANGO_ELLIPSIZE_END);
    pango_layout_set_text(layout, text, -1);
    int w, h;
    pango_layout_get_pixel_size(layout, &w, &h);
    cairo_move_to(context, x, middle - h / 2);
    pango_cairo_show_layout(context, layout);
    cairo_new_path(context);
    g_object_unref(layout);
    return x + w;
}
