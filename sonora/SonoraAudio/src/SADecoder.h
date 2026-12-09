/* SADecoder: one audio file in, interleaved stereo float frames out, at the file's
 * own sample rate (the engine resamples). Any format our ffmpeg build decodes:
 * FLAC, ALAC, AAC, MP3, WavPack, WAV/AIFF PCM.
 *
 * Gapless: encoder delay and padding are trimmed (LAME/Xing tags, MP4 edit lists,
 * iTunSMPB where ffmpeg reads it), so consecutive tracks join sample-exactly.
 * Mono plays at full level on both channels; more than two channels are downmixed.
 */
#ifndef SA_DECODER_H
#define SA_DECODER_H

#include <stdint.h>

typedef struct sa_decoder sa_decoder;

typedef struct sa_decoder_info {
    int     rate;            /* source sample rate */
    int     channels;        /* source channels */
    int     bits;            /* bits per sample if known (16, 24, 32), else 0 */
    double  duration;        /* seconds, 0 if unknown */
    char    codec[32];       /* ffmpeg codec name, e.g. "flac" */
} sa_decoder_info;

/* A file that's still being downloaded: the decoder reads what's there and waits for
 * the rest. available() = bytes on disk so far, complete() = the download finished,
 * size = the final size if known (0 if not). */
typedef struct sa_source {
    void      *ctx;
    long long (*available)(void *ctx);
    int       (*complete)(void *ctx);
    long long  size;
    void      (*retain)(void *ctx);         /* optional: the engine keeps ctx while queued */
    void      (*release)(void *ctx);
} sa_source;

/* NULL on failure, with a message in err (if given). */
sa_decoder *sa_decoder_open(const char *path, char *err, int errlen);
/* Same, reading a growing file through src (may be NULL: a plain file). While waiting
 * for data it calls should_abort(abort_ctx) and gives up when that returns non-zero. */
sa_decoder *sa_decoder_open_ex(const char *path, const sa_source *src,
                               int (*should_abort)(void *), void *abort_ctx,
                               char *err, int errlen);
void        sa_decoder_close(sa_decoder *dec);
const sa_decoder_info *sa_decoder_get_info(const sa_decoder *dec);

/* Up to n frames into out (2*n floats). Returns frames, 0 at the end, -1 on error. */
int         sa_decoder_read(sa_decoder *dec, float *out, int n);

/* Position the next read at this many seconds in (sample-accurate where the format
 * gives timestamps). Returns 0 on success. */
int         sa_decoder_seek(sa_decoder *dec, double seconds);

#endif
