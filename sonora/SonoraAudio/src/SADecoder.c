#include "SADecoder.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/types.h>

#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavutil/channel_layout.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>

struct sa_decoder {
    AVFormatContext *fmt;
    AVCodecContext  *cc;
    SwrContext      *swr;          /* format + channel conversion only, never rate */
    AVPacket        *pkt;
    AVFrame         *frame;
    int              stream;
    int              sent_eof;     /* decoder has been flushed */
    int              finished;     /* decoder drained */
    int              seeking;      /* drop frames before seek_to */
    int64_t          seek_to;      /* target, in samples from the stream start */
    /* growing-file input */
    AVIOContext     *avio;
    FILE            *gf;
    sa_source        src;
    int              has_src;
    int64_t          gpos;
    int            (*should_abort)(void *);
    void            *abort_ctx;
    int64_t          limit;        /* real length in samples (AAC end padding), -1 = none */
    int64_t          pos;          /* samples handed out so far, on the real timeline */
    float           *pend;         /* converted frames not yet handed out */
    int              pend_n, pend_at, pend_cap;
    sa_decoder_info  info;
};

static void seterr(char *err, int errlen, const char *what, int code)
{
    char buf[128];
    if (!err || errlen <= 0)
        return;
    if (code) {
        av_strerror(code, buf, sizeof buf);
        snprintf(err, errlen, "%s: %s", what, buf);
    } else {
        snprintf(err, errlen, "%s", what);
    }
}

static int setup_swr(sa_decoder *d)
{
    AVChannelLayout in, out = (AVChannelLayout)AV_CHANNEL_LAYOUT_STEREO;
    int ret;

    if (d->cc->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC || !d->cc->ch_layout.nb_channels)
        av_channel_layout_default(&in, d->cc->ch_layout.nb_channels ? d->cc->ch_layout.nb_channels : 2);
    else
        av_channel_layout_copy(&in, &d->cc->ch_layout);

    ret = swr_alloc_set_opts2(&d->swr, &out, AV_SAMPLE_FMT_FLT, d->cc->sample_rate,
                              &in, d->cc->sample_fmt, d->cc->sample_rate, 0, NULL);
    if (ret >= 0 && in.nb_channels == 1)
        av_opt_set_double(d->swr, "center_mix_level", 1.0, 0);  /* mono: full level L and R */
    av_channel_layout_uninit(&in);
    if (ret < 0)
        return ret;
    return swr_init(d->swr);
}


/* ---- reading a file that's still downloading ---- */

static int aborted(sa_decoder *d)
{
    return d->should_abort && d->should_abort(d->abort_ctx);
}

/* Wait until byte `want` exists (or the download is complete). 0 = go, -1 = abort. */
static int wait_for(sa_decoder *d, int64_t want)
{
    while (!d->src.complete(d->src.ctx) && d->src.available(d->src.ctx) <= want) {
        if (aborted(d))
            return -1;
        usleep(20000);
    }
    return 0;
}

static int gio_read(void *opaque, uint8_t *buf, int n)
{
    sa_decoder *d = opaque;
    int64_t avail;
    size_t got;
    if (wait_for(d, d->gpos) < 0)
        return AVERROR_EXIT;
    avail = d->src.available(d->src.ctx) - d->gpos;
    if (avail <= 0)
        return AVERROR_EOF;
    if (n > avail)
        n = (int)avail;
    if (fseeko(d->gf, d->gpos, SEEK_SET) != 0)
        return AVERROR(EIO);
    got = fread(buf, 1, (size_t)n, d->gf);
    if (got == 0)
        return ferror(d->gf) ? AVERROR(EIO) : AVERROR_EOF;
    d->gpos += got;
    return (int)got;
}

static int64_t gio_seek(void *opaque, int64_t off, int whence)
{
    sa_decoder *d = opaque;
    int64_t size = d->src.size > 0 ? d->src.size
                 : (d->src.complete(d->src.ctx) ? d->src.available(d->src.ctx) : -1);
    whence &= ~AVSEEK_FORCE;
    if (whence == AVSEEK_SIZE)
        return size;
    if (whence == SEEK_CUR)
        off += d->gpos;
    else if (whence == SEEK_END) {
        if (size < 0)
            return -1;
        off += size;
    }
    if (off < 0)
        return -1;
    d->gpos = off;
    return off;
}

static int interrupt_cb(void *opaque)
{
    return aborted(opaque);
}

sa_decoder *sa_decoder_open(const char *path, char *err, int errlen)
{
    return sa_decoder_open_ex(path, NULL, NULL, NULL, err, errlen);
}

sa_decoder *sa_decoder_open_ex(const char *path, const sa_source *src,
                               int (*should_abort)(void *), void *abort_ctx,
                               char *err, int errlen)
{
    sa_decoder *d = calloc(1, sizeof *d);
    const AVCodec *codec = NULL;
    AVStream *st;
    int ret;

    if (!d) {
        seterr(err, errlen, "out of memory", 0);
        return NULL;
    }
    d->stream = -1;
    d->should_abort = should_abort;
    d->abort_ctx = abort_ctx;
    av_log_set_level(AV_LOG_ERROR);

    if (src) {
        /* the file may not exist yet: wait for its first bytes */
        d->src = *src;
        d->has_src = 1;
        if (wait_for(d, 0) < 0) {
            seterr(err, errlen, "cancelled", 0);
            goto fail;
        }
        if (!(d->gf = fopen(path, "rb"))) {
            seterr(err, errlen, "can't open the cached file", 0);
            goto fail;
        }
        d->fmt = avformat_alloc_context();
        d->avio = avio_alloc_context(av_malloc(32768), 32768, 0, d, gio_read, NULL, gio_seek);
        if (!d->fmt || !d->avio) {
            seterr(err, errlen, "out of memory", 0);
            goto fail;
        }
        d->fmt->pb = d->avio;
        d->fmt->flags |= AVFMT_FLAG_CUSTOM_IO;
    }
    if (!d->fmt)
        d->fmt = avformat_alloc_context();
    if (d->fmt) {
        d->fmt->interrupt_callback.callback = interrupt_cb;
        d->fmt->interrupt_callback.opaque = d;
    }

    if ((ret = avformat_open_input(&d->fmt, src ? "" : path, NULL, NULL)) < 0) {
        seterr(err, errlen, "open", ret);
        goto fail;
    }
    if ((ret = avformat_find_stream_info(d->fmt, NULL)) < 0) {
        seterr(err, errlen, "stream info", ret);
        goto fail;
    }
    ret = av_find_best_stream(d->fmt, AVMEDIA_TYPE_AUDIO, -1, -1, &codec, 0);
    if (ret < 0 || !codec) {
        seterr(err, errlen, "no audio stream we can decode", ret < 0 ? ret : 0);
        goto fail;
    }
    d->stream = ret;
    st = d->fmt->streams[d->stream];
    for (ret = 0; ret < (int)d->fmt->nb_streams; ret++)   /* skip cover art etc. */
        if (ret != d->stream)
            d->fmt->streams[ret]->discard = AVDISCARD_ALL;

    d->cc = avcodec_alloc_context3(codec);
    if (!d->cc || (ret = avcodec_parameters_to_context(d->cc, st->codecpar)) < 0) {
        seterr(err, errlen, "codec context", d->cc ? ret : 0);
        goto fail;
    }
    d->cc->pkt_timebase = st->time_base;
    if ((ret = avcodec_open2(d->cc, codec, NULL)) < 0) {
        seterr(err, errlen, "codec open", ret);
        goto fail;
    }
    if ((ret = setup_swr(d)) < 0) {
        seterr(err, errlen, "sample conversion", ret);
        goto fail;
    }
    d->pkt = av_packet_alloc();
    d->frame = av_frame_alloc();
    if (!d->pkt || !d->frame) {
        seterr(err, errlen, "out of memory", 0);
        goto fail;
    }

    d->info.rate = d->cc->sample_rate;
    d->info.channels = d->cc->ch_layout.nb_channels;
    d->info.bits = st->codecpar->bits_per_raw_sample ? st->codecpar->bits_per_raw_sample
                                                     : st->codecpar->bits_per_coded_sample;
    if (d->fmt->duration > 0)
        d->info.duration = d->fmt->duration / (double)AV_TIME_BASE;
    else if (st->duration > 0)
        d->info.duration = st->duration * av_q2d(st->time_base);
    snprintf(d->info.codec, sizeof d->info.codec, "%s", codec->name);

    /* AAC gapless. ffmpeg trims the encoder delay at the start (from iTunSMPB or the MP4
     * edit list) but plays the end padding, so stop at the real length: iTunSMPB's sample
     * count (iTunes, afconvert, most taggers), else the edit list's duration. ffmpeg's
     * own encoder writes that in milliseconds, so those files end within ~25 samples. */
    d->limit = -1;
    if (st->codecpar->codec_id == AV_CODEC_ID_AAC) {
        AVDictionaryEntry *e = av_dict_get(d->fmt->metadata, "iTunSMPB", NULL, 0);
        unsigned prime = 0, pad = 0;
        unsigned long long total = 0;
        if (!e)
            e = av_dict_get(st->metadata, "iTunSMPB", NULL, 0);
        if (e && sscanf(e->value, " %*x %x %x %llx", &prime, &pad, &total) == 3 && total > 0)
            d->limit = (int64_t)total;
        else if (st->duration > 0)
            d->limit = av_rescale_q(st->duration, st->time_base, (AVRational){1, d->cc->sample_rate});
    }
    return d;

fail:
    sa_decoder_close(d);
    return NULL;
}

void sa_decoder_close(sa_decoder *d)
{
    if (!d)
        return;
    av_frame_free(&d->frame);
    av_packet_free(&d->pkt);
    swr_free(&d->swr);
    avcodec_free_context(&d->cc);
    avformat_close_input(&d->fmt);
    if (d->avio) {
        av_freep(&d->avio->buffer);
        avio_context_free(&d->avio);
    }
    if (d->gf)
        fclose(d->gf);
    free(d->pend);
    free(d);
}

const sa_decoder_info *sa_decoder_get_info(const sa_decoder *d)
{
    return &d->info;
}

/* Decode one more frame into pend. 1 = got some, 0 = end, <0 = error. */
static int decode_more(sa_decoder *d)
{
    int ret;

    for (;;) {
        ret = avcodec_receive_frame(d->cc, d->frame);
        if (ret == 0)
            break;
        if (ret == AVERROR_EOF) {
            d->finished = 1;
            return 0;
        }
        if (ret != AVERROR(EAGAIN))
            return ret;
        if (d->sent_eof)
            return 0;
        /* feed a packet */
        for (;;) {
            ret = av_read_frame(d->fmt, d->pkt);
            if (ret < 0) {
                avcodec_send_packet(d->cc, NULL);      /* flush: delayed frames + padding */
                d->sent_eof = 1;
                break;
            }
            if (d->pkt->stream_index == d->stream) {
                ret = avcodec_send_packet(d->cc, d->pkt);
                av_packet_unref(d->pkt);
                if (ret < 0 && ret != AVERROR(EAGAIN) && ret != AVERROR_INVALIDDATA)
                    return ret;
                break;
            }
            av_packet_unref(d->pkt);
        }
    }

    {
        int n = d->frame->nb_samples, got, drop = 0;
        uint8_t *outp;
        if (d->seeking) {
            AVStream *st = d->fmt->streams[d->stream];
            int64_t pts = d->frame->best_effort_timestamp;
            if (pts != AV_NOPTS_VALUE) {
                int64_t start = st->start_time != AV_NOPTS_VALUE ? st->start_time : 0;
                int64_t at = av_rescale_q(pts - start, st->time_base,
                                          (AVRational){1, d->cc->sample_rate});
                int64_t want = d->seek_to - at;
                if (want >= n) {                /* wholly before the target */
                    av_frame_unref(d->frame);
                    return decode_more(d);
                }
                drop = want > 0 ? (int)want : 0;
            }
            d->seeking = 0;
        }
        if (n > d->pend_cap) {
            float *p = realloc(d->pend, (size_t)n * 2 * sizeof(float));
            if (!p) {
                av_frame_unref(d->frame);
                return AVERROR(ENOMEM);
            }
            d->pend = p;
            d->pend_cap = n;
        }
        outp = (uint8_t *)d->pend;
        got = swr_convert(d->swr, &outp, n, (const uint8_t **)d->frame->extended_data, n);
        av_frame_unref(d->frame);
        if (got < 0)
            return got;
        d->pend_n = got;
        d->pend_at = drop < got ? drop : got;
        if (d->limit >= 0 && d->pos + (d->pend_n - d->pend_at) >= d->limit) {
            int64_t keep = d->limit - d->pos;
            d->pend_n = d->pend_at + (int)(keep > 0 ? keep : 0);
            d->finished = 1;                     /* the rest is end padding */
        }
        d->pos += d->pend_n - d->pend_at;
    }
    return 1;
}

int sa_decoder_read(sa_decoder *d, float *out, int n)
{
    int done = 0;

    while (done < n) {
        int have = d->pend_n - d->pend_at, take, ret;
        if (have <= 0) {
            if (d->finished)
                break;
            ret = decode_more(d);
            if (ret < 0)
                return done ? done : -1;
            if (ret == 0)
                break;
            continue;
        }
        take = have < n - done ? have : n - done;
        memcpy(out + 2 * done, d->pend + 2 * d->pend_at, (size_t)take * 2 * sizeof(float));
        d->pend_at += take;
        done += take;
    }
    return done;
}

int sa_decoder_seek(sa_decoder *d, double seconds)
{
    AVStream *st = d->fmt->streams[d->stream];
    int64_t start = st->start_time != AV_NOPTS_VALUE ? st->start_time : 0;
    int64_t ts;
    int ret;

    if (seconds < 0)
        seconds = 0;
    ts = (int64_t)(seconds / av_q2d(st->time_base));
    ret = av_seek_frame(d->fmt, d->stream, start + ts, AVSEEK_FLAG_BACKWARD);
    if (ret < 0)
        return ret;
    avcodec_flush_buffers(d->cc);
    d->sent_eof = d->finished = 0;
    d->pend_n = d->pend_at = 0;
    d->pos = (int64_t)(seconds * d->cc->sample_rate + 0.5);
    d->seek_to = d->pos;
    d->seeking = 1;                     /* decode_more drops what comes before it */
    return 0;
}
