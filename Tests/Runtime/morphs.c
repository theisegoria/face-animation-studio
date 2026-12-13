/* Silent RigGrid host. Compile with Runtime/face.c and -IRuntime.
   The example's first 52 targets are reversed. Its final channel is a
   constant grid offset. Production hosts pass names read from their rig. */
#include "face.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

int main(int argc,char **argv) {
    if (argc!=2) { fprintf(stderr,"usage: morphs Line.facetrack\n"); return 2; }
    FILE *source=fopen(argv[1],"rb");
    if (!source || fseek(source,0,SEEK_END)) return 2;
    long length=ftell(source);
    if (length<FACE_HEADER || length>16000000) return 2;
    rewind(source);
    unsigned char *data=(unsigned char *)malloc((size_t)length);
    if (!data || fread(data,1,(size_t)length,source)!=(size_t)length) return 2;
    fclose(source);
    face_track track;
    if (!face_open(&track,data,(size_t)length)) return 3;
    const char *names[53];
    for (unsigned i=0;i<52;i++) names[51-i]=face_shape_name(i);
    names[52]="gridOffset";
    face_morph_map map;
    if (!face_bind_morphs(&map,names,53) || face_shape_name(52)) return 4;
    float pose[FACE_FLOATS]={0}, weights[53]={0};
    weights[52]=0.25f;
    for (unsigned i=0;i<track.frames;++i) {
        double t=fmin((double)i/60.0,(double)track.duration_us/1.e6);
        if (!face_eval(&track,t,pose) || !face_apply_morphs(&map,pose,weights,53)) return 5;
        for (unsigned k=0;k<52;++k) if (weights[51-k]!=pose[k]) return 6;
        if (weights[52]!=0.25f) return 7;
    }
    double duration=track.duration_us/1.e6,checksum=0;
    const unsigned count=500000;
    clock_t start=clock();
    for (unsigned i=0;i<count;++i) {
        double t=(i%1024)*duration/1024;
        if (!face_eval(&track,t,pose) || !face_apply_morphs(&map,pose,weights,53)) return 8;
        checksum+=weights[i%52];
    }
    double us=1.e6*(clock()-start)/(CLOCKS_PER_SEC*(double)count);
    float before[53];
    memcpy(before,weights,sizeof weights);
    if (face_apply_morphs(&map,pose,weights,52)) return 9;
    pose[51]=NAN;
    if (face_apply_morphs(&map,pose,weights,53) || memcmp(before,weights,sizeof weights)) return 10;
    names[52]=names[0];
    if (face_bind_morphs(&map,names,53) || map.count!=0) return 11;
    names[0]="unknown";
    if (face_bind_morphs(&map,names,52) || face_bind_morphs(&map,names,51)) return 12;
    printf("%u frames, 52 channels in reverse order, extra weight preserved. "
           "%u evaluations and maps, %.4f us CPU mean, checksum %.5f.\n",
           track.frames,count,us,checksum);
    free(data);
    return 0;
}
