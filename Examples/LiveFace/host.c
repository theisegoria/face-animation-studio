/* A local Studio Link consumer. Only the frame loop touches the active track. */
#define _POSIX_C_SOURCE 200809L
#if defined(__APPLE__)
#define _DARWIN_C_SOURCE
#endif
#include "face.h"
#include "studiolink.h"
#include <inttypes.h>
#include <time.h>

/* Maximum FTRK v3 payload accepted by face_open: ten minutes, 60 Hz, 256 spans.
   Two fixed buffers let a bad incoming track leave the playing track intact. */
enum { MAX_TRACK = FACE_HEADER + 12 + 256*16 + 36001*FACE_FLOATS*4 };
typedef struct {
    face_track track;
    uint64_t seq, first_frame;
    uint32_t version;
    unsigned char bytes[MAX_TRACK];
} slot;

static const char *prepare(sl_link *link, const sl_ticket *t, const char *id, slot *next) {
    if (strcmp(t->assetId,id)) return "unknown asset ID";
    if (strcmp(t->assetKind,"facetrack") || strcmp(t->tool,"face-animation") ||
        strcmp(t->authority,"presentation")) return "expected a presentation facetrack";
    if (t->bytes < FACE_HEADER || t->bytes > sizeof(next->bytes)) return "invalid track length";

    /* The library owns the descriptor until acknowledgement. Never reopen a path
       from a ticket. face_open borrows the copy in the inactive slot. */
    int fd=sl_asset_fd(link);
    if (fd<0 || !sl_bytes(fd,next->bytes,(size_t)t->bytes,0)) return "cannot copy track";
    uint32_t version=(uint32_t)next->bytes[4] | ((uint32_t)next->bytes[5]<<8);
    if (version!=t->formatVersion || version<1 || version>3) return "track version mismatch";
    if (!face_open(&next->track,next->bytes,(size_t)t->bytes)) return "invalid FTRK data";
    float first[FACE_FLOATS];
    if (!face_eval(&next->track,0,first)) return "invalid initial pose";
    next->seq=t->seq;
    next->version=version;
    return NULL;
}

/* Advance a monotonic deadline instead of adding a fixed sleep to the work.
   When file I/O overruns a frame, resume from now without a burst of swaps. */
static int boundary(struct timespec *deadline, uint64_t frame) {
    deadline->tv_nsec+=(frame%3==0 ? 16666666L : 16666667L);
    if (deadline->tv_nsec>=1000000000L) {
        deadline->tv_nsec-=1000000000L;
        deadline->tv_sec++;
    }
    for (;;) {
        struct timespec now;
        if (clock_gettime(CLOCK_MONOTONIC,&now)) return 0;
        if (now.tv_sec>deadline->tv_sec || (now.tv_sec==deadline->tv_sec && now.tv_nsec>=deadline->tv_nsec)) {
            *deadline=now;
            return 1;
        }
        struct timespec wait={deadline->tv_sec-now.tv_sec,deadline->tv_nsec-now.tv_nsec};
        if (wait.tv_nsec<0) { wait.tv_nsec+=1000000000L; wait.tv_sec--; }
        if (!nanosleep(&wait,NULL)) return 1;
        if (errno!=EINTR) return 0;
    }
}

static int play(sl_link *link, const char *id, slot *slots, uint64_t frames) {
    slot *active=NULL, *next=slots;
    struct timespec deadline;
    if (clock_gettime(CLOCK_MONOTONIC,&deadline)) return 0;
    for (uint64_t frame=0;frame<frames;frame++) {
        sl_ticket t;
        int state=sl_poll(link,&t);
        if (state<0 && state!=SL_REJECTED) {
            fprintf(stderr,"Cannot read the channel (sl_poll returned %d).\n",state);
            return 0;
        }
        const char *reason=state==SL_READY ? prepare(link,&t,id,next) : NULL;
        if (!boundary(&deadline,frame)) return 0;

        const char *event="idle";
        if (state==SL_READY) {
            if (!reason) {
                /* The only point where the current track and its clock change. */
                active=next;
                active->first_frame=frame;
                next=active==slots ? slots+1 : slots;
            }
            event=reason ? "rejected" : "applied";
            if (!sl_ack(link,t.seq,event,reason ? reason : "track activated at frame boundary")) {
                fprintf(stderr,"Cannot acknowledge ticket %" PRIu64 ".\n",t.seq);
                return 0;
            }
        } else if (state==SL_REJECTED) {
            /* The transport has already published the rejection. */
            event="rejected";
        }
        float pose[FACE_FLOATS]={0};
        uint64_t age=active ? frame-active->first_frame : 0;
        if (active && !face_eval(&active->track,(double)age/60.0,pose)) return 0;
        /* A game would feed pose to its face rig every frame. Log on updates
           and once each second so a long-lived receiver stays quiet. */
        if (state!=SL_IDLE || frame%60==0 || frame==frames-1) {
            printf("frame=%" PRIu64 " event=%s seq=%" PRIu64 " active=%" PRIu64
                   " age=%" PRIu64 " version=%u seed=%u jawOpen=%.6f smileLeft=%.6f\n",
                   frame,event,t.seq,active ? active->seq : 0,age,
                   active ? active->version : 0,active ? active->track.seed : 0,
                   (double)pose[24],(double)pose[43]);
            fflush(stdout);
        }
    }
    return 1;
}

int main(int argc,char **argv) {
    uint64_t frames=UINT64_MAX;
    if (argc!=3 && argc!=5) goto usage;
    if (!argv[2][0] || strlen(argv[2])>=SL_NAME) goto usage;
    for (const char *p=argv[2];*p;p++) if (!sl_word(*p)) goto usage;
    if (argc==5) {
        const char *n=argv[4];
        if (strcmp(argv[3],"--frames") || !sl_number(&n,&frames) || *n || !frames) goto usage;
    }
    sl_link *link=sl_open(argv[1],NULL);
    if (!link) { fprintf(stderr,"Cannot open a private Studio Link channel.\n"); return 1; }
    slot *slots=calloc(2,sizeof(slot));
    if (!slots) fprintf(stderr,"Cannot allocate two track buffers.\n");
    int ok=slots && play(link,argv[2],slots,frames);
    free(slots);
    sl_close(link);
    return ok ? 0 : 1;
usage:
    fprintf(stderr,"usage: live-face <channel-directory> <asset-id> [--frames N]\n");
    return 2;
}
