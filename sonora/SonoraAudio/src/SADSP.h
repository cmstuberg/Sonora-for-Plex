/* SADSP: the engine's sample loops. The g4/g5 slices are built with -maltivec and
 * take the AltiVec paths; the g3 slice gets plain C. dyld picks the slice, so the
 * choice is made at run time by the machine itself.
 */
#ifndef SA_DSP_H
#define SA_DSP_H

/* buf[i] *= gain for n floats, in place. */
void        sa_dsp_scale(float *buf, int n, float gain);
/* Largest |buf[i]| over n floats. */
float       sa_dsp_peak(const float *buf, int n);
/* "altivec" or "scalar": which path this slice runs. */
const char *sa_dsp_path(void);

/* A 10-band graphic equalizer (31 Hz .. 16 kHz, an octave apart): peaking filters on
 * interleaved stereo. Design it on any thread; run it on one. A flat design passes
 * the audio through untouched. */
#define SA_EQ_BANDS 10
typedef struct sa_eq_design {
    int   nb;                        /* filters in use (bands that aren't flat) */
    float pre;                       /* linear gain first: headroom for the boosts */
    float c[SA_EQ_BANDS][5];         /* b0 b1 b2 a1 a2 (a0 = 1) */
} sa_eq_design;
typedef struct sa_eq_state {
    float z[SA_EQ_BANDS][2][2];      /* per filter, per channel: two delays */
    int   nb;
} sa_eq_state;
extern const float sa_eq_freqs[SA_EQ_BANDS];
/* gains in dB (-12..12); preamp_db added to the automatic headroom. */
void        sa_eq_make(sa_eq_design *d, int rate, const float *gains_db, float preamp_db);
void        sa_eq_run(const sa_eq_design *d, sa_eq_state *st, float *buf, int frames);

/* A look-ahead peak limiter on interleaved stereo: peaks never pass `ceiling` (linear),
 * the gain comes down smoothly over the 5 ms before one and recovers over 100 ms. It
 * delays the audio by its look-ahead. Run it on one thread. */
#define SA_LIM_MAXLOOK 512
#define SA_LIM_BLOCK   1024
typedef struct sa_limiter {
    int   look, release;                /* frames */
    float ceiling, env;
    int   pend;                         /* frames waiting in dl (look, once primed) */
    float dl[2 * (SA_LIM_MAXLOOK + SA_LIM_BLOCK)];
    float tgt[SA_LIM_MAXLOOK + SA_LIM_BLOCK];
    float reduced_db;                   /* deepest reduction lately (for display), dB <= 0 */
} sa_limiter;
void sa_limiter_init(sa_limiter *l, int rate, float ceiling);
void sa_limiter_run(sa_limiter *l, float *buf, int frames);

#endif
