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

/* Stateful, caller-owned gaze controller. World metres, XYZ radians, +Z forward.
   Targets are snapshots. Positions advance by velocity until replaced. */
typedef struct { double x, y, z; } face_xyz;
typedef struct { face_xyz position, rotation; } face_head_transform;
typedef struct { uint32_t id; face_xyz position, velocity; double salience; } face_target;
typedef struct {
    double pursuit_deg_s, catchup_deg, head_threshold_deg, eye_limit_deg;
    double dwell_s, glance_probability, salience_weight, base_s, peak_deg_s;
} face_gaze_style;
typedef struct {
    face_target targets[8];
    face_head_transform head;
    face_gaze_style style;
    uint32_t count, seed, attended;
    double age, dwell, yaw, pitch, start_yaw, start_pitch, delta_yaw, delta_pitch;
    double elapsed, duration, speed_deg_s, head_yaw, head_pitch, since_change;
} face_gaze;
face_gaze_style face_gaze_defaults(void);
int face_gaze_init(face_gaze *state, uint32_t seed, face_gaze_style style);
int face_set_targets(face_gaze *state, const face_target *targets, size_t count);
int face_set_head_transform(face_gaze *state, face_head_transform transform);
/* Step dt seconds, then overlay the authored pose. dt may be zero for the first sample. */
int face_gaze_step(face_gaze *state, double dt, float pose[FACE_FLOATS]);
#ifdef __cplusplus
}
#endif
#endif
