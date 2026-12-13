#include "face.h"
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

/* Usage: benchmark Baked.facetrack. Load time is deliberately excluded. */
int main(int argc, char **argv) {
    if (argc != 2) return 2;
    FILE *fp = fopen(argv[1], "rb");
    if (!fp || fseek(fp, 0, SEEK_END)) return 2;
    long length = ftell(fp);
    if (length < FACE_HEADER || length > 16000000) return 2;
    rewind(fp);
    unsigned char *bytes = malloc((size_t)length);
    if (!bytes || fread(bytes, 1, (size_t)length, fp) != (size_t)length) return 2;
    fclose(fp);
    face_track track;
    if (!face_open(&track, bytes, (size_t)length)) return 2;
    float output[FACE_FLOATS];
    double checksum = 0, duration = track.duration_us / 1.e6;
    const int count = 1000000;
    clock_t start = clock();
    for (int i=0; i<count; ++i) {
        if (!face_eval(&track, (i % 1024) * (duration/1024.0), output)) return 1;
        checksum += output[i % FACE_FLOATS];
    }
    double us = (clock() - start) * 1.e6 / (CLOCKS_PER_SEC * (double)count);
    printf("%d evaluations, %.4f us per pose (CPU mean), checksum %.6f\n",count,us,checksum);
    free(bytes);
    return 0;
}
