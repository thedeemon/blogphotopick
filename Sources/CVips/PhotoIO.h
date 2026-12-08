#pragma once
#include <vips/vips.h>

static inline char *photopick_timestamp(VipsImage *image) {
    const char *fields[] = {"exif-ifd2-DateTimeOriginal", "exif-ifd2-DateTimeDigitized", "exif-ifd0-DateTime"};
    for (size_t i = 0; i < G_N_ELEMENTS(fields); i++) {
        const char *value = NULL;
        if (!vips_image_get_typeof(image, fields[i]) ||
            vips_image_get_string(image, fields[i], &value))
            continue;
        // libvips may append a description after the EXIF date.
        if (g_regex_match_simple("^[0-9]{4}:[0-9]{2}:[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}( |$)", value, 0, 0)) {
            char *stamp = g_strndup(value, 19);
            stamp[4] = stamp[7] = '.';
            return stamp;
        }
    }
    return NULL;
}

// vips_thumbnail handles EXIF orientation and shrink-on-load. Swift cannot
// call the variadic libvips operations directly.
static inline unsigned char *photopick_decode(const char *path, int max_side,
                                              int *width, int *height, char **timestamp) {
    VipsImage *original = NULL, *thumb = NULL, *srgb = NULL, *rgba = NULL;
    unsigned char *pixels = NULL;
    size_t length = 0;
    *timestamp = NULL;
    if (max_side == 0) {
        original = vips_image_new_from_file(path, NULL);
        if (!original || vips_autorot(original, &thumb, NULL))
            goto done;
    } else if (vips_thumbnail(path, &thumb, max_side, "size", VIPS_SIZE_DOWN, NULL)) {
        goto done;
    }
    if (vips_colourspace(thumb, &srgb, VIPS_INTERPRETATION_sRGB, NULL))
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
        if (pixels)
            *timestamp = photopick_timestamp(thumb);
    }

done:
    g_clear_object(&rgba);
    g_clear_object(&srgb);
    g_clear_object(&thumb);
    g_clear_object(&original);
    if (!pixels)
        vips_error_clear();
    return pixels;
}

// Swift cannot call vips_jpegsave's variadic quality option directly.
static inline int photopick_write_jpeg(const void *rgb, size_t length,
                                       int width, int height, const char *path) {
    VipsImage *image = vips_image_new_from_memory(rgb, length, width, height, 3, VIPS_FORMAT_UCHAR);
    if (!image)
        return -1;
    int result = vips_jpegsave(image, path, "Q", 90, NULL);
    g_object_unref(image);
    return result;
}
