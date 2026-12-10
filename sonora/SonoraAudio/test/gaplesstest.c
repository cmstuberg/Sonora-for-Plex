/* gaplesstest: the engine must join tracks sample-exactly.
 *
 * Each fixture set is one continuous test tone cut into three files at odd sample
 * positions (see make-fixtures.sh). The engine plays the three back to back offline;
 * the output must be the original tone:
 *   - lossless formats: every sample within 1.5 LSB (16-bit) of the tone, exact length
 *   - lossy formats: exact length, a small RMS error (which also fails if a join is
 *     shifted by even a few samples), and at most -26 dBFS of error around the joins
 *     (the codec's own edge error is ~0.02; a gap would be 0.5)
 * Plus: resampling across the joins (44.1 -> 48 kHz), loudness gain, the peak limit,
 * and a sample-accurate seek.
 *
 *   gaplesstest <fixtures dir>
 */
#include "SAEngine.h"
#include "SADSP.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define N        180000
#define RATE     44100
#define CUT1     60001
#define CUT2     123457

static const char *dir;
static int failures;
static double xfade;              /* crossfade seconds for render() */
static int fadeIn;                /* tracks after the first fade in */
static double fadeSecs;           /* their fade length (0: the engine's) */

static float ref(int n, int ch)
{
    double f = ch ? 882.0 : 441.0;
    return (float)(floor(16383.5 * sin(2 * M_PI * f * n / RATE) + 0.5) / 32768.0);
}

static void check(int ok, const char *name, const char *fmt, double a, double b)
{
    printf("  %-34s %s  ", name, ok ? "ok  " : "FAIL");
    printf(fmt, a, b);
    printf("\n");
    if (!ok)
        failures++;
}

/* Play files (NULL-terminated) offline at out_rate; returns malloc'd frames. */
static double speed = 1;      /* render(): playback speed */

static float *render(const char **names, int out_rate, double gain_db, double peak,
                     int start_index, double start_sec, int *frames_out)
{
    char err[256], path[1024];
    sa_engine *eng = sa_engine_create(out_rate, 1, err, sizeof err);
    int cap = N * 2, n = 0, got, i;
    float *buf = malloc((size_t)cap * 2 * sizeof(float));
    sa_status st;

    if (!eng) {
        fprintf(stderr, "engine: %s\n", err);
        exit(2);
    }
    if (xfade > 0)
        sa_engine_set_crossfade(eng, xfade);
    if (speed != 1)
        sa_engine_set_speed(eng, speed);
    for (i = 0; names[i]; i++) {
        sa_track t;
        t.fade_in = i > 0 && fadeIn;
        t.fade_seconds = fadeSecs;
        snprintf(path, sizeof path, "%s/%s", dir, names[i]);
        t.path = path;
        t.gain_db = gain_db;
        t.peak = peak;
        t.id = i;
        t.source = NULL;
        sa_engine_append(eng, &t);
    }
    sa_engine_play_index(eng, start_index, start_sec);
    while ((got = sa_engine_render(eng, buf + 2 * n, 8192 < cap - n ? 8192 : cap - n)) > 0) {
        n += got;
        if (n == cap) {
            cap *= 2;
            buf = realloc(buf, (size_t)cap * 2 * sizeof(float));
        }
    }
    sa_engine_get_status(eng, &st);
    if (st.error[0])
        printf("  (engine error: %s)\n", st.error);
    sa_engine_destroy(eng);
    *frames_out = n;
    return buf;
}

/* Largest second difference: a smooth tone keeps it tiny, a click or gap doesn't. */
static double max_second_diff(const float *b, int n, int skip)
{
    double m = 0;
    int i, ch;
    for (ch = 0; ch < 2; ch++)
        for (i = skip + 1; i < n - skip - 1; i++) {
            double d = fabs(b[2 * (i + 1) + ch] - 2 * b[2 * i + ch] + b[2 * (i - 1) + ch]);
            if (d > m)
                m = d;
        }
    return m;
}

/* lossless: exact. lossy: exact length, small error at the joins. approx: ffmpeg's own
 * AAC encoder writes its edit list in milliseconds, so only the length is checked. */
enum { LOSSLESS, LOSSY, APPROX };

static void test_set(const char *fmt, const char *ext, int kind)
{
    char n1[64], n2[64], n3[64];
    const char *names[4] = { n1, n2, n3, NULL };
    int n, i, ch, j;
    double maxerr = 0, sq = 0, joinerr = 0;
    float *b;
    const int cuts[2] = { CUT1, CUT2 };

    snprintf(n1, sizeof n1, "%s-1.%s", fmt, ext);
    snprintf(n2, sizeof n2, "%s-2.%s", fmt, ext);
    snprintf(n3, sizeof n3, "%s-3.%s", fmt, ext);
    printf("%s\n", fmt);
    b = render(names, RATE, SA_NO_GAIN, 0, 0, 0, &n);

    if (kind == APPROX) {
        check(abs(n - N) <= 32 * 3, "length (frames)", "%.0f (want %.0f +/- 96)", n, N);
        free(b);
        return;
    }
    check(n == N, "length (frames)", "%.0f (want %.0f)", n, N);
    if (n > N)
        n = N;
    for (i = 0; i < n; i++)
        for (ch = 0; ch < 2; ch++) {
            double e = fabs(b[2 * i + ch] - ref(i, ch));
            if (e > maxerr)
                maxerr = e;
            sq += e * e;
        }
    for (j = 0; j < 2; j++)
        for (i = cuts[j] - 1200; i < cuts[j] + 1200 && i < n; i++)
            for (ch = 0; ch < 2; ch++) {
                double e = fabs(b[2 * i + ch] - ref(i, ch));
                if (e > joinerr)
                    joinerr = e;
            }
    if (kind == LOSSLESS) {
        check(maxerr <= 1.5 / 32768, "every sample matches the tone", "max error %.2f LSB (limit %.1f)", maxerr * 32768, 1.5);
    } else {
        double rms = sqrt(sq / (2.0 * (n ? n : 1)));
        check(rms < 0.003, "matches the tone (RMS error)", "%.5f (limit %.3f)", rms, 0.003);  /* a 1-sample shift: ~0.013 */
        /* each file was encoded alone, so its last frame never saw the next file: a few
         * samples at a join are off by ~0.02 in any player. A gap would be off by 0.5. */
        check(joinerr < 0.05, "joins within -26 dBFS of the tone", "max error %.4f (limit %.2f)", joinerr, 0.05);
    }
    free(b);
}


/* ---- a file that arrives slowly, like a download ---- */
#include <pthread.h>
#include <unistd.h>
#include <sys/stat.h>

typedef struct slowfile {
    char src[1024], dst[1024];
    volatile long long written;
    volatile int done;
    pthread_t th;
} slowfile;

static void *slow_writer(void *arg)
{
    slowfile *f = arg;
    FILE *in = fopen(f->src, "rb"), *out = fopen(f->dst, "wb");
    char buf[4096];
    size_t n;
    while ((n = fread(buf, 1, sizeof buf, in)) > 0) {
        fwrite(buf, 1, n, out);
        fflush(out);
        f->written += n;
        usleep(2000);                    /* ~2 MB/s: slower than decoding */
    }
    fclose(in);
    fclose(out);
    f->done = 1;
    return NULL;
}
static long long sf_avail(void *c) { return ((slowfile *)c)->written; }
static int sf_complete(void *c) { return ((slowfile *)c)->done; }

static void test_growing(void)
{
    slowfile f[3];
    sa_source src[3];
    char err[256];
    sa_engine *eng = sa_engine_create(RATE, 1, err, sizeof err);
    float *b = malloc((size_t)N * 2 * 2 * sizeof(float));
    int i, n = 0, got;
    double maxerr = 0;
    printf("files still downloading (FLAC, written slowly while playing)\n");
    for (i = 0; i < 3; i++) {
        struct stat stt;
        sa_track t;
        memset(&f[i], 0, sizeof f[i]);
        snprintf(f[i].src, sizeof f[i].src, "%s/flac-%d.flac", dir, i + 1);
        snprintf(f[i].dst, sizeof f[i].dst, "/tmp/gaplesstest-%d-%d.flac", (int)getpid(), i);
        unlink(f[i].dst);
        stat(f[i].src, &stt);
        memset(&src[i], 0, sizeof src[i]);
        src[i].ctx = &f[i];
        src[i].available = sf_avail;
        src[i].complete = sf_complete;
        src[i].size = stt.st_size;
        t.path = f[i].dst;
        t.gain_db = SA_NO_GAIN;
        t.peak = 0;
        t.id = i;
        t.source = &src[i];
        sa_engine_append(eng, &t);
    }
    sa_engine_play_index(eng, 0, 0);
    for (i = 0; i < 3; i++)                   /* downloads start after playback was asked for */
        pthread_create(&f[i].th, NULL, slow_writer, &f[i]);
    while ((got = sa_engine_render(eng, b + 2 * n, 4096)) > 0 && n < 2 * N)
        n += got;
    for (i = 0; i < 3; i++) {
        pthread_join(f[i].th, NULL);
        unlink(f[i].dst);
    }
    sa_engine_destroy(eng);
    for (i = 0; i < n && i < N; i++) {
        double e = fabs(b[2 * i] - ref(i, 0));
        if (e > maxerr)
            maxerr = e;
    }
    check(n == N, "length (frames)", "%.0f (want %.0f)", n, N);
    check(maxerr <= 1.5 / 32768, "every sample matches the tone", "max error %.2f LSB (limit %.1f)", maxerr * 32768, 1.5);
    free(b);
}

/* ---- the queue changes after the next track was already decoded ---- */
static void test_truncate(void)
{
    char err[256], path[1024];
    sa_engine *eng = sa_engine_create(RATE, 1, err, sizeof err);
    float *b = malloc((size_t)N * 2 * 2 * sizeof(float));
    const char *names[3] = { "flac-1.flac", "wav-2.wav", "flac-2.flac" };
    int i, n = 0, got, want = CUT1 + (CUT2 - CUT1);
    double maxerr = 0;
    printf("queue edit after decoding ahead (drop track 2, append another copy of it)\n");
    for (i = 0; i < 2; i++) {
        sa_track t;
        snprintf(path, sizeof path, "%s/%s", dir, names[i]);
        t.path = path; t.gain_db = SA_NO_GAIN; t.peak = 0; t.id = i; t.source = NULL;
        sa_engine_append(eng, &t);
    }
    sa_engine_play_index(eng, 0, 0);
    got = sa_engine_render(eng, b, 1000);      /* track 1 playing ... */
    n += got;
    usleep(300000);                           /* ... the decoder is well into track 2 by now */
    sa_engine_truncate(eng, 0);
    {
        sa_track t;
        snprintf(path, sizeof path, "%s/%s", dir, names[2]);
        t.path = path; t.gain_db = SA_NO_GAIN; t.peak = 0; t.id = 2; t.source = NULL;
        sa_engine_append(eng, &t);
    }
    while ((got = sa_engine_render(eng, b + 2 * n, 4096)) > 0 && n < 2 * N)
        n += got;
    sa_engine_destroy(eng);
    for (i = 0; i < n && i < want; i++) {
        double e = fabs(b[2 * i] - ref(i, 0));
        if (e > maxerr)
            maxerr = e;
    }
    check(n == want, "length: track 1 + the new track 2", "%.0f (want %.0f)", n, want);
    check(maxerr <= 1.5 / 32768, "joins sample-exactly", "max error %.2f LSB (limit %.1f)", maxerr * 32768, 1.5);
    free(b);
}

/* peak of the last half-second of a sine run through an equalizer */
static double eq_peak(double hz, const float *gains)
{
    static float buf[44100 * 2];
    sa_eq_design d;
    sa_eq_state st;
    int i, n = 44100;
    memset(&st, 0, sizeof st);
    for (i = 0; i < n; i++)
        buf[2 * i] = buf[2 * i + 1] = 0.5f * (float)sin(2 * M_PI * hz * i / 44100.0);
    sa_eq_make(&d, 44100, gains, 0);
    sa_eq_run(&d, &st, buf, n);
    return sa_dsp_peak(buf + n, n);
}

static void test_eq(void)
{
    float flat[SA_EQ_BANDS] = { 0 }, cut[SA_EQ_BANDS] = { 0 }, boost[SA_EQ_BANDS] = { 0 };
    double p;
    printf("equalizer\n");
    p = eq_peak(1000, flat);
    check(fabs(p - 0.5) < 1e-4, "flat passes untouched", "peak %.4f (want %.4f)", p, 0.5);
    cut[5] = -12;
    p = 20 * log10(eq_peak(1000, cut) / 0.5);
    check(fabs(p + 12) < 0.5, "-12 dB at 1 kHz", "%.2f dB (want %.0f)", p, -12);
    p = 20 * log10(eq_peak(62, cut) / 0.5);
    check(fabs(p) < 0.5, "62 Hz untouched by the 1 kHz cut", "%.2f dB (want %.0f)", p, 0);
    boost[1] = 9;
    p = 20 * log10(eq_peak(62, boost) / 0.5);
    check(fabs(p) < 0.6, "+9 dB at 62 Hz, minus 9 dB headroom", "%.2f dB (want %.0f)", p, 0);
    p = 20 * log10(eq_peak(4000, boost) / 0.5);
    check(fabs(p + 9) < 0.6, "4 kHz down by the headroom", "%.2f dB (want %.0f)", p, -9);
}

static void test_limiter(void)
{
    static float buf[48000 * 2];
    sa_limiter l;
    int i, n = 48000;
    double p;
    printf("limiter\n");
    sa_limiter_init(&l, 48000, 0.8912509f);
    for (i = 0; i < n; i++)
        buf[2 * i] = buf[2 * i + 1] = 1.5f * (float)sin(2 * M_PI * 1000 * i / 48000.0);
    sa_limiter_run(&l, buf, n);
    p = sa_dsp_peak(buf, 2 * n);
    check(p <= 0.8913, "+3.5 dB over: held at -1 dBFS", "peak %.4f (limit %.4f)", p, 0.8913);
    p = sa_dsp_peak(buf + n, n);
    check(p > 0.85, "  and still loud", "peak %.4f (want > %.2f)", p, 0.85);
    sa_limiter_init(&l, 48000, 0.8912509f);
    for (i = 0; i < n; i++)
        buf[2 * i] = buf[2 * i + 1] = 0.5f * (float)sin(2 * M_PI * 1000 * i / 48000.0);
    sa_limiter_run(&l, buf, n);
    p = sa_dsp_peak(buf + n, n);
    check(fabs(p - 0.5) < 1e-3, "quiet audio untouched", "peak %.4f (want %.4f)", p, 0.5);
}

int main(int argc, char **argv)
{
    const char *flac[] = { "flac-1.flac", "flac-2.flac", "flac-3.flac", NULL };
    const char *wav1[] = { "wav-1.wav", NULL };
    int n, i;
    float *b;
    double expect, m;

    if (argc < 2) {
        fprintf(stderr, "usage: gaplesstest <fixtures dir>\n");
        return 2;
    }
    dir = argv[1];
    printf("gaplesstest (%s slice, %s DSP)\n", PPC_SLICE, sa_dsp_path());

    test_eq();
    test_limiter();
    test_set("wav", "wav", LOSSLESS);
    test_set("aiff", "aif", LOSSLESS);
    test_set("flac", "flac", LOSSLESS);
    test_set("alac", "m4a", LOSSLESS);
    test_set("wavpack", "wv", LOSSLESS);
    test_set("mp3", "mp3", LOSSY);
    test_set("aac-itunes", "m4a", LOSSY);
    test_set("aac-ffmpeg", "m4a", APPROX);

    printf("resampling across joins (FLAC 44.1 -> 48 kHz)\n");
    b = render(flac, 48000, SA_NO_GAIN, 0, 0, 0, &n);
    expect = (double)N * 48000 / RATE;
    check(fabs(n - expect) <= 64, "length (frames)", "%.0f (want %.0f +/- 64)", n, expect);
    m = max_second_diff(b, n, 256);
    check(m < 0.01, "no clicks at the joins", "max 2nd diff %.4f (limit %.2f)", m, 0.01);
    free(b);

    printf("loudness leveling\n");
    b = render(wav1, RATE, -6.0206, 0.5, 0, 0, &n);
    m = sa_dsp_peak(b, 2 * n);
    check(fabs(m - 0.25) < 0.001, "-6 dB gain", "peak %.4f (want %.4f)", m, 0.25);
    free(b);
    b = render(wav1, RATE, 12.0, 0.5, 0, 0, &n);
    m = sa_dsp_peak(b, 2 * n);
    check(fabs(m - 0.8913) < 0.001, "+12 dB held at -1 dBFS peak", "peak %.4f (want %.4f)", m, 0.8913);
    free(b);

    printf("seek\n");
    b = render(flac, RATE, SA_NO_GAIN, 0, 1, 0.5, &n);
    m = 0;
    for (i = 0; i < 1000; i++) {
        double e = fabs(b[2 * i] - ref(CUT1 + 22050 + i, 0));
        if (e > m)
            m = e;
    }
    check(m <= 1.5 / 32768, "track 2 at 0.5 s is sample-exact", "max error %.2f LSB (limit %.1f)", m * 32768, 1.5);
    check(n == N - CUT1 - 22050, "then plays on through track 3", "%.0f frames (want %.0f)", n, N - CUT1 - 22050);
    free(b);

    test_growing();
    test_truncate();

    printf("crossfade\n");
    xfade = 1.0;
    fadeIn = 0;                     /* on, but an album: the held tails must still join exactly */
    b = render(flac, RATE, SA_NO_GAIN, 0, 0, 0, &n);
    m = 0;
    for (i = 0; i < n && i < N; i++) {
        double e = fabs(b[2 * i] - ref(i, 0));
        if (e > m)
            m = e;
    }
    check(n == N, "no fade_in: same length", "%.0f frames (want %.0f)", n, N);
    check(m <= 1.5 / 32768, "no fade_in: still sample-exact", "max error %.2f LSB (limit %.1f)", m * 32768, 1.5);
    free(b);
    fadeIn = 1;                     /* fading: each join overlaps by half a second (the parts
                                     * are ~1.4 s, so a longer fade would overlap three) */
    xfade = 0.5;
    b = render(flac, RATE, SA_NO_GAIN, 0, 0, 0, &n);
    check(n == N - RATE, "fade_in: 0.5 s shorter per join", "%.0f frames (want %.0f)", n, N - RATE);
    {   /* where the loudest sample is (for a failure) */
        int at = 0;
        m = 0;
        for (i = 0; i < 2 * n; i++)
            if (fabs(b[i]) > m) {
                m = fabs(b[i]);
                at = i;
            }
        if (m >= 0.5 * 1.42 + 0.01)
            printf("  (peak at frame %d, channel %d)\n", at / 2, at % 2);
    }
    check(m < 0.5 * 1.42 + 0.01, "fade_in: no overload in the overlap", "peak %.4f (limit %.4f)", m, 0.5 * 1.42 + 0.01);
    free(b);
    fadeSecs = 0.25;                /* a sweet fade shorter than the crossfade length */
    b = render(flac, RATE, SA_NO_GAIN, 0, 0, 0, &n);
    check(n == N - RATE / 2, "fade_seconds 0.25: shorter joins", "%.0f frames (want %.0f)", n, N - RATE / 2);
    free(b);
    fadeSecs = 0;
    xfade = 0;
    fadeIn = 0;

    printf("speed (pitch kept)\n");
    b = render(flac, 44100, SA_NO_GAIN, 0, 0, 0, &n);
    free(b);
    {
        int n1 = n, n2;
        speed = 1.25;
        b = render(flac, 44100, SA_NO_GAIN, 0, 0, 0, &n2);
        speed = 1;
        m = (double)n2 / n1;
        check(fabs(m - 1 / 1.25) < 0.01, "1.25x: 80% as long", "ratio %.4f (want %.4f)", m, 0.8);
        free(b);
    }
    printf(failures ? "\n%d FAILED\n" : "\nall passed\n", failures);
    return failures ? 1 : 0;
}
