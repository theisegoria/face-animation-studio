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

/* Bind once by exact, case-sensitive target names. Extra targets are allowed.
   The map owns no strings and can be reused across all tracks for this rig. */
enum { FACE_MAX_TARGETS = 128 };
typedef struct { uint32_t count, slot[FACE_SHAPES]; } face_morph_map;
const char *face_shape_name(unsigned channel);
int face_bind_morphs(face_morph_map *map, const char *const *names, size_t count);
/* Start with the mesh's default weights. Unmapped entries remain unchanged.
   The output and input pose must be separate arrays. */
int face_apply_morphs(const face_morph_map *map, const float pose[FACE_FLOATS],
                      float *weights, size_t capacity);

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

/* Caller-owned, allocation-free event and sustained-state mixer. The kind order
   defines the seven low bits of the v2 track's reaction mask. Times are seconds. */
enum {
    FACE_STARTLE, FACE_FLINCH, FACE_PAIN_HIT, FACE_EXERTION,
    FACE_FEAR, FACE_PAIN, FACE_EXHAUSTION, FACE_REACTION_KINDS,
    FACE_EVENT_CAPACITY = 64
};
enum { FACE_OPEN = 0, FACE_BILABIAL = 1, FACE_LABIODENTAL = 2 };
typedef struct {
    double onset, hold, decay, head_dip, blink_rate, saccade_rate;
    float pose[FACE_SHAPES];
} face_reaction_style;
typedef struct { int kind; double level, time; } face_event;
typedef struct { double time, from, to; } face_sustained;
typedef struct {
    face_reaction_style styles[FACE_REACTION_KINDS];
    face_event events[FACE_EVENT_CAPACITY];
    face_sustained states[3];
    double time, blink_rate, saccade_rate;
    unsigned count;
} face_reactions;
void face_reactions_init(face_reactions *state);
int face_reaction_default(int kind, face_reaction_style *out);
int face_reaction_configure(face_reactions *state, int kind, const face_reaction_style *style);
int face_post_reaction(face_reactions *state, int kind, double intensity, double seconds);
int face_set_state(face_reactions *state, int kind, double level);
int face_set_state_at(face_reactions *state, int kind, double level, double seconds);
/* Advance monotonically. Pass a fresh base pose and the line's active lip contact. */
int face_reactions_step(face_reactions *state, double seconds, int contact, float pose[FACE_FLOATS]);
uint32_t face_reaction_mask(const void *bytes, size_t length);
#ifdef __cplusplus
}
#endif
#endif
