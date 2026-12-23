// Small wrappers so Zig only sees a few plain functions.
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <math.h>
#define NANOSVG_IMPLEMENTATION
#include "nanosvg.h"
#define NANOSVGRAST_IMPLEMENTATION
#include "nanosvgrast.h"
// Draws an SVG into a size*size RGBA picture. `text` is changed while reading.
int dr_svg(char *text, unsigned char *rgba, int size) {
    NSVGimage *im = nsvgParse(text, "px", 96);
    if (!im) return 0;
    int ok = 0;
    if (im->shapes && im->width > 0 && im->height > 0) {
        float s = size / fmaxf(im->width, im->height);
        NSVGrasterizer *r = nsvgCreateRasterizer();
        if (r) {
            nsvgRasterize(r, im, (size - im->width * s) / 2, (size - im->height * s) / 2, s, rgba, size, size, size * 4);
            nsvgDeleteRasterizer(r);
            ok = 1;
        }
    }
    nsvgDelete(im);
    return ok;
}
