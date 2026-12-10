/* SAEngine: Sonora's playback engine (shared by both builds, 10.4+, every slice).
 *
 *   queue of files -> decode thread (SADecoder, loudness gain, one resampler kept
 *   across tracks) -> lock-free ring -> Core Audio render callback (AUGraph with the
 *   default output unit)
 *
 * Gapless: the decode thread runs ahead of playback by the ring's length and moves
 * straight on to the next file, so track N+1's first sample follows track N's last.
 * Track changes are reported when the boundary sample is played, not when it's decoded.
 *
 * Crossfade (off unless set): the last seconds of every track are held back from the
 * ring; when the next track has fade_in set, its start is mixed into them (equal-power
 * curves) and its change is reported where the fade begins. Without fade_in the held
 * tail is simply played first: gapless as before (albums).
 *
 * Threads: call everything except sa_engine_render from one thread (the app's main
 * thread). The engine runs its own decode thread; Core Audio runs the render thread.
 * Offline mode (tests, measuring) has no audio output: pull frames with
 * sa_engine_render instead.
 */
#ifndef SA_ENGINE_H
#define SA_ENGINE_H

#include <stdint.h>
#include "SADecoder.h"

typedef struct sa_engine sa_engine;

#define SA_NO_GAIN (-1000.0)      /* gain_db when the server has no loudness analysis */

typedef struct sa_track {
    const char *path;             /* local file (copied) */
    double      gain_db;          /* loudness leveling gain, or SA_NO_GAIN */
    double      peak;             /* linear sample peak (1.0 = full scale), 0 if unknown */
    long        id;               /* caller's id, reported back in sa_status */
    const sa_source *source;      /* non-NULL: path is still downloading (see SADecoder.h) */
    int         fade_in;          /* crossfade from the track before into this one */
    double      fade_seconds;     /* fade_in: overlap this long (0: the engine's crossfade
                                   * length; never longer than it) */
} sa_track;

typedef enum sa_state {
    SA_STOPPED = 0,
    SA_PLAYING,
    SA_PAUSED,
    SA_ENDED                       /* played to the end of the queue */
} sa_state;

typedef struct sa_status {
    sa_state  state;
    int       index;              /* queue index now playing, -1 if none */
    long      track_id;
    double    position;           /* seconds into that track */
    double    duration;           /* seconds, 0 if unknown */
    int       src_rate, bits;     /* of that track */
    char      codec[32];
    double    applied_gain_db;    /* gain actually applied after the peak limit */
    uint32_t  underruns;          /* render callbacks that found the ring empty */
    int       out_rate;
    char      error[256];         /* last decode error, "" if none */
} sa_status;

/* out_rate 0: the default output device's current rate. offline: no Core Audio. */
sa_engine *sa_engine_create(int out_rate, int offline, char *err, int errlen);
void       sa_engine_destroy(sa_engine *eng);

int        sa_engine_append(sa_engine *eng, const sa_track *track);
void       sa_engine_clear(sa_engine *eng);                 /* stops playback */
/* Keep queue entries 0..keep_last (never fewer than up to the one playing) and drop the
 * rest, including any of them already decoded ahead: playback carries on gaplessly into
 * whatever is appended next. For "play next", removing or reordering upcoming tracks. */
void       sa_engine_truncate(sa_engine *eng, int keep_last);
int        sa_engine_count(sa_engine *eng);

/* Start (or restart) playback at queue index, seconds into the track. */
int        sa_engine_play_index(sa_engine *eng, int index, double seconds);
void       sa_engine_pause(sa_engine *eng);
void       sa_engine_resume(sa_engine *eng);
void       sa_engine_stop(sa_engine *eng);
int        sa_engine_next(sa_engine *eng);
int        sa_engine_previous(sa_engine *eng);
int        sa_engine_seek(sa_engine *eng, double seconds);

/* Loudness leveling: on/off and preamp in dB. Applies from the next track decoded. */
void       sa_engine_set_leveling(sa_engine *eng, int on, double preamp_db);

/* Crossfade length in seconds (0: off, up to 12). Applies from the next track decoded. */
void       sa_engine_set_crossfade(sa_engine *eng, double seconds);

/* Output volume 0..1, applied at once (in the render callback). */
void       sa_engine_set_volume(sa_engine *eng, float volume);
/* Limiter: a look-ahead limiter at the output (after the equalizer) keeps peaks under
 * -1 dBFS. With it on, leveling may push peaks up to 6 dB over and the equalizer keeps
 * no headroom: louder, the limiter catches the rest. Off by default. */
void       sa_engine_set_limiter(sa_engine *eng, int on);
/* Playback speed 0.5-2.0, pitch kept (atempo). Takes effect at the next (re)start:
 * sa_engine_seek to the position to hear it at once. Positions stay in track time. */
void       sa_engine_set_speed(sa_engine *eng, double speed);
/* Equalizer: SA_EQ_BANDS gains in dB (SADSP.h), preamp in dB; on 0 or gains NULL: off.
 * Takes effect at once (it runs as the audio leaves the ring). */
void       sa_engine_set_eq(sa_engine *eng, int on, const float *gains_db, float preamp_db);
/* Play through this Core Audio device (AudioDeviceID); 0: the system's output, following
 * it when it changes. -1 (and the system's output) if the device won't open. */
int        sa_engine_set_output_device(sa_engine *eng, unsigned device, char *err, int errlen);

void       sa_engine_get_status(sa_engine *eng, sa_status *st);

/* Offline mode only: up to n frames of interleaved stereo float into out. Waits for
 * the decoder; returns 0 once the queue has been played out. */
int        sa_engine_render(sa_engine *eng, float *out, int n);

#endif
