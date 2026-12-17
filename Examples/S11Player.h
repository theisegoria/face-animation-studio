/* Minimal C99/C++ host for an independently loaded S-11 mesh and tracks.
   Compile Runtime/face.c and Runtime/face_s11.c as C99. Add Runtime to
   your include path. S-11 by FaceNinja (https://faceninja.net/), CC BY 4.0
   https://creativecommons.org/licenses/by/4.0/ . Keep S11-LICENSE.txt. */
#ifndef EXAMPLE_S11_PLAYER_H
#define EXAMPLE_S11_PLAYER_H
#include "face_s11.h"
#include <string.h>

typedef struct s11_player {
    face_s11_profile profile;
    face_track clip;
} s11_player;

typedef struct s11_frame {
    float weights[FACE_SHAPES]; /* Original S-11 target order on all six primitives. */
    float head[3], gaze_left[3], gaze_right[3];
} s11_frame;

/* Bind at asset load. Pass mesh.extras.targetNames from your actual glTF
   loader, in order. Only the borrowed track needs to remain alive. */
static inline face_s11_status s11_player_open(s11_player *player, const void *fit, size_t fit_size,
                                              const void *glb, size_t glb_size,
                                              const char *const *names, size_t count) {
    if (!player) return FACE_S11_INVALID_ARGUMENT;
    memset(player,0,sizeof(*player));
    return face_s11_open(&player->profile,fit,fit_size,glb,glb_size,names,count);
}

static inline face_s11_status s11_player_track(s11_player *player,const void *bytes,size_t length) {
    if (!player) return FACE_S11_INVALID_ARGUMENT;
    if (!player->profile.version) return FACE_S11_INVALID_PROFILE;
    return face_open(&player->clip,bytes,length) ? FACE_S11_OK : FACE_S11_INVALID_TRACK;
}

/* One call per sample, including subframes and reverse scrubbing. Apply the
   returned head rotation about the existing Head joint (node 2), not the
   shoulder root. The caller commits the frame only on FACE_S11_OK. */
static inline face_s11_status s11_player_sample(const s11_player *player,double seconds,
                                                unsigned options,s11_frame *out) {
    if (!player || !out) return FACE_S11_INVALID_ARGUMENT;
    float pose[FACE_FLOATS];
    face_s11_status status=face_s11_eval(&player->profile,options,&player->clip,seconds,pose,FACE_FLOATS);
    if (status!=FACE_S11_OK) return status;
    s11_frame result;
    if (!face_apply_morphs(&player->profile.map,pose,result.weights,FACE_SHAPES))
        return FACE_S11_WRONG_TARGETS;
    memcpy(result.head,pose+52,sizeof(result.head));
    memcpy(result.gaze_left,pose+55,sizeof(result.gaze_left));
    memcpy(result.gaze_right,pose+58,sizeof(result.gaze_right));
    *out=result;
    return FACE_S11_OK;
}
#endif
