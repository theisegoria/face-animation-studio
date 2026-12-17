/* Face Animation Studio. Optional S-11 contact profile reader, Apache-2.0.
   S-11 by FaceNinja, CC BY 4.0. See Examples/S11-LICENSE.txt. */
#include "face_s11.h"
#include <float.h>
#include <math.h>
#include <string.h>

/* SHA-256 over two public, fixed-size files at bind time. These pins identify
   the exact reviewed pairing. They are not signatures or a trust service. */
static const uint8_t rig_sha256[32] = {
    0xde,0x43,0x18,0xa1,0x08,0x25,0x6a,0xd6,0x99,0x3a,0x24,0x9f,0x5d,0xa1,0xe5,0x2e,
    0x1e,0x85,0x4d,0xfd,0x32,0x60,0x74,0x45,0x03,0x6e,0x6a,0xaa,0xc4,0x61,0x96,0xc1
};
static const uint8_t profile_sha256[32] = {
    0x3e,0xc4,0x20,0x26,0x26,0xfc,0xd1,0xfb,0xfc,0x2c,0xe5,0xd8,0xa5,0x48,0xb1,0xad,
    0xa7,0xdb,0x4b,0xe0,0xef,0x0c,0x27,0x0c,0xe3,0x9f,0x32,0x64,0xde,0xfe,0x9e,0x90
};

static uint32_t rotr(uint32_t x, unsigned n) { return (x>>n) | (x<<(32-n)); }

static void compress(uint32_t state[8], const uint8_t block[64]) {
    static const uint32_t k[64] = {
        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
    };
    uint32_t w[64];
    for (unsigned i=0;i<16;i++) {
        const uint8_t *p=block+4*i;
        w[i]=((uint32_t)p[0]<<24) | ((uint32_t)p[1]<<16) | ((uint32_t)p[2]<<8) | p[3];
    }
    for (unsigned i=16;i<64;i++) {
        uint32_t a=w[i-15], b=w[i-2];
        uint32_t x=rotr(a,7)^rotr(a,18)^(a>>3), y=rotr(b,17)^rotr(b,19)^(b>>10);
        w[i]=w[i-16]+x+w[i-7]+y;
    }
    uint32_t a=state[0], b=state[1], c=state[2], d=state[3];
    uint32_t e=state[4], f=state[5], g=state[6], h=state[7];
    for (unsigned i=0;i<64;i++) {
        uint32_t s0=rotr(a,2)^rotr(a,13)^rotr(a,22), s1=rotr(e,6)^rotr(e,11)^rotr(e,25);
        uint32_t t1=h+s1+((e&f)^(~e&g))+k[i]+w[i], t2=s0+((a&b)^(a&c)^(b&c));
        h=g; g=f; f=e; e=d+t1; d=c; c=b; b=a; a=t1+t2;
    }
    state[0]+=a; state[1]+=b; state[2]+=c; state[3]+=d;
    state[4]+=e; state[5]+=f; state[6]+=g; state[7]+=h;
}

static int digest_matches(const uint8_t *bytes, size_t length, const uint8_t expected[32]) {
    uint32_t state[8]={0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,
                       0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
    const uint64_t bits=(uint64_t)length*8;
    while (length>=64) { compress(state,bytes); bytes+=64; length-=64; }
    uint8_t tail[128]={0};
    const size_t end=length<56 ? 64 : 128;
    memcpy(tail,bytes,length);
    tail[length]=0x80;
    for (unsigned i=0;i<8;i++) tail[end-1-i]=(uint8_t)(bits>>(8*i));
    compress(state,tail);
    if (end==128) compress(state,tail+64);
    for (unsigned i=0;i<32;i++)
        if ((uint8_t)(state[i/4]>>(24-8*(i%4)))!=expected[i]) return 0;
    return 1;
}

static uint32_t word(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1]<<8) | ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24);
}

const char *face_s11_message(face_s11_status status) {
    switch (status) {
    case FACE_S11_OK: return "OK";
    case FACE_S11_INVALID_ARGUMENT: return "Invalid argument or output capacity.";
    case FACE_S11_WRONG_RIG: return "Expected the original bundled S11.glb bytes.";
    case FACE_S11_WRONG_TARGETS: return "Expected all 52 S-11 target names in their original order.";
    case FACE_S11_INVALID_PROFILE: return "Invalid or unsupported S-11 profile.";
    case FACE_S11_INVALID_TRACK: return "Invalid FTRK view or key.";
    case FACE_S11_INVALID_OPTIONS: return "Unknown contact options.";
    case FACE_S11_INVALID_POSE: return "Expected 52 finite weights between zero and one.";
    }
    return "Unknown S-11 status.";
}

/* Canonical channel indices, verified against the loaded rig at bind time. */
enum { CHEEK=6, BLINK=8, LOOK_IN=12, LOOK_OUT=14, LOOK_UP=16, SQUINT=18, WIDE=20,
       CLOSE=26, ROLL=39, SHRUG=41 };

static int valid_profile(const face_s11_profile *p) {
    if (!p || p->version!=1 || p->map.count!=FACE_SHAPES) return 0;
    for (unsigned i=0;i<FACE_SHAPES;i++) if (p->map.slot[i]!=i) return 0;
    for (unsigned g=0;g<3;g++) for (unsigned i=0;i<=FACE_SHAPES;i++)
        if (!isfinite(p->gap[g][i])) return 0;
    for (unsigned eye=0;eye<2;eye++) {
        const double *v=p->gap[1+eye]+1;
        if (!(v[BLINK+eye]<0 && v[WIDE+eye]>0 && v[SQUINT+eye]<0 && v[CHEEK+eye]<0)) return 0;
    }
    return p->gap[0][1+CLOSE]<0 && p->gap[0][1+SHRUG]<0;
}

face_s11_status face_s11_open(face_s11_profile *out,
                              const void *profile, size_t profile_size,
                              const void *rig, size_t rig_size,
                              const char *const *target_names, size_t target_count) {
    if (!out) return FACE_S11_INVALID_ARGUMENT;
    memset(out,0,sizeof(*out));
    if (!profile || !rig || !target_names || sizeof(float)!=4 || sizeof(double)!=8 ||
        FLT_RADIX!=2 || FLT_MANT_DIG!=24 || DBL_MANT_DIG!=53) return FACE_S11_INVALID_ARGUMENT;
    const uint8_t *p=(const uint8_t *)profile;
    if (profile_size!=1972 || memcmp(p,"FS11",4) || word(p+4)!=1 || word(p+8)!=43995512 ||
        word(p+12)!=32211 || word(p+16)!=62498 || word(p+20)!=0 || word(p+24)!=2 ||
        word(p+28)!=6 || word(p+32)!=FACE_SHAPES || word(p+36)!=profile_size-1400 ||
        memcmp(p+40,rig_sha256,32) || word(p+124) || !digest_matches(p,profile_size,profile_sha256))
        return FACE_S11_INVALID_PROFILE;
    if (rig_size!=word(p+8) || !digest_matches((const uint8_t *)rig,rig_size,rig_sha256))
        return FACE_S11_WRONG_RIG;
    face_s11_profile result;
    memset(&result,0,sizeof(result));
    result.version=1;
    if (target_count!=FACE_SHAPES || !face_bind_morphs(&result.map,target_names,target_count))
        return FACE_S11_WRONG_TARGETS;
    for (unsigned i=0;i<FACE_SHAPES;i++)
        if (result.map.slot[i]!=p[72+i]) return FACE_S11_WRONG_TARGETS;
    for (unsigned g=0;g<3;g++) for (unsigned i=0;i<=FACE_SHAPES;i++) {
        const uint8_t *entry=p+128+8*(g*(1+FACE_SHAPES)+i);
        const uint64_t bits=(uint64_t)word(entry) | ((uint64_t)word(entry+4)<<32);
        memcpy(&result.gap[g][i],&bits,8);
    }
    if (!valid_profile(&result)) return FACE_S11_INVALID_PROFILE;
    *out=result;
    return FACE_S11_OK;
}

static double distance_mm(const double *gap, const float *weights) {
    double separation=gap[0];
    for (unsigned i=0;i<FACE_SHAPES;i++) separation+=(double)weights[i]*gap[i+1];
    return separation;
}

static void lips(const double *gap, float *v) {
    const double close=v[CLOSE];
    if (close<=0) return;
    double excess=-0.38+1.25*v[ROLL]-distance_mm(gap,v);
    for (unsigned i=0;i<2 && excess>0;i++) {
        const unsigned slot=i ? SHRUG : CLOSE;
        const double available=v[slot]*(i ? close : 1);
        const double release=fmin(available,excess/-gap[slot+1]);
        v[slot]=(float)(v[slot]-release);
        excess+=release*gap[slot+1];
    }
}

static void eyelid(const double *gap, unsigned eye, float *v) {
    const double amount=v[BLINK+eye];
    if (amount<=0.45) return;
    const double t=fmin(1,(amount-0.45)/0.5), influence=t*t*(3-2*t);
    const double up=v[LOOK_UP+eye], lateral=(double)v[LOOK_IN+eye]-v[LOOK_OUT+eye];
    const double target=gap[0]+amount*gap[1+BLINK+eye]-2.25*up*up-1.25*lateral*lateral;
    double excess=(distance_mm(gap,v)-target)*influence;
    const unsigned slots[3]={WIDE+eye,SQUINT+eye,CHEEK+eye};
    for (unsigned i=0;i<3 && excess>1e-6;i++) {
        const unsigned slot=slots[i];
        const double direction=i ? 1 : -1;
        double limit=i ? 1.0-v[slot] : v[slot];
        if (i==2) limit=fmin(0.34,limit);
        const double travel=-gap[1+slot]*direction, delta=fmin(limit,excess/travel);
        v[slot]=(float)(v[slot]+direction*delta);
        excess-=travel*delta;
    }
}

static int valid_weights(const float *v) {
    for (unsigned i=0;i<FACE_SHAPES;i++) if (!(v[i]>=0 && v[i]<=1)) return 0;
    return 1;
}

static void fit(const face_s11_profile *p, unsigned options, float *v) {
    if (options&FACE_S11_LIPS) lips(p->gap[0],v);
    if (options&FACE_S11_BLINKS) {
        eyelid(p->gap[1],0,v);
        eyelid(p->gap[2],1,v);
    }
}

face_s11_status face_s11_fit_weights(const face_s11_profile *profile, unsigned options,
                                     const float *source, size_t count, float *weights, size_t capacity) {
    if (!source || !weights || count!=FACE_SHAPES || capacity<FACE_SHAPES) return FACE_S11_INVALID_ARGUMENT;
    if (!valid_profile(profile)) return FACE_S11_INVALID_PROFILE;
    if (options>FACE_S11_FITTED) return FACE_S11_INVALID_OPTIONS;
    if (!valid_weights(source)) return FACE_S11_INVALID_POSE;
    float v[FACE_SHAPES];
    memcpy(v,source,sizeof(v));
    fit(profile,options,v);
    if (!valid_weights(v)) return FACE_S11_INVALID_POSE;
    memcpy(weights,v,sizeof(v));
    return FACE_S11_OK;
}

static int key(const face_track *track, uint32_t index, float v[FACE_FLOATS]) {
    const uint8_t *raw=track->samples+index*4*FACE_FLOATS;
    for (unsigned i=0;i<FACE_FLOATS;i++) {
        uint32_t bits=word(raw+4*i);
        memcpy(v+i,&bits,4);
        if (!isfinite(v[i])) return 0;
        if (i>=52 && i<55 && fabsf(v[i])>3.141593f) return 0;
        if (i>=55 && fabsf(v[i])>1) return 0;
    }
    for (unsigned i=55;i<=58;i+=3) {
        const float norm=v[i]*v[i]+v[i+1]*v[i+1]+v[i+2]*v[i+2];
        if (fabsf(norm-1)>0.001f || v[i+2]<=0) return 0;
    }
    return valid_weights(v);
}

face_s11_status face_s11_eval(const face_s11_profile *profile, unsigned options,
                              const face_track *track, double seconds, float *pose, size_t capacity) {
    if (!pose || capacity<FACE_FLOATS || !isfinite(seconds)) return FACE_S11_INVALID_ARGUMENT;
    if (!valid_profile(profile)) return FACE_S11_INVALID_PROFILE;
    if (options>FACE_S11_FITTED) return FACE_S11_INVALID_OPTIONS;
    if (!track || !track->samples || track->fps!=60 || track->emotion>=12 || !track->duration_us ||
        track->duration_us>600000000 || track->frames!=1+((uint64_t)track->duration_us*60+999999)/1000000)
        return FACE_S11_INVALID_TRACK;
    const double duration=track->duration_us/1e6, time=fmax(0,fmin(duration,seconds)), x=time*60;
    uint32_t index=(uint32_t)x;
    if (index>=track->frames-1) index=track->frames-2;
    float a[FACE_FLOATS], b[FACE_FLOATS], output[FACE_FLOATS];
    if (!key(track,index,a) || !key(track,index+1,b) || !face_eval(track,seconds,output))
        return FACE_S11_INVALID_TRACK;
    if (options) {
        /* Match the editor's exact-key snap and partial final interval. The
           nonlinear correction belongs to each key, before interpolation. */
        fit(profile,options,a);
        fit(profile,options,b);
        const double start=index/60.0, end=fmin(duration,(index+1)/60.0), nearest=round(x);
        if (fabs(x-nearest)<1e-9) memcpy(output,nearest==index ? a : b,FACE_SHAPES*sizeof(float));
        else if (time==end) memcpy(output,b,FACE_SHAPES*sizeof(float));
        else {
            const float fraction=(float)((time-start)/(end-start));
            for (unsigned i=0;i<FACE_SHAPES;i++) output[i]=a[i]+(b[i]-a[i])*fraction;
        }
    }
    if (!valid_weights(output)) return FACE_S11_INVALID_POSE;
    memcpy(pose,output,sizeof(output));
    return FACE_S11_OK;
}
