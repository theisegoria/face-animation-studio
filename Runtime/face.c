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
    if (!p || length < FACE_HEADER || memcmp(p, "FTRK", 4)) return 0;
    uint32_t format = read32(p + 4), extra = read32(p + 20);
    if (format == (2u | (FACE_FLOATS << 16))) {
        if (extra != 12 || length < FACE_HEADER + 12 ||
            read32(p+32) != 1 || read32(p+36) || read32(p+40)) return 0;
    } else if (format != (1u | (FACE_FLOATS << 16)) || extra) return 0;
    uint32_t fps = read32(p + 8), n = read32(p + 12), us = read32(p + 16);
    if (fps != 60 || us == 0 || us > 600000000 || read32(p + 28) >= 12 ||
        n != 1 + ((uint64_t)us * fps + 999999) / 1000000 ||
        length != FACE_HEADER + extra + (size_t)n * FACE_FLOATS * 4) return 0;
    const uint8_t *samples = p + FACE_HEADER + extra;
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

/* Gaze is tracked in world angles. Inverting the current head transform after
   integration keeps head compensation independent of the pursuit speed limit. */
static const double rad = 0.017453292519943295;
static double bound(double x, double limit) { return fmin(limit, fmax(-limit, x)); }
static int valid_xyz(face_xyz v, double m) {
    return fabs(v.x) <= m && fabs(v.y) <= m && fabs(v.z) <= m;
}
face_gaze_style face_gaze_defaults(void) {
    return (face_gaze_style){30, 4, 20, 35, .65, .12, 1, .032, 650};
}
int face_gaze_init(face_gaze *s, uint32_t seed, face_gaze_style a) {
    if (!s || !(a.pursuit_deg_s > 0 && a.pursuit_deg_s <= 180 &&
        a.catchup_deg >= .1 && a.catchup_deg <= 90 &&
        a.head_threshold_deg >= 0 && a.head_threshold_deg <= 90 &&
        a.eye_limit_deg >= 1 && a.eye_limit_deg <= 35 &&
        a.dwell_s >= .05 && a.dwell_s <= 60 &&
        a.glance_probability >= 0 && a.glance_probability <= 1 &&
        a.salience_weight >= 0 && a.salience_weight <= 10 &&
        a.base_s >= .005 && a.base_s <= .25 &&
        a.peak_deg_s >= 50 && a.peak_deg_s <= 2000)) return 0;
    memset(s, 0, sizeof(*s));
    s->style = a;
    s->seed = seed;
    return 1;
}
int face_set_targets(face_gaze *s, const face_target *targets, size_t count) {
    if (!s || count > 8 || (count && !targets)) return 0;
    for (size_t i = 0; i < count; ++i) {
        face_target t = targets[i];
        if (!t.id || !valid_xyz(t.position,1e6) || !valid_xyz(t.velocity,1e4) ||
            !(t.salience >= 0 && t.salience <= 1)) return 0;
        for (size_t j = 0; j < i; ++j) if (targets[j].id == t.id) return 0;
    }
    if (count) memmove(s->targets, targets, count * sizeof(*targets));
    s->count = (uint32_t)count;
    s->age = 0;
    return 1;
}
int face_set_head_transform(face_gaze *s, face_head_transform transform) {
    if (!s || !valid_xyz(transform.position,1e6) ||
        !valid_xyz(transform.rotation,180*rad)) return 0;
    s->head = transform;
    return 1;
}
static double random01(face_gaze *s) {
    s->seed = s->seed * 1664525u + 1013904223u;
    return s->seed / 4294967296.0;
}
static int attend(face_gaze *s, double dt) {
    int current = -1, best = -1;
    double score = -1;
    s->dwell -= dt;
    for (uint32_t i = 0; i < s->count; ++i) {
        const face_target *t = &s->targets[i];
        if (t->salience == 0) continue;
        if (t->id == s->attended) current = (int)i;
        double weight = t->salience;
        if (weight > score) { best = (int)i; score = weight; }
    }
    if (current >= 0 && s->dwell > 0) return current;
    if (best < 0) return -1;
    if (current >= 0 && current == best && random01(s) < s->style.glance_probability) {
        double total = 0;
        for (uint32_t i = 0; i < s->count; ++i) {
            if ((int)i == current || !s->targets[i].salience) continue;
            double weight = pow(s->targets[i].salience, s->style.salience_weight);
            total += weight;
            if (random01(s) * total < weight) best = (int)i;
        }
    }
    s->dwell = s->style.dwell_s * (.85 + .30 * random01(s));
    return best;
}
static void inverse_rotate(double *a, double *b, double angle) {
    double t = cos(angle) * *a + sin(angle) * *b;
    *b = cos(angle) * *b - sin(angle) * *a;
    *a = t;
}
static face_xyz local(face_xyz v, face_xyz rotation) {
    inverse_rotate(&v.x,&v.y,rotation.z);
    inverse_rotate(&v.z,&v.x,rotation.y);
    inverse_rotate(&v.y,&v.z,rotation.x);
    return v;
}
static void aim_eye(float *pose, int eye, face_xyz v, double cone) {
    v.x += eye ? .032 : -.032;
    double r = hypot(v.x,v.y);
    double a = fmin(cone,atan2(r,v.z));
    double k = r > 1e-10 ? sin(a)/r : 0;
    if (!k) a = 0;
    int index = 55 + 3*eye;
    pose[index] = (float)(v.x*k);
    pose[index+1] = (float)(v.y*k);
    pose[index+2] = (float)cos(a);
    double outward = (eye ? -1 : 1) * v.x*k / sin(cone);
    double up = v.y*k / sin(cone);
    pose[10+eye] = (float)fmax(0,-up);
    pose[12+eye] = (float)fmax(0,-outward);
    pose[14+eye] = (float)fmax(0,outward);
    pose[16+eye] = (float)fmax(0,up);
    pose[8+eye] = fmaxf(pose[8+eye],(float)(-.30*up));
    pose[20+eye] = fmaxf(pose[20+eye],(float)(.24*up));
}
int face_gaze_step(face_gaze *s, double dt, float pose[FACE_FLOATS]) {
    if (!s || !pose || !(dt >= 0 && dt <= 1) || !s->style.peak_deg_s || s->count > 8) return 0;
    int i = attend(s,dt);
    if (i < 0) {
        face_gaze_style style = s->style;
        face_head_transform head = s->head;
        face_gaze_init(s,s->seed,style);
        s->head = head;
        return 1;
    }
    face_target t = s->targets[i];
    face_xyz d = { t.position.x + t.velocity.x*s->age - s->head.position.x,
                   t.position.y + t.velocity.y*s->age - s->head.position.y,
                   t.position.z + t.velocity.z*s->age - s->head.position.z };
    s->age += dt;
    double distance = hypot(hypot(d.x,d.y),d.z);
    if (distance < .001) { s->attended = 0; return 1; }
    double yaw = atan2(d.x,d.z), pitch = atan2(d.y,hypot(d.x,d.z));
    double dx = remainder(yaw-s->yaw,360*rad), dy = pitch-s->pitch;
    double error = hypot(dx,dy);
    int changed = t.id != s->attended;
    s->since_change = changed ? 0 : s->since_change + dt;
    s->attended = t.id;
    face_gaze_style a = s->style;
    if (changed || (s->elapsed >= s->duration && error > a.catchup_deg*rad)) {
        s->start_yaw = s->yaw;
        s->start_pitch = s->pitch;
        s->delta_yaw = dx;
        s->delta_pitch = dy;
        s->elapsed = 0;
        s->duration = error < 1e-10 ? 0 : a.base_s + 1.5*error/(rad*a.peak_deg_s);
    }
    if (s->elapsed < s->duration) {
        s->elapsed = fmin(s->duration,s->elapsed+dt);
        double u = s->elapsed/s->duration, w = u*u*(3-2*u);
        s->yaw = s->start_yaw + s->delta_yaw*w;
        s->pitch = s->start_pitch + s->delta_pitch*w;
        s->speed_deg_s = 6*u*(1-u)*hypot(s->delta_yaw,s->delta_pitch)/(s->duration*rad);
    } else {
        double move = fmin(error,dt*a.pursuit_deg_s*rad);
        if (error > 0) { s->yaw += move*dx/error; s->pitch += move*dy/error; }
        s->speed_deg_s = dt > 0 ? move/(dt*rad) : 0;
    }
    face_xyz r = s->head.rotation;
    face_xyz h = local(d,r);
    double shift = atan2(hypot(h.x,h.y),h.z);
    double amount = shift > a.head_threshold_deg*rad + 1e-8 && s->since_change >= .08 ? .65 : 0;
    double gain = 1-exp(-dt/.14);
    s->head_yaw += gain*(bound(amount*atan2(h.x,h.z),80*rad)-s->head_yaw);
    s->head_pitch += gain*(bound(-amount*atan2(h.y,hypot(h.x,h.z)),45*rad)-s->head_pitch);
    r.x = bound(r.x+s->head_pitch,180*rad);
    r.y = bound(r.y+s->head_yaw,180*rad);
    pose[52] = (float)r.x; pose[53] = (float)r.y; pose[54] = (float)r.z;
    face_xyz ray = {distance*sin(s->yaw)*cos(s->pitch), distance*sin(s->pitch),
                    distance*cos(s->yaw)*cos(s->pitch)};
    ray = local(ray,r);
    for (int eye = 0; eye < 2; ++eye) aim_eye(pose,eye,ray,a.eye_limit_deg*rad);
    return 1;
}
