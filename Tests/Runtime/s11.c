/* Compile this host once as C99 and once as C++17, linked to identical C
   objects. The comparison inputs come from the four native GLB exports. */
#include "S11Player.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#define REQUIRE(test) do { if (!(test)) { \
    fprintf(stderr,"s11:%d failed %s\n",__LINE__,#test); exit(1); } } while (0)

typedef struct data_file { uint8_t *p; size_t n; } data_file;
static data_file read_file(const char *name) {
    FILE *f=fopen(name,"rb");
    REQUIRE(f && !fseek(f,0,SEEK_END));
    long length=ftell(f);
    REQUIRE(length>0 && !fseek(f,0,SEEK_SET));
    data_file data;
    data.n=(size_t)length;
    data.p=(uint8_t *)malloc(data.n);
    REQUIRE(data.p && fread(data.p,1,data.n,f)==data.n && !fclose(f));
    return data;
}

static float weight(data_file expected,unsigned mode,unsigned row,unsigned channel) {
    const uint8_t *p=expected.p+4*((mode*96+row)*FACE_SHAPES+channel);
    uint32_t bits=(uint32_t)p[0] | ((uint32_t)p[1]<<8) | ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24);
    float result;
    memcpy(&result,&bits,sizeof(result));
    REQUIRE(result>=0 && result<=1);
    return result;
}

static void reject_bad_inputs(const s11_player *player,data_file profile,data_file rig,
                              const char **names,data_file take) {
    face_s11_profile copy=player->profile;
    REQUIRE(face_s11_open(&copy,profile.p,profile.n-1,rig.p,rig.n,names,52)==FACE_S11_INVALID_PROFILE);
    REQUIRE(!copy.version && !copy.map.count);
    REQUIRE(face_s11_open(&copy,profile.p,profile.n,rig.p,rig.n-1,names,52)==FACE_S11_WRONG_RIG);
    rig.p[rig.n-1]^=1;
    REQUIRE(face_s11_open(&copy,profile.p,profile.n,rig.p,rig.n,names,52)==FACE_S11_WRONG_RIG);
    rig.p[rig.n-1]^=1;
    const char *saved=names[8];
    names[8]=names[9]; names[9]=saved;
    REQUIRE(face_s11_open(&copy,profile.p,profile.n,rig.p,rig.n,names,52)==FACE_S11_WRONG_TARGETS);
    names[9]=names[8]; names[8]=saved;
    profile.p[128]^=1;
    REQUIRE(face_s11_open(&copy,profile.p,profile.n,rig.p,rig.n,names,52)==FACE_S11_INVALID_PROFILE);
    profile.p[128]^=1;
    float zero[FACE_SHAPES]={0}, v[FACE_SHAPES]={0};
    REQUIRE(face_s11_fit_weights(&player->profile,3,v,52,v,52)==FACE_S11_OK);
    REQUIRE(!memcmp(zero,v,sizeof(v)));
    REQUIRE(face_s11_fit_weights(&copy,3,v,52,v,52)==FACE_S11_INVALID_PROFILE);
    copy=player->profile; copy.gap[1][0]=NAN;
    REQUIRE(face_s11_fit_weights(&copy,3,v,52,v,52)==FACE_S11_INVALID_PROFILE);
    copy=player->profile; copy.map.slot[5]=52;
    REQUIRE(face_s11_fit_weights(&copy,3,v,52,v,52)==FACE_S11_INVALID_PROFILE);
    v[26]=INFINITY;
    REQUIRE(face_s11_fit_weights(&player->profile,3,v,52,v,52)==FACE_S11_INVALID_POSE);
    REQUIRE(isinf(v[26]));
    v[26]=1; v[41]=0.8f; v[8]=1; v[20]=1;
    REQUIRE(face_s11_fit_weights(&player->profile,3,v,52,v,52)==FACE_S11_OK);
    REQUIRE(v[26]==0 && v[41]<0.05f && v[8]==1 && v[20]<1e-6f);
    s11_frame sentinel, frame;
    memset(&sentinel,0xa5,sizeof(sentinel));
    memcpy(&frame,&sentinel,sizeof(frame));
    REQUIRE(s11_player_sample(player,NAN,3,&frame)==FACE_S11_INVALID_ARGUMENT);
    REQUIRE(s11_player_sample(player,0,4,&frame)==FACE_S11_INVALID_OPTIONS);
    s11_player damaged=*player;
    REQUIRE(s11_player_track(&damaged,take.p,take.n-1)==FACE_S11_INVALID_TRACK);
    REQUIRE(s11_player_sample(&damaged,0,3,&frame)==FACE_S11_INVALID_TRACK);
    damaged=*player; damaged.clip.frames=1;
    REQUIRE(s11_player_sample(&damaged,0,3,&frame)==FACE_S11_INVALID_TRACK);
    uint8_t broken[2*FACE_FLOATS*4];
    damaged=*player; damaged.clip.frames=2; damaged.clip.duration_us=1;
    memcpy(broken,player->clip.samples,sizeof(broken));
    damaged.clip.samples=broken;
    REQUIRE(s11_player_sample(&damaged,0.000001,3,&frame)==FACE_S11_OK);
    memcpy(&frame,&sentinel,sizeof(frame));
    memset(broken+4*FACE_FLOATS,0xff,4);
    REQUIRE(s11_player_sample(&damaged,0.000001,3,&frame)==FACE_S11_INVALID_TRACK);
    REQUIRE(!memcmp(&frame,&sentinel,sizeof(frame)));
}

static void compare(const s11_player *player,data_file expected) {
    REQUIRE(player->clip.frames==96 && player->clip.duration_us==1580000 && expected.n==4*96*52*4);
    unsigned checked=0, late_count=0;
    float worst=0,worst_late=0;
    for (unsigned mode=0;mode<4;mode++) {
        for (unsigned i=0;i<96;i++) {
            const unsigned j=i<95 ? i+1 : i;
            const double start=fmin(1.58,i/60.0), end=fmin(1.58,j/60.0);
            for (unsigned step=0;step<(i<95 ? 4u : 1u);step++) {
                const float u=(float)step/4;
                const double time=start+(end-start)*u;
                s11_frame frame;
                REQUIRE(s11_player_sample(player,time,mode,&frame)==FACE_S11_OK);
                float original[FACE_FLOATS],late[FACE_SHAPES];
                REQUIRE(face_eval(&player->clip,time,original));
                REQUIRE(!memcmp(frame.head,original+52,12));
                REQUIRE(!memcmp(frame.gaze_left,original+55,12));
                REQUIRE(!memcmp(frame.gaze_right,original+58,12));
                REQUIRE(face_s11_fit_weights(&player->profile,mode,original,52,late,52)==FACE_S11_OK);
                float difference=0;
                for (unsigned k=0;k<52;k++) {
                    const float a=weight(expected,mode,i,k), b=weight(expected,mode,j,k);
                    const float error=fabsf(frame.weights[k]-(a+(b-a)*u));
                    REQUIRE(error<=1e-6f);
                    if (error>worst) worst=error;
                    const float after=fabsf(frame.weights[k]-late[k]);
                    if (after>difference) difference=after;
                }
                if (difference>1e-5f) ++late_count;
                if (difference>worst_late) worst_late=difference;
                ++checked;
            }
        }
    }
    REQUIRE(checked==1524 && worst_late>0.01f);
    printf("Matched %u samples including all 96 keys in each mode. Max weight error %.9g. "
           "Fitting after interpolation differed on %u samples, worst %.9g.\n",checked,worst,late_count,worst_late);
}

/* Process CPU time. Keep binding, decoding and live correction separate.
   Report the median of five batches and consume outputs to retain the work. */
static volatile double consumed;
static double timing(const s11_player *player,unsigned operation) {
    enum { STEPS=50000 };
    double batches[5], sum=0;
    float key[FACE_FLOATS], out[FACE_FLOATS];
    REQUIRE(face_eval(&player->clip,0.06,key));
    for (unsigned b=0;b<5;b++) {
        const clock_t start=clock();
        for (unsigned i=0;i<STEPS;i++) {
            const double time=(i%379)/240.0;
            if (operation==0) REQUIRE(face_eval(&player->clip,time,out));
            else if (operation==1) REQUIRE(face_s11_eval(&player->profile,3,&player->clip,time,out,61)==FACE_S11_OK);
            else REQUIRE(face_s11_fit_weights(&player->profile,3,key,52,out,52)==FACE_S11_OK);
            sum+=out[i%52];
        }
        const clock_t stop=clock();
        REQUIRE(start!=(clock_t)-1 && stop>=start);
        double ns=1e9*(double)(stop-start)/(STEPS*(double)CLOCKS_PER_SEC);
        unsigned i=b;
        while (i && batches[i-1]>ns) { batches[i]=batches[i-1]; --i; }
        batches[i]=ns;
    }
    consumed=sum;
    return batches[2];
}

int main(int argc,char **argv) {
    REQUIRE(argc==6);
    data_file rig=read_file(argv[1]), profile=read_file(argv[2]), take=read_file(argv[3]), expected=read_file(argv[5]);
    FILE *targets=fopen(argv[4],"r");
    char names[FACE_SHAPES][130];
    const char *mapped[FACE_SHAPES];
    REQUIRE(targets);
    for (unsigned i=0;i<FACE_SHAPES;i++) {
        REQUIRE(fgets(names[i],sizeof(names[i]),targets));
        names[i][strcspn(names[i],"\r\n")]=0;
        mapped[i]=names[i];
    }
    REQUIRE(fgetc(targets)==EOF && !fclose(targets));
    s11_player player;
    const clock_t start=clock();
    const face_s11_status status=s11_player_open(&player,profile.p,profile.n,rig.p,rig.n,mapped,52);
    const clock_t stop=clock();
    if (status!=FACE_S11_OK) { fprintf(stderr,"%s\n",face_s11_message(status)); return 1; }
    REQUIRE(s11_player_track(&player,take.p,take.n)==FACE_S11_OK);
    reject_bad_inputs(&player,profile,rig,mapped,take);
    free(rig.p); free(profile.p);
    compare(&player,expected);
    const double raw=timing(&player,0), fitted=timing(&player,1), live=timing(&player,2);
    printf("CPU bind %.3f ms, face_eval %.1f ns, fitted track %.1f ns, live key %.1f ns.\n",
           1000.0*(stop-start)/CLOCKS_PER_SEC,raw,fitted,live);
    free(expected.p); free(take.p);
    return 0;
}
