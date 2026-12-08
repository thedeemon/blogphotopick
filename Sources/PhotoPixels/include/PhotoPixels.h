#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint8_t *data;
    int width, height;
} PPImage;

// Owns and replaces the caller's GLib-allocated buffer as operations succeed.
// On either return path the caller still owns image->data.
bool pp_geometry(PPImage *image, int turns, double angle, const double *crop,
                 int max_width, int max_height);
void pp_levels(uint8_t *data, int width, int height, bool automatic, double gamma);
