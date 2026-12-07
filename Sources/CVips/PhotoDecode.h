#pragma once
#include <vips/vips.h>

// vips_thumbnail handles EXIF orientation and shrink-on-load. Swift cannot
// call the variadic libvips operations directly.
static inline unsigned char *photopick_decode(const char *path, int max_side,
                                              int *width, int *height) {
    VipsImage *thumb = NULL, *srgb = NULL, *rgba = NULL;
    unsigned char *pixels = NULL;
    size_t length = 0;
    if (vips_thumbnail(path, &thumb, max_side, "size", VIPS_SIZE_DOWN, NULL) ||
        vips_colourspace(thumb, &srgb, VIPS_INTERPRETATION_sRGB, NULL))
        goto done;

    if (srgb->Bands == 3) {
        if (vips_addalpha(srgb, &rgba, NULL))
            goto done;
    } else if (srgb->Bands == 4) {
        rgba = g_object_ref(srgb);
    } else {
        goto done;
    }
    if (rgba->BandFmt == VIPS_FORMAT_UCHAR) {
        *width = rgba->Xsize;
        *height = rgba->Ysize;
        pixels = vips_image_write_to_memory(rgba, &length);
    }

done:
    g_clear_object(&rgba);
    g_clear_object(&srgb);
    g_clear_object(&thumb);
    if (!pixels)
        vips_error_clear();
    return pixels;
}
