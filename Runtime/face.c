#include "face.h"
#include <math.h>
#include <string.h>

static uint32_t read32(const uint8_t *p) {
    return p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static float scalar(const uint8_t *p) {
    uint32_t u = read32(p);
    float value;
    memcpy(&value, &u, sizeof(value));
    return value;
}
int face_open(face_track *track, const void *bytes, size_t length) {
    if (!track) return 0;
    memset(track, 0, sizeof(*track));
    const uint8_t *p = (const uint8_t *)bytes;
    if (!p || length < FACE_HEADER || memcmp(p, "FTRK", 4) ||
        read32(p + 4) != (1u | (FACE_FLOATS << 16)) || read32(p + 20)) return 0;
    uint32_t fps = read32(p + 8), n = read32(p + 12), us = read32(p + 16);
    if (fps != 60 || us == 0 || us > 600000000 || read32(p + 28) >= 12 ||
        n != 1 + ((uint64_t)us * fps + 999999) / 1000000 ||
        length != FACE_HEADER + (size_t)n * FACE_FLOATS * 4) return 0;
    const uint8_t *samples = p + FACE_HEADER;
    for (uint32_t i = 0; i < n; ++i) {
        const uint8_t *row = samples + i * FACE_FLOATS * 4;
        for (int j = 0; j < FACE_FLOATS; ++j) {
            float value = scalar(row + j * 4);
            if (!isfinite(value) || (j < FACE_SHAPES && (value < 0 || value > 1)) ||
                (j >= 52 && j < 55 && fabsf(value) > 3.141593f) ||
                (j >= 55 && fabsf(value) > 1)) return 0;
        }
        for (int j = 55; j <= 58; j += 3) {
            float x = scalar(row + j*4), y = scalar(row + j*4+4), z = scalar(row + j*4+8);
            if (fabsf(x*x+y*y+z*z-1) > .001f || z <= 0) return 0;
        }
    }
    track->samples = samples;
    track->fps = fps;
    track->frames = n;
    track->duration_us = us;
    track->seed = read32(p + 24);
    track->emotion = read32(p + 28);
    return 1;
}
int face_eval(const face_track *track, double seconds, float out[FACE_FLOATS]) {
    if (!track || !track->samples || !track->frames || !out || !isfinite(seconds)) return 0;
    double x = fmin(fmax(seconds, 0), track->duration_us / 1e6) * track->fps;
    uint32_t i = (uint32_t)x;
    if (i >= track->frames - 1) i = track->frames - 2;
    double last = fmin(i+1.0, track->duration_us / 1e6 * track->fps);
    float t = (float)((x-i)/(last-i));
    const uint8_t *a = track->samples + i * FACE_FLOATS * 4;
    for (int j = 0; j < FACE_FLOATS; ++j, a += 4) {
        float v = scalar(a);
        out[j] = v + (scalar(a + FACE_FLOATS * 4) - v) * t;
    }
    for (int j = 55; j <= 58; j += 3) {
        float *q = out + j;
        float norm = sqrtf(q[0]*q[0]+q[1]*q[1]+q[2]*q[2]);
        if (norm > 0) for (int k = 0; k < 3; ++k) q[k] /= norm;
    }
    return 1;
}
