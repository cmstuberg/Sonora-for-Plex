#include "SAEngine.h"
#include "SADecoder.h"
#include "SADSP.h"
#include "SARing.h"

#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/time.h>

#include <AudioToolbox/AudioToolbox.h>
#include <AudioUnit/AudioUnit.h>
#include <CoreAudio/CoreAudio.h>

#include <libswresample/swresample.h>
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersrc.h>
#include <libavfilter/buffersink.h>
#include <libavutil/opt.h>
#include <libavutil/channel_layout.h>

#define CHUNK          4096          /* frames decoded per turn */
#define RING_SECONDS   4             /* how far decoding runs ahead of playback */
#define MAX_BOUNDS     64
#define PEAK_CEILING   0.8912509f    /* -1 dBFS: leveling never pushes peaks past this */

typedef struct qitem {
    char   *path;
    double  gain_db, peak;
    long    id;
    /* filled in when decoding starts */
    int     src_rate, bits;
    double  duration, applied_db;
    char    codec[32];
    sa_source src;                   /* has_src: a download still arriving */
    int     has_src;
    int     fade_in;
    double  fade_seconds;
} qitem;

typedef struct bound {               /* track `index` starts at ring frame `frame` */
    uint32_t frame;
    int      index;
    double   start;                  /* seconds into the track at that frame (seeks) */
    double   speed;                  /* playback speed from there (1: as recorded) */
} bound;

struct sa_engine {
    pthread_mutex_t lock;            /* queue, decode state, bounds (never the render thread) */
    pthread_cond_t  wake;
    pthread_t       thread;
    int             quit;
    unsigned        gen;             /* bumped on every restart; the decode thread checks it */

    qitem          *q;
    int             qn, qcap;

    /* decode state (decode thread, under lock) */
    int             dec_index;       /* queue index being decoded, -1 idle */
    double          dec_start;       /* seek offset for the first track */
    int             need_open;
    sa_decoder     *dec;
    sa_decoder     *busy;            /* decoder the thread is using outside the lock */
    unsigned        dec_gen;         /* gen the thread's current open/read belongs to */
    float           gain;
    volatile int    decode_done;     /* nothing left to decode */
    SwrContext     *swr;             /* rate conversion, kept across same-rate tracks */
    int             swr_in_rate;
    float          *dbuf, *rbuf;
    int             rbuf_cap;

    bound           bounds[MAX_BOUNDS];
    int             nbounds;

    int             leveling;
    double          preamp_db;

    /* crossfade (decode thread, under lock): the newest xf_frames are held back here */
    int             xf_frames;
    float          *hold, *tail;     /* held frames; a clean copy of a tail being faded */
    int             hold_len, hold_cap, tail_len, tail_cap;
    int             ovl_len, ovl_pos;/* mixing the next track into hold[0..ovl_len) */
    int             tail_ready;      /* a track ended with its tail held: the next may fade in */
    int             ovl_index;       /* the track faded into (-1 none) */

    sa_ring         ring;
    int             out_rate;
    int             offline;
    sa_state        state;
    volatile uint32_t underruns;
    volatile int    primed;          /* audio has flowed since the last (re)start */
    volatile float  volume;          /* 0..1, applied in the render callback */
    char            error[256];

    AUGraph         graph;
    AudioUnit       output;
    unsigned        device;          /* AudioDeviceID chosen, 0: the system's output */

    /* equalizer: designs made on the main thread, run in the render thread */
    sa_eq_design    eq[2];
    volatile int    eq_slot;         /* the design the render thread uses; -1: off */
    sa_eq_state     eq_state;        /* render thread only */
    float           eq_gains[SA_EQ_BANDS], eq_pre;
    int             eq_on;

    /* limiter (render thread), and whether it's on */
    sa_limiter      lim;
    volatile int    limit, lim_reset;

    /* speed: an atempo filter after the resampler, kept across tracks like it */
    double          speed;
    AVFilterGraph  *tgraph;
    AVFilterContext *tsrc, *tsink;
    AVFrame        *tin, *tout;
};

static int current_index(sa_engine *eng, double *pos);

/* ---- render thread ---------------------------------------------------- */

static OSStatus render_cb(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                          UInt32 bus, UInt32 frames, AudioBufferList *io)
{
    sa_engine *eng = ref;
    float *out = io->mBuffers[0].mData;
    uint32_t got = sa_ring_read(&eng->ring, out, frames);
    float vol = eng->volume;
    int slot = eng->eq_slot;
    if (got)
        eng->primed = 1;
    if (got && slot >= 0)
        sa_eq_run(&eng->eq[slot], &eng->eq_state, out, (int)got);
    if (eng->lim_reset) {
        sa_limiter_init(&eng->lim, eng->out_rate, PEAK_CEILING);
        eng->lim_reset = 0;
    }
    if (got && eng->limit)
        sa_limiter_run(&eng->lim, out, (int)got);
    if (vol < 0.999f) {
        /* volume curve: squared, so the slider feels even */
        sa_dsp_scale(out, (int)got * 2, vol * vol);
    }
    if (got < frames) {
        memset(out + 2 * got, 0, (frames - got) * 2 * sizeof(float));
        /* a dropout: audio was flowing and ran dry (not the wait for the first data) */
        if (!eng->decode_done && eng->primed)
            eng->underruns++;
    }
    return noErr;
}

/* ---- decode thread ---------------------------------------------------- */

static void set_error(sa_engine *eng, const char *msg)
{
    snprintf(eng->error, sizeof eng->error, "%s", msg);
}

/* Write all n frames, waiting for room. Called and returns with lock held.
 * Returns -1 if a restart happened meanwhile (drop everything). */
static int push(sa_engine *eng, const float *f, int n, unsigned gen)
{
    while (n > 0) {
        uint32_t w;
        if (eng->quit || eng->gen != gen)
            return -1;
        w = sa_ring_write(&eng->ring, f, (uint32_t)n);
        f += 2 * w;
        n -= (int)w;
        if (n > 0) {
            pthread_mutex_unlock(&eng->lock);
            usleep(eng->offline ? 200 : 5000);
            pthread_mutex_lock(&eng->lock);
        }
    }
    return 0;
}

static int grow(float **buf, int *cap, int frames)
{
    if (frames > *cap) {
        float *p = realloc(*buf, (size_t)frames * 2 * sizeof(float));
        if (!p)
            return -1;
        *buf = p;
        *cap = frames;
    }
    return 0;
}

/* Output of the decode path. With crossfade on, the newest xf_frames stay in `hold`
 * (a track's tail, ready to be faded under the next one) and only older frames go to
 * the ring; while a fade is under way the next track's first frames are mixed into the
 * held tail instead. Lock held. -1 if a restart happened. */
static int emit(sa_engine *eng, const float *f, int n, unsigned gen)
{
    if (!eng->xf_frames && !eng->hold_len)
        return push(eng, f, n, gen);
    while (n > 0 && eng->ovl_pos < eng->ovl_len) {        /* fading: mix into the tail */
        float *h = eng->hold + 2 * eng->ovl_pos;
        double x = (double)eng->ovl_pos / eng->ovl_len;
        float out = (float)cos(x * M_PI / 2), in = (float)sin(x * M_PI / 2);
        h[0] = h[0] * out + f[0] * in;
        h[1] = h[1] * out + f[1] * in;
        f += 2;
        n--;
        eng->ovl_pos++;
    }
    if (eng->ovl_pos >= eng->ovl_len)
        eng->ovl_len = eng->ovl_pos = 0;
    if (n > 0) {
        if (grow(&eng->hold, &eng->hold_cap, eng->hold_len + n) < 0)
            return push(eng, f, n, gen);
        memcpy(eng->hold + 2 * eng->hold_len, f, (size_t)n * 2 * sizeof(float));
        eng->hold_len += n;
    }
    if (!eng->ovl_len && eng->hold_len > eng->xf_frames) {  /* older than the tail: play it */
        int out = eng->hold_len - eng->xf_frames;
        unsigned g = eng->gen;
        if (push(eng, eng->hold, out, gen) < 0 || eng->gen != g)
            return -1;
        memmove(eng->hold, eng->hold + 2 * out, (size_t)eng->xf_frames * 2 * sizeof(float));
        eng->hold_len = eng->xf_frames;
    }
    return 0;
}

/* everything held goes to the ring (end of the queue) */
static void emit_flush(sa_engine *eng, unsigned gen)
{
    if (eng->hold_len)
        push(eng, eng->hold, eng->hold_len, gen);
    eng->hold_len = eng->ovl_len = eng->ovl_pos = 0;
    eng->tail_ready = 0;
}

static void reset_hold(sa_engine *eng)
{
    eng->hold_len = eng->ovl_len = eng->ovl_pos = 0;
    eng->tail_ready = 0;
    eng->tail_len = 0;
    eng->ovl_index = -1;
}

static int ensure_rbuf(sa_engine *eng, int frames)
{
    if (frames > eng->rbuf_cap) {
        float *p = realloc(eng->rbuf, (size_t)frames * 2 * sizeof(float));
        if (!p)
            return -1;
        eng->rbuf = p;
        eng->rbuf_cap = frames;
    }
    return 0;
}

/* ---- speed: atempo (pitch kept) ---- */

static void tempo_free(sa_engine *eng)
{
    avfilter_graph_free(&eng->tgraph);
    eng->tsrc = eng->tsink = NULL;
}

static int tempo_setup(sa_engine *eng)
{
    char args[160];
    AVFilterContext *t = NULL;
    const enum AVSampleFormat fmts[] = { AV_SAMPLE_FMT_FLT, AV_SAMPLE_FMT_NONE };
    tempo_free(eng);
    if (!(eng->tgraph = avfilter_graph_alloc()))
        return -1;
    snprintf(args, sizeof args, "sample_rate=%d:sample_fmt=flt:channel_layout=stereo:time_base=1/%d",
             eng->out_rate, eng->out_rate);
    if (avfilter_graph_create_filter(&eng->tsrc, avfilter_get_by_name("abuffer"), "in", args, NULL, eng->tgraph) < 0)
        goto fail;
    if (avfilter_graph_create_filter(&eng->tsink, avfilter_get_by_name("abuffersink"), "out", NULL, NULL, eng->tgraph) < 0)
        goto fail;
    av_opt_set_int_list(eng->tsink, "sample_fmts", fmts, AV_SAMPLE_FMT_NONE, AV_OPT_SEARCH_CHILDREN);
    snprintf(args, sizeof args, "tempo=%.4f", eng->speed);
    if (avfilter_graph_create_filter(&t, avfilter_get_by_name("atempo"), "tempo", args, NULL, eng->tgraph) < 0 ||
        avfilter_link(eng->tsrc, 0, t, 0) < 0 || avfilter_link(t, 0, eng->tsink, 0) < 0 ||
        avfilter_graph_config(eng->tgraph, NULL) < 0)
        goto fail;
    if (!eng->tin)
        eng->tin = av_frame_alloc();
    if (!eng->tout)
        eng->tout = av_frame_alloc();
    return eng->tin && eng->tout ? 0 : -1;
fail:
    tempo_free(eng);
    return -1;
}

/* n frames (f NULL: the end, flush) through the tempo filter, on to emit */
static int tempo_emit(sa_engine *eng, const float *f, int n, unsigned gen)
{
    int r;
    if (eng->speed > 0.999 && eng->speed < 1.001 && !eng->tgraph)
        return f ? emit(eng, f, n, gen) : 0;
    if (!eng->tgraph) {
        if (!f)
            return 0;
        if (tempo_setup(eng) < 0) {
            eng->speed = 1;                        /* no filter: as recorded */
            return emit(eng, f, n, gen);
        }
    }
    if (f) {
        AVChannelLayout st = (AVChannelLayout)AV_CHANNEL_LAYOUT_STEREO;
        av_frame_unref(eng->tin);
        eng->tin->nb_samples = n;
        eng->tin->format = AV_SAMPLE_FMT_FLT;
        eng->tin->sample_rate = eng->out_rate;
        av_channel_layout_copy(&eng->tin->ch_layout, &st);
        if (av_frame_get_buffer(eng->tin, 0) < 0)
            return -1;
        memcpy(eng->tin->data[0], f, (size_t)n * 2 * sizeof(float));
        r = av_buffersrc_add_frame(eng->tsrc, eng->tin);
    } else
        r = av_buffersrc_add_frame(eng->tsrc, NULL);   /* the end: let it go */
    if (r < 0)
        return -1;
    for (;;) {
        r = av_buffersink_get_frame(eng->tsink, eng->tout);
        if (r < 0)
            break;
        r = emit(eng, (const float *)eng->tout->data[0], eng->tout->nb_samples, gen);
        av_frame_unref(eng->tout);
        if (r < 0)
            return -1;
    }
    if (!f)
        tempo_free(eng);                           /* flushed: a new one next time */
    return 0;
}

/* Drain the resampler's tail into the ring and drop it. */
static int flush_swr(sa_engine *eng, unsigned gen)
{
    int got;
    if (!eng->swr)
        return 0;
    if (ensure_rbuf(eng, 4096) == 0) {
        uint8_t *o = (uint8_t *)eng->rbuf;
        while ((got = swr_convert(eng->swr, &o, 4096, NULL, 0)) > 0)
            if (tempo_emit(eng, eng->rbuf, got, gen) < 0)
                break;
    }
    swr_free(&eng->swr);
    eng->swr_in_rate = 0;
    return 0;
}

static int setup_swr(sa_engine *eng, int in_rate, unsigned gen)
{
    AVChannelLayout st = (AVChannelLayout)AV_CHANNEL_LAYOUT_STEREO;
    if (in_rate == eng->out_rate) {
        flush_swr(eng, gen);
        return 0;
    }
    if (eng->swr && eng->swr_in_rate == in_rate)
        return 0;                                /* same rate: keep its history: gapless */
    flush_swr(eng, gen);
    if (swr_alloc_set_opts2(&eng->swr, &st, AV_SAMPLE_FMT_FLT, eng->out_rate,
                            &st, AV_SAMPLE_FMT_FLT, in_rate, 0, NULL) < 0 || swr_init(eng->swr) < 0) {
        swr_free(&eng->swr);
        return -1;
    }
    eng->swr_in_rate = in_rate;
    return 0;
}

static void add_bound(sa_engine *eng, int index, double start)
{
    uint32_t at = eng->ring.w;
    if (eng->ovl_len && eng->ovl_index == index)
        ;                                        /* fading in: it starts where the tail does */
    else {
        at += (uint32_t)eng->hold_len;           /* after what's held back */
        if (eng->swr)                            /* frames still inside the resampler */
            at += (uint32_t)swr_get_delay(eng->swr, eng->out_rate);
    }
    if (eng->nbounds == MAX_BOUNDS) {
        memmove(eng->bounds, eng->bounds + 1, (MAX_BOUNDS - 1) * sizeof(bound));
        eng->nbounds--;
    }
    eng->bounds[eng->nbounds].frame = at;
    eng->bounds[eng->nbounds].index = index;
    eng->bounds[eng->nbounds].start = start;
    eng->bounds[eng->nbounds].speed = eng->tgraph || eng->speed < 0.999 || eng->speed > 1.001 ? eng->speed : 1;
    eng->nbounds++;
}

static float track_gain(sa_engine *eng, qitem *it)
{
    double db = 0;
    float g;
    /* the preamp only with the server's analysis: without a known peak a boost could clip */
    if (eng->leveling && it->gain_db > SA_NO_GAIN / 2)
        db = it->gain_db + eng->preamp_db;
    if (db > 0 && it->peak <= 0)
        db = 0;
    g = (float)pow(10.0, db / 20.0);
    {   /* with the limiter on, peaks may go up to 6 dB over: it catches them */
        float cap = eng->limit ? PEAK_CEILING * 2.0f : PEAK_CEILING;
        if (it->peak > 0 && g * it->peak > cap)
            g = cap / (float)it->peak;
    }
    it->applied_db = 20.0 * log10(g);
    return g;
}

static int should_abort(void *ctx)
{
    sa_engine *eng = ctx;
    return eng->quit || eng->gen != eng->dec_gen;
}

static void free_item(qitem *it)
{
    if (it->has_src && it->src.release)
        it->src.release(it->src.ctx);
    free(it->path);
    memset(it, 0, sizeof *it);
}

/* Nothing more to decode: drain the resampler and say so. Lock held. */
static void finish_decoding(sa_engine *eng, unsigned gen)
{
    flush_swr(eng, gen);
    tempo_emit(eng, NULL, 0, gen);
    emit_flush(eng, gen);
    eng->dec_index = -1;
    eng->decode_done = 1;
}

/* Open queue[dec_index]. Called with the lock held; drops it while opening (a download
 * may still be arriving). */
static void open_next(sa_engine *eng, unsigned gen)
{
    char err[200], path[1024];
    sa_source src;
    int has_src, idx = eng->dec_index;
    double start = eng->dec_start;
    sa_decoder *d;

    if (idx < 0 || idx >= eng->qn) {
        finish_decoding(eng, gen);
        return;
    }
    snprintf(path, sizeof path, "%s", eng->q[idx].path);
    src = eng->q[idx].src;
    has_src = eng->q[idx].has_src;
    if (has_src && src.retain)
        src.retain(src.ctx);                    /* survives a truncate while we open */

    eng->dec_gen = gen;
    pthread_mutex_unlock(&eng->lock);
    d = sa_decoder_open_ex(path, has_src ? &src : NULL, should_abort, eng, err, sizeof err);
    if (d && start > 0 && sa_decoder_seek(d, start) != 0)
        start = 0;
    pthread_mutex_lock(&eng->lock);
    if (has_src && src.release)
        src.release(src.ctx);

    if (eng->gen != gen || eng->quit) {          /* restarted meanwhile: drop it */
        sa_decoder_close(d);
        return;
    }
    eng->dec_start = 0;
    if (!d) {
        char msg[1300];
        snprintf(msg, sizeof msg, "%s: %s", path, err);
        set_error(eng, msg);
        eng->dec_index++;
        eng->need_open = 1;                      /* skip it, try the next */
        return;
    }
    {
        qitem *it = &eng->q[idx];
        const sa_decoder_info *inf = sa_decoder_get_info(d);
        it->src_rate = inf->rate;
        it->bits = inf->bits;
        it->duration = inf->duration;
        snprintf(it->codec, sizeof it->codec, "%s", inf->codec);
        if (setup_swr(eng, inf->rate, gen) < 0) {
            set_error(eng, "resampler setup failed");
            sa_decoder_close(d);
            eng->dec_index++;
            eng->need_open = 1;
            return;
        }
        eng->dec = d;
        eng->gain = track_gain(eng, it);
        if (eng->tail_ready && it->fade_in && eng->hold_len >= eng->out_rate / 4 && start == 0) {
            int want = it->fade_seconds > 0 ? (int)(it->fade_seconds * eng->out_rate) : eng->hold_len;
            if (want < eng->hold_len) {          /* a shorter fade: play the start of the tail as it is */
                int out = eng->hold_len - want;
                if (push(eng, eng->hold, out, gen) < 0)
                    return;                      /* restarted meanwhile: the restart closed it */
                memmove(eng->hold, eng->hold + 2 * out, (size_t)want * 2 * sizeof(float));
                eng->hold_len = want;
            }
            eng->ovl_len = eng->hold_len;        /* mix its start into the held tail */
            eng->ovl_pos = 0;
            eng->ovl_index = idx;
        }
        eng->tail_ready = 0;
        add_bound(eng, idx, start);
    }
}

static void *decode_main(void *arg)
{
    sa_engine *eng = arg;

    pthread_mutex_lock(&eng->lock);
    while (!eng->quit) {
        unsigned gen = eng->gen;
        sa_decoder *d;
        int n;

        if (eng->need_open) {
            eng->need_open = 0;
            open_next(eng, gen);
            continue;
        }
        if (!eng->dec) {
            pthread_cond_wait(&eng->wake, &eng->lock);
            continue;
        }
        if (sa_ring_space(&eng->ring) < CHUNK) {
            pthread_mutex_unlock(&eng->lock);
            usleep(eng->offline ? 200 : 10000);
            pthread_mutex_lock(&eng->lock);
            continue;
        }

        /* decode outside the lock: a download may make the decoder wait */
        d = eng->busy = eng->dec;
        eng->dec_gen = gen;
        pthread_mutex_unlock(&eng->lock);
        n = sa_decoder_read(d, eng->dbuf, CHUNK);
        pthread_mutex_lock(&eng->lock);
        eng->busy = NULL;
        if (eng->gen != gen) {                   /* restarted or truncated: it's ours to close */
            if (eng->dec != d)
                sa_decoder_close(d);
            continue;
        }
        if (n > 0) {
            sa_dsp_scale(eng->dbuf, 2 * n, eng->gain);
            if (eng->swr) {
                int cap = swr_get_out_samples(eng->swr, n), got;
                uint8_t *o;
                const uint8_t *in = (const uint8_t *)eng->dbuf;
                if (ensure_rbuf(eng, cap) < 0) {
                    set_error(eng, "out of memory");
                    continue;
                }
                o = (uint8_t *)eng->rbuf;
                got = swr_convert(eng->swr, &o, cap, &in, n);
                if (got > 0)
                    tempo_emit(eng, eng->rbuf, got, gen);
            } else {
                tempo_emit(eng, eng->dbuf, n, gen);
            }
            continue;
        }
        if (n < 0) {
            char msg[1300];
            snprintf(msg, sizeof msg, "%s: decode error", eng->q[eng->dec_index].path);
            set_error(eng, msg);
        }
        /* end of this file: straight on to the next one */
        sa_decoder_close(eng->dec);
        eng->dec = NULL;
        if (eng->xf_frames && eng->dec_index + 1 < eng->qn && eng->q[eng->dec_index + 1].fade_in) {
            flush_swr(eng, gen);                 /* the whole tail into hold, then keep a copy */
            if (eng->ovl_len)                    /* a short track still fading in: finish it */
                eng->ovl_len = eng->ovl_pos = 0;
            if (grow(&eng->tail, &eng->tail_cap, eng->hold_len) == 0) {
                memcpy(eng->tail, eng->hold, (size_t)eng->hold_len * 2 * sizeof(float));
                eng->tail_len = eng->hold_len;
            }
            eng->tail_ready = 1;
        }
        eng->dec_index++;
        if (eng->dec_index < eng->qn)
            eng->need_open = 1;
        else
            finish_decoding(eng, gen);
    }
    pthread_mutex_unlock(&eng->lock);
    return NULL;
}

/* ---- Core Audio --------------------------------------------------------- */

static int device_rate(void)
{
    AudioDeviceID dev = 0;
    Float64 rate = 0;
    UInt32 sz = sizeof dev;
    if (AudioHardwareGetProperty(kAudioHardwarePropertyDefaultOutputDevice, &sz, &dev) || !dev)
        return 44100;
    sz = sizeof rate;
    if (AudioDeviceGetProperty(dev, 0, false, kAudioDevicePropertyNominalSampleRate, &sz, &rate) || rate < 8000)
        return 44100;
    return (int)(rate + 0.5);
}

static int setup_output(sa_engine *eng, char *err, int errlen)
{
    ComponentDescription cd = { kAudioUnitType_Output,
                                eng->device ? kAudioUnitSubType_HALOutput : kAudioUnitSubType_DefaultOutput,
                                kAudioUnitManufacturer_Apple, 0, 0 };
    AudioStreamBasicDescription fmt;
    AURenderCallbackStruct cb;
    AUNode node;
    OSStatus s;

    if ((s = NewAUGraph(&eng->graph)) ||
        (s = AUGraphNewNode(eng->graph, &cd, 0, NULL, &node)) ||
        (s = AUGraphOpen(eng->graph)) ||
        (s = AUGraphGetNodeInfo(eng->graph, node, NULL, NULL, NULL, &eng->output)))
        goto fail;
    if (eng->device) {
        AudioDeviceID dev = eng->device;
        if ((s = AudioUnitSetProperty(eng->output, kAudioOutputUnitProperty_CurrentDevice,
                                      kAudioUnitScope_Global, 0, &dev, sizeof dev)))
            goto fail;
    }

    memset(&fmt, 0, sizeof fmt);
    fmt.mSampleRate = eng->out_rate;
    fmt.mFormatID = kAudioFormatLinearPCM;
    fmt.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
#if defined(__BIG_ENDIAN__)
                     | kAudioFormatFlagIsBigEndian
#endif
                     ;
    fmt.mChannelsPerFrame = 2;
    fmt.mBitsPerChannel = 32;
    fmt.mFramesPerPacket = 1;
    fmt.mBytesPerFrame = fmt.mBytesPerPacket = 8;
    if ((s = AudioUnitSetProperty(eng->output, kAudioUnitProperty_StreamFormat,
                                  kAudioUnitScope_Input, 0, &fmt, sizeof fmt)))
        goto fail;
    cb.inputProc = render_cb;
    cb.inputProcRefCon = eng;
    if ((s = AudioUnitSetProperty(eng->output, kAudioUnitProperty_SetRenderCallback,
                                  kAudioUnitScope_Input, 0, &cb, sizeof cb)))
        goto fail;
    if ((s = AUGraphInitialize(eng->graph)))
        goto fail;
    return 0;

fail:
    if (err)
        snprintf(err, errlen, "Core Audio setup failed (%d)", (int)s);
    return -1;
}

static void output_start(sa_engine *eng)
{
    if (!eng->offline)
        AUGraphStart(eng->graph);
}

static void output_stop(sa_engine *eng)
{
    if (!eng->offline)
        AUGraphStop(eng->graph);
}

/* ---- public API ------------------------------------------------------- */

sa_engine *sa_engine_create(int out_rate, int offline, char *err, int errlen)
{
    sa_engine *eng = calloc(1, sizeof *eng);
    if (!eng)
        return NULL;
    pthread_mutex_init(&eng->lock, NULL);
    pthread_cond_init(&eng->wake, NULL);
    eng->offline = offline;
    eng->out_rate = out_rate > 0 ? out_rate : (offline ? 44100 : device_rate());
    eng->dec_index = -1;
    eng->decode_done = 1;
    eng->leveling = 1;
    eng->volume = 1.0f;
    eng->ovl_index = -1;
    eng->eq_slot = -1;
    eng->speed = 1;
    sa_limiter_init(&eng->lim, eng->out_rate > 0 ? eng->out_rate : 44100, PEAK_CEILING);
    eng->dbuf = malloc(CHUNK * 2 * sizeof(float));
    if (!eng->dbuf || sa_ring_init(&eng->ring, (uint32_t)eng->out_rate * RING_SECONDS) < 0) {
        if (err)
            snprintf(err, errlen, "out of memory");
        sa_engine_destroy(eng);
        return NULL;
    }
    if (!offline && setup_output(eng, err, errlen) < 0) {
        sa_engine_destroy(eng);
        return NULL;
    }
    if (pthread_create(&eng->thread, NULL, decode_main, eng)) {
        if (err)
            snprintf(err, errlen, "no decode thread");
        eng->thread = 0;
        sa_engine_destroy(eng);
        return NULL;
    }
    return eng;
}

void sa_engine_destroy(sa_engine *eng)
{
    int i;
    if (!eng)
        return;
    if (eng->graph) {
        AUGraphStop(eng->graph);
        AUGraphUninitialize(eng->graph);
        DisposeAUGraph(eng->graph);
    }
    if (eng->thread) {
        pthread_mutex_lock(&eng->lock);
        eng->quit = 1;
        pthread_cond_signal(&eng->wake);
        pthread_mutex_unlock(&eng->lock);
        pthread_join(eng->thread, NULL);
    }
    sa_decoder_close(eng->dec);
    tempo_free(eng);
    av_frame_free(&eng->tin);
    av_frame_free(&eng->tout);
    swr_free(&eng->swr);
    for (i = 0; i < eng->qn; i++)
        free_item(&eng->q[i]);
    free(eng->q);
    free(eng->dbuf);
    free(eng->rbuf);
    free(eng->hold);
    free(eng->tail);
    sa_ring_free(&eng->ring);
    pthread_cond_destroy(&eng->wake);
    pthread_mutex_destroy(&eng->lock);
    free(eng);
}

int sa_engine_append(sa_engine *eng, const sa_track *t)
{
    qitem *it;
    pthread_mutex_lock(&eng->lock);
    if (eng->qn == eng->qcap) {
        int cap = eng->qcap ? eng->qcap * 2 : 64;
        qitem *q = realloc(eng->q, cap * sizeof *q);
        if (!q) {
            pthread_mutex_unlock(&eng->lock);
            return -1;
        }
        eng->q = q;
        eng->qcap = cap;
    }
    it = &eng->q[eng->qn];
    memset(it, 0, sizeof *it);
    it->path = strdup(t->path);
    it->gain_db = t->gain_db;
    it->peak = t->peak;
    it->id = t->id;
    it->fade_in = t->fade_in;
    it->fade_seconds = t->fade_seconds;
    if (t->source) {
        it->src = *t->source;
        it->has_src = 1;
        if (it->src.retain)
            it->src.retain(it->src.ctx);
    }
    eng->qn++;
    /* decoding had reached the end of the queue: carry on into the new track */
    if (eng->decode_done && eng->dec_index == -1 &&
        (eng->state == SA_PLAYING || eng->state == SA_PAUSED)) {
        eng->dec_index = eng->qn - 1;
        eng->decode_done = 0;
        eng->need_open = 1;
        pthread_cond_signal(&eng->wake);
    }
    pthread_mutex_unlock(&eng->lock);
    return 0;
}

int sa_engine_count(sa_engine *eng)
{
    int n;
    pthread_mutex_lock(&eng->lock);
    n = eng->qn;
    pthread_mutex_unlock(&eng->lock);
    return n;
}

/* Stop output and decoding and empty the ring. Lock held on return. */
static void halt_locked(sa_engine *eng)
{
    output_stop(eng);
    pthread_mutex_lock(&eng->lock);
    eng->gen++;
    if (eng->dec) {
        if (eng->dec != eng->busy)               /* the thread closes a busy one itself */
            sa_decoder_close(eng->dec);
        eng->dec = NULL;
    }
    swr_free(&eng->swr);
    eng->swr_in_rate = 0;
    tempo_free(eng);                             /* the next start makes one at the speed then */
    sa_ring_reset(&eng->ring);
    reset_hold(eng);
    eng->primed = 0;
    eng->nbounds = 0;
    eng->dec_index = -1;
    eng->decode_done = 1;
    eng->need_open = 0;
}

void sa_engine_clear(sa_engine *eng)
{
    int i;
    halt_locked(eng);
    for (i = 0; i < eng->qn; i++)
        free_item(&eng->q[i]);
    eng->qn = 0;
    eng->state = SA_STOPPED;
    pthread_mutex_unlock(&eng->lock);
}

void sa_engine_truncate(sa_engine *eng, int keep_last)
{
    int i, cur, cut = -1;

    pthread_mutex_lock(&eng->lock);
    cur = current_index(eng, NULL);
    if (keep_last < cur)
        keep_last = cur;
    if (keep_last >= eng->qn - 1) {
        pthread_mutex_unlock(&eng->lock);
        return;
    }
    /* audio already decoded for dropped tracks: take it back out of the ring */
    for (i = 0; i < eng->nbounds; i++)
        if (eng->bounds[i].index > keep_last) {
            cut = i;
            break;
        }
    if (cut >= 0) {
        uint32_t at = eng->bounds[cut].frame;
        if ((int32_t)(at - eng->ring.r) > 0 && (int32_t)(eng->ring.w - at) > 0) {
            eng->ring.w = at;                    /* the reader is still before it */
            eng->hold_len = 0;                   /* all of the held audio came after */
        } else if ((int32_t)(at - eng->ring.w) >= 0 && (int)(at - eng->ring.w) < eng->hold_len)
            eng->hold_len = (int)(at - eng->ring.w);   /* it starts inside what's held */
        if (eng->ovl_index > keep_last && eng->tail_len &&
            grow(&eng->hold, &eng->hold_cap, eng->tail_len) == 0) {
            /* it was fading in over the last track's tail: put the clean tail back, so
             * whatever comes next can fade in over it instead */
            memcpy(eng->hold, eng->tail, (size_t)eng->tail_len * 2 * sizeof(float));
            eng->hold_len = eng->tail_len;
            eng->tail_ready = 1;
        }
        eng->ovl_len = eng->ovl_pos = 0;
        eng->ovl_index = -1;
        eng->nbounds = cut;
    }
    /* the decoder was already on a dropped track (or done): stop it */
    if (eng->dec_index > keep_last || eng->decode_done || eng->need_open) {
        eng->gen++;
        if (eng->dec && eng->dec != eng->busy)
            sa_decoder_close(eng->dec);
        eng->dec = NULL;
        swr_free(&eng->swr);                     /* its tail belonged to dropped audio */
        eng->swr_in_rate = 0;
        eng->need_open = 0;
        eng->dec_index = -1;
        eng->decode_done = 1;                    /* append picks up from here */
    }
    for (i = keep_last + 1; i < eng->qn; i++)
        free_item(&eng->q[i]);
    eng->qn = keep_last + 1;
    pthread_mutex_unlock(&eng->lock);
}

int sa_engine_play_index(sa_engine *eng, int index, double seconds)
{
    halt_locked(eng);
    if (index < 0 || index >= eng->qn) {
        eng->state = SA_STOPPED;
        pthread_mutex_unlock(&eng->lock);
        return -1;
    }
    eng->error[0] = 0;
    eng->underruns = 0;
    eng->dec_index = index;
    eng->dec_start = seconds > 0 ? seconds : 0;
    eng->decode_done = 0;
    eng->need_open = 1;
    eng->state = SA_PLAYING;
    pthread_cond_signal(&eng->wake);
    pthread_mutex_unlock(&eng->lock);

    /* give the decoder a head start so the first buffer isn't empty */
    if (!eng->offline) {
        int i;
        for (i = 0; i < 200 && sa_ring_avail(&eng->ring) < (uint32_t)eng->out_rate / 4 && !eng->decode_done; i++)
            usleep(5000);
    }
    output_start(eng);
    return 0;
}

void sa_engine_pause(sa_engine *eng)
{
    if (eng->state != SA_PLAYING)
        return;
    output_stop(eng);
    eng->state = SA_PAUSED;
}

void sa_engine_resume(sa_engine *eng)
{
    if (eng->state != SA_PAUSED)
        return;
    eng->state = SA_PLAYING;
    output_start(eng);
}

void sa_engine_stop(sa_engine *eng)
{
    halt_locked(eng);
    eng->state = SA_STOPPED;
    pthread_mutex_unlock(&eng->lock);
}

static int current_index(sa_engine *eng, double *pos)
{
    uint32_t played = eng->ring.r;
    int i, idx = -1;
    for (i = 0; i < eng->nbounds; i++) {
        if ((int32_t)(played - eng->bounds[i].frame) >= 0) {
            idx = i;
        } else {
            break;
        }
    }
    if (idx < 0)
        return eng->nbounds ? eng->bounds[0].index : -1;
    if (pos)
        *pos = eng->bounds[idx].start +
               (double)(uint32_t)(played - eng->bounds[idx].frame) / eng->out_rate * eng->bounds[idx].speed;
    return eng->bounds[idx].index;
}

int sa_engine_next(sa_engine *eng)
{
    int idx;
    pthread_mutex_lock(&eng->lock);
    idx = current_index(eng, NULL);
    pthread_mutex_unlock(&eng->lock);
    return sa_engine_play_index(eng, idx + 1, 0);
}

int sa_engine_previous(sa_engine *eng)
{
    int idx;
    double pos = 0;
    pthread_mutex_lock(&eng->lock);
    idx = current_index(eng, &pos);
    pthread_mutex_unlock(&eng->lock);
    /* like every player: past 3 s, back to the start of this track */
    return sa_engine_play_index(eng, pos > 3.0 || idx <= 0 ? (idx < 0 ? 0 : idx) : idx - 1, 0);
}

int sa_engine_seek(sa_engine *eng, double seconds)
{
    int idx;
    sa_state was = eng->state;
    pthread_mutex_lock(&eng->lock);
    idx = current_index(eng, NULL);
    pthread_mutex_unlock(&eng->lock);
    if (idx < 0)
        return -1;
    if (sa_engine_play_index(eng, idx, seconds) < 0)
        return -1;
    if (was == SA_PAUSED)
        sa_engine_pause(eng);
    return 0;
}

void sa_engine_set_leveling(sa_engine *eng, int on, double preamp_db)
{
    pthread_mutex_lock(&eng->lock);
    eng->leveling = on;
    eng->preamp_db = preamp_db;
    pthread_mutex_unlock(&eng->lock);
}

void sa_engine_set_crossfade(sa_engine *eng, double seconds)
{
    pthread_mutex_lock(&eng->lock);
    if (seconds > 12)
        seconds = 12;
    eng->xf_frames = seconds > 0 ? (int)(seconds * eng->out_rate) : 0;
    pthread_mutex_unlock(&eng->lock);
}

void sa_engine_set_eq(sa_engine *eng, int on, const float *gains_db, float preamp_db)
{
    int next;
    if (!on || !gains_db) {
        eng->eq_slot = -1;
        eng->eq_on = 0;
        return;
    }
    memcpy(eng->eq_gains, gains_db, sizeof eng->eq_gains);
    eng->eq_pre = preamp_db;
    eng->eq_on = 1;
    /* write the slot the render thread isn't reading, then switch to it. With the
     * limiter on, no headroom: boosts are as loud as they're set and it catches peaks */
    next = eng->eq_slot == 0 ? 1 : 0;
    {
        float top = 0;
        int i;
        for (i = 0; i < SA_EQ_BANDS; i++)
            if (gains_db[i] > top)
                top = gains_db[i];
        sa_eq_make(&eng->eq[next], eng->out_rate, gains_db, preamp_db + (eng->limit ? top : 0));
    }
    eng->eq_slot = next;
}

void sa_engine_set_limiter(sa_engine *eng, int on)
{
    if (on == eng->limit)
        return;
    eng->lim_reset = 1;
    eng->limit = on;
    if (eng->eq_on && eng->eq_slot >= 0)
        sa_engine_set_eq(eng, 1, eng->eq_gains, eng->eq_pre);
}

void sa_engine_set_speed(sa_engine *eng, double speed)
{
    if (speed < 0.5)
        speed = 0.5;
    if (speed > 2.0)
        speed = 2.0;
    pthread_mutex_lock(&eng->lock);
    eng->speed = speed;                          /* from the next (re)start: seek to hear it now */
    pthread_mutex_unlock(&eng->lock);
}

int sa_engine_set_output_device(sa_engine *eng, unsigned device, char *err, int errlen)
{
    int playing;
    if (eng->offline || device == eng->device)
        return 0;
    playing = eng->state == SA_PLAYING;
    if (eng->graph) {
        AUGraphStop(eng->graph);
        AUGraphUninitialize(eng->graph);
        DisposeAUGraph(eng->graph);
        eng->graph = NULL;
    }
    eng->device = device;
    if (setup_output(eng, err, errlen) < 0) {
        /* that device won't open: back to the system's output */
        eng->device = 0;
        if (eng->graph) {
            DisposeAUGraph(eng->graph);
            eng->graph = NULL;
        }
        if (setup_output(eng, NULL, 0) < 0)
            return -1;
        if (playing)
            output_start(eng);
        return -1;
    }
    if (playing)
        output_start(eng);
    return 0;
}

void sa_engine_set_volume(sa_engine *eng, float v)
{
    eng->volume = v < 0 ? 0 : (v > 1 ? 1 : v);
}

void sa_engine_get_status(sa_engine *eng, sa_status *st)
{
    double pos = 0;
    int idx;
    memset(st, 0, sizeof *st);
    pthread_mutex_lock(&eng->lock);
    idx = current_index(eng, &pos);
    st->state = eng->state;
    if (st->state == SA_PLAYING && eng->decode_done && sa_ring_avail(&eng->ring) == 0 && eng->dec_index == -1)
        st->state = eng->state = SA_ENDED;
    st->index = idx;
    st->position = pos;
    if (idx >= 0 && idx < eng->qn) {
        qitem *it = &eng->q[idx];
        st->track_id = it->id;
        st->duration = it->duration;
        st->src_rate = it->src_rate;
        st->bits = it->bits;
        st->applied_gain_db = it->applied_db;
        snprintf(st->codec, sizeof st->codec, "%s", it->codec);
    }
    st->underruns = eng->underruns;
    st->out_rate = eng->out_rate;
    snprintf(st->error, sizeof st->error, "%s", eng->error);
    pthread_mutex_unlock(&eng->lock);
}

int sa_engine_render(sa_engine *eng, float *out, int n)
{
    int done = 0;
    while (done < n) {
        uint32_t got = sa_ring_read(&eng->ring, out + 2 * done, (uint32_t)(n - done));
        int slot = eng->eq_slot;
        if (got && slot >= 0)
            sa_eq_run(&eng->eq[slot], &eng->eq_state, out + 2 * done, (int)got);
        if (eng->lim_reset) {
            sa_limiter_init(&eng->lim, eng->out_rate, PEAK_CEILING);
            eng->lim_reset = 0;
        }
        if (got && eng->limit)
            sa_limiter_run(&eng->lim, out + 2 * done, (int)got);
        done += (int)got;
        if (!got) {
            if (eng->decode_done && sa_ring_avail(&eng->ring) == 0)
                break;
            usleep(200);
        }
    }
    return done;
}
