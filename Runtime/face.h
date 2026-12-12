#ifndef FACE_ANIMATION_H
#define FACE_ANIMATION_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
enum { FACE_SHAPES = 52, FACE_FLOATS = 61, FACE_HEADER = 32 };
typedef struct {
    const uint8_t *samples;
    uint32_t fps, frames, duration_us, seed, emotion;
} face_track;
/* The input bytes must stay valid and unmodified until the last evaluation. */
int face_open(face_track *track, const void *bytes, size_t length);
/* Output is 52 weights, head XYZ radians, left and right unit gaze XYZ. */
int face_eval(const face_track *track, double seconds, float out[FACE_FLOATS]);
#ifdef __cplusplus
}
#endif
#endif
