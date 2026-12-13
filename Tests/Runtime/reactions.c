/* Minimal engine-side check. Compile with Runtime/face.c and -IRuntime. */
#include "face.h"
#include <math.h>
#include <stdio.h>

int main(void) {
    face_reactions runtime;
    face_reactions_init(&runtime);
    if (!face_post_reaction(&runtime, FACE_STARTLE, 1, .025) ||
        !face_set_state(&runtime, FACE_FEAR, .8) ||
        !face_post_reaction(&runtime, FACE_PAIN_HIT, .9, .64)) return 1;
    double peak = 0;
    for (int tick = 0; tick <= 120; ++tick) {
        float pose[FACE_FLOATS] = {0};
        pose[57] = pose[60] = 1; /* Neutral forward gaze */
        double t = tick / 60.0;
        if (tick == 54 && !face_set_state_at(&runtime, FACE_PAIN, .6, t)) return 1;
        if (tick == 72 && !face_set_state_at(&runtime, FACE_FEAR, 0, t)) return 1;
        if (tick == 87 && !face_set_state_at(&runtime, FACE_PAIN, 0, t)) return 1;
        int contact = t < .13 ? FACE_BILABIAL : FACE_OPEN;
        if (!face_reactions_step(&runtime, t, contact, pose)) return 1;
        if (contact && (pose[24] || pose[51] || pose[26] != 1)) return 1;
        if (tick == 4 && (pose[8] != 1 || pose[45] < .6f || pose[52] <= .1f)) return 1;
        if (tick == 60 && (pose[0] <= 0 || pose[20] <= 0 || pose[47] <= 0)) return 1;
        peak = fmax(peak, runtime.blink_rate);
    }
    if (peak <= 1 || runtime.blink_rate != 1 || runtime.saccade_rate != 1 || runtime.count) return 1;
    puts("121 poses, contact preserved, both states released.");
    return 0;
}
