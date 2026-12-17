/* Optional S-11 contact fitting for the Face Animation Studio C99 runtime.
   Apache-2.0 code. S-11 sample head by FaceNinja (https://faceninja.net/),
   CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/). Keep the
   profile's embedded attribution and Examples/S11-LICENSE.txt with the rig. */
#ifndef FACE_ANIMATION_S11_H
#define FACE_ANIMATION_S11_H
#include "face.h"
#ifdef __cplusplus
extern "C" {
#endif

typedef enum face_s11_status {
    FACE_S11_OK = 0,
    FACE_S11_INVALID_ARGUMENT,
    FACE_S11_WRONG_RIG,
    FACE_S11_WRONG_TARGETS,
    FACE_S11_INVALID_PROFILE,
    FACE_S11_INVALID_TRACK,
    FACE_S11_INVALID_OPTIONS,
    FACE_S11_INVALID_POSE
} face_s11_status;

enum {
    FACE_S11_SOURCE = 0,
    FACE_S11_LIPS = 1,
    FACE_S11_BLINKS = 2,
    FACE_S11_FITTED = FACE_S11_LIPS | FACE_S11_BLINKS
};

/* Owned, immutable data after a successful bind. No heap allocations.
   Use profile.map with face_apply_morphs after sampling a track. */
typedef struct face_s11_profile {
    face_morph_map map;
    double gap[3][1+FACE_SHAPES];
    uint32_t version;
} face_s11_profile;

const char *face_s11_message(face_s11_status status);

/* Bind once, outside the frame loop. Supply original GLB bytes and the 52
   case-sensitive target names in the order used by the loaded mesh.
   Checks the pinned SHA-256 of both files. Releases all input references
   before returning. Any failure clears the output profile. */
face_s11_status face_s11_open(face_s11_profile *out,
                              const void *profile, size_t profile_size,
                              const void *rig, size_t rig_size,
                              const char *const *target_names, size_t target_count);

/* Fit one freshly authored live key after mixing gaze and reactions.
   Exactly 52 canonical weights. The all-zero neutral key is valid.
   In-place live fitting is supported. Failure leaves the output untouched. */
face_s11_status face_s11_fit_weights(const face_s11_profile *profile, unsigned options,
                                     const float *source, size_t source_count,
                                     float *weights, size_t capacity);

/* Use a valid face_open view with its original immutable backing bytes.
   Fit each adjacent key before interpolation. Head angles and unit gaze
   are the original face_eval outputs. Times clamp at both ends. The
   separate output has room for 61 floats and stays untouched on failure.
   Check for FACE_S11_OK explicitly. Unlike face_eval, success is zero. */
face_s11_status face_s11_eval(const face_s11_profile *profile, unsigned options,
                              const face_track *track, double seconds, float *pose, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif
