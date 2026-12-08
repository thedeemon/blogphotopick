#include "PhotoPixels.h"
#include <glib.h>
#include <math.h>
#include <string.h>

static PPImage allocate_image(int width, int height) {
    PPImage out = {NULL, width, height};
    if (width > 0 && height > 0)
        out.data = g_try_malloc_n((size_t)width * height, 4);
    return out;
}

static uint8_t *pixel(PPImage image, int x, int y) {
    return image.data + ((size_t)y * image.width + x) * 4;
}

static void replace(PPImage *image, PPImage result) {
    g_free(image->data);
    *image = result;
}

static bool quarter_turn(PPImage *image, int turns) {
    int w = image->width, h = image->height;
    PPImage out = allocate_image(turns == 2 ? w : h, turns == 2 ? h : w);
    if (!out.data) return false;
    for (int y = 0; y < out.height; y++) {
        for (int x = 0; x < out.width; x++) {
            int sx, sy;
            switch (turns) {
                case 1: sx = w-1-y; sy = x; break;
                case 2: sx = w-1-x; sy = h-1-y; break;
                default: sx = y; sy = h-1-x; break;
            }
            memcpy(pixel(out, x, y), pixel(*image, sx, sy), 4);
        }
    }
    replace(image, out);
    return true;
}

typedef struct { int x, y; } Point;

static bool inside(Point p, const Point corners[4]) {
    int first = 0;
    for (int i = 0; i < 4; i++) {
        Point a = corners[i], b = corners[(i+1) % 4];
        int64_t cross = (int64_t)(p.x-a.x)*(b.y-a.y) - (int64_t)(p.y-a.y)*(b.x-a.x);
        int sign = (cross > 0) - (cross < 0);
        if (i && sign != first) return false;
        first = sign;
    }
    return true;
}

static bool fine_rotate(PPImage *image, double angle) {
    int w = image->width, h = image->height, cx = w/2, cy = h/2;
    double c = cos(angle), s = sin(angle);
    Point a = {(int)(cx*c - cy*s), (int)(cx*s + cy*c)};
    Point b = w >= h ? (Point){(int)(-cx*c - cy*s), (int)(-cx*s + cy*c)}
                     : (Point){(int)(cx*c + cy*s), (int)(cx*s - cy*c)};
    Point corners[] = {a, b, {-a.x, -a.y}, {-b.x, -b.y}};
    int bx = 0, by = 0;
    int64_t best = 0;
    // Blogsort probes 100 edge positions, truncating each term separately.
    for (int t = 0; t < 100; t++) {
        int x = (int64_t)t*a.x/100 + (int64_t)(100-t)*b.x/100;
        int y = (int64_t)t*a.y/100 + (int64_t)(100-t)*b.y/100;
        int64_t area = (int64_t)abs(x)*abs(y);
        if (area > best && inside((Point){x, -y}, corners)) {
            bx = abs(x); by = abs(y); best = area;
        }
    }
    PPImage out = allocate_image(2*bx, 2*by);
    if (!out.data) return false;
    const int64_t unit = 1 << 24;
    int64_t dx = (int64_t)(c*unit), dy = (int64_t)(s*unit);
    for (int y = 0; y < out.height; y++) {
        int64_t sx = (int64_t)((-bx*c - (y-by)*s + cx)*unit);
        int64_t sy = (int64_t)((-bx*s + (y-by)*c + cy)*unit);
        for (int x = 0; x < out.width; x++, sx += dx, sy += dy) {
            int ix = MAX(0, sx >> 24), iy = MAX(0, sy >> 24);
            uint8_t *dest = pixel(out, x, y);
            if (ix >= w-1 || iy >= h-1) {
                memcpy(dest, pixel(*image, w-1, h-1), 4);
                continue;
            }
            int kx = (sx >> 16) & 255, ky = (sy >> 16) & 255;
            const uint8_t *top = pixel(*image, ix, iy), *bottom = pixel(*image, ix, iy+1);
            for (int ch = 0; ch < 4; ch++) {
                int upper = top[ch]*(256-kx) + top[4+ch]*kx;
                int lower = bottom[ch]*(256-kx) + bottom[4+ch]*kx;
                dest[ch] = (upper*(256-ky) + lower*ky) >> 16;
            }
        }
    }
    replace(image, out);
    return true;
}

static bool crop_image(PPImage *image, const double *crop) {
    int left = crop[0]*image->width, top = crop[1]*image->height;
    int right = crop[2]*image->width, bottom = crop[3]*image->height;
    if (left < 0 || top < 0 || right > image->width || bottom > image->height) return false;
    PPImage out = allocate_image(right-left, bottom-top);
    if (!out.data) return false;
    for (int y = 0; y < out.height; y++)
        memcpy(pixel(out, 0, y), pixel(*image, left, y+top), (size_t)out.width*4);
    replace(image, out);
    return true;
}

typedef struct { int first, last, first_weight, last_weight; } Span;

static Span span(int index, int count, long double ratio, int middle_weight) {
    long double start = index * ratio;
    int first = (int)start, last = (int)((index+1)*ratio);
    int middle = (last-first-1)*middle_weight;
    int left = (int)((1 - (start-first))/ratio*256 + 0.5L);
    left = MIN(left, 256-middle);
    // The final output pixel on each axis uses only its first source sample.
    return (Span){first, index == count-1 ? first : last, left, 256-left-middle};
}

static int weight(Span span, int pos, int middle) {
    if (span.last == span.first) return 256;
    if (pos == span.first) return span.first_weight;
    if (pos == span.last) return span.last_weight;
    return middle;
}

static bool resize_for_blog(PPImage *image, int max_width, int max_height) {
    int w = MIN(image->width, max_width);
    int h = (int64_t)image->height*w/image->width;
    if (h > max_height) {
        h = max_height;
        w = (int64_t)image->width*h/image->height;
    }
    // Keep extreme panoramas representable on a one-pixel axis.
    w = MAX(w, 1); h = MAX(h, 1);
    if (w == image->width && h == image->height) return true;
    PPImage out = allocate_image(w, h);
    if (!out.data) return false;
    long double rx = (long double)image->width/w, ry = (long double)image->height/h;
    int kx = (int)(256/rx + 0.5L), ky = (int)(256/ry + 0.5L);
    Span *columns = g_new(Span, w);
    for (int x = 0; x < w; x++) columns[x] = span(x, w, rx, kx);
    for (int y = 0; y < h; y++) {
        Span rows = span(y, h, ry, ky);
        for (int x = 0; x < w; x++) {
            Span col = columns[x];
            int64_t sum[4] = {0};
            for (int sy = rows.first; sy <= rows.last; sy++) {
                int wy = weight(rows, sy, ky);
                if (!wy) continue;
                for (int sx = col.first; sx <= col.last; sx++) {
                    int factor = wy*weight(col, sx, kx);
                    const uint8_t *src = pixel(*image, sx, sy);
                    for (int ch = 0; ch < 4; ch++) sum[ch] += (int64_t)src[ch]*factor;
                }
            }
            for (int ch = 0; ch < 4; ch++) pixel(out, x, y)[ch] = (uint8_t)(sum[ch] >> 16);
        }
    }
    g_free(columns);
    replace(image, out);
    return true;
}

bool pp_geometry(PPImage *image, int turns, double angle, const double *crop,
                 int max_width, int max_height) {
    return (!(turns & 3) || quarter_turn(image, turns & 3))
        && (angle == 0 || fine_rotate(image, angle))
        && (!crop || crop_image(image, crop))
        && resize_for_blog(image, max_width, max_height);
}

void pp_levels(uint8_t *data, int width, int height, bool automatic, double gamma) {
    size_t length = (size_t)width*height*4;
    int lo = 255, hi = 0;
    if (automatic) {
        for (size_t i = 0; i < length; i += 4)
            for (int ch = 0; ch < 3; ch++) {
                lo = MIN(lo, data[i+ch]); hi = MAX(hi, data[i+ch]);
            }
    }
    uint8_t table[256];
    for (int i = 0; i < 256; i++) {
        int value = (hi > lo && i >= lo && i <= hi) ? (i-lo)*255/(hi-lo) : i;
        table[i] = fabs(gamma-1) > 0.001 ? (uint8_t)(pow(value/255.0, 1.0/gamma)*255) : value;
    }
    for (size_t i = 0; i < length; i += 4)
        for (int ch = 0; ch < 3; ch++) data[i+ch] = table[data[i+ch]];
}
