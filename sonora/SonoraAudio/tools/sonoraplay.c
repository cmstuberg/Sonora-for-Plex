/* sonoraplay: play files through Sonora's engine from Terminal, or decode them as
 * fast as possible to measure the CPU cost on a given Mac.
 *
 *   sonoraplay [options] file[,gain_dB[,peak]] ...
 *     -n          no loudness leveling
 *     -p dB       preamp (default 0)
 *     -r Hz       output rate (default: the output device's rate)
 *     -b          benchmark: decode offline as fast as possible, print the speed
 *     -o file     with -b: also write the output (raw 32-bit float, stereo, native endian)
 *     -t secs     stop after this long (playback)
 *
 * Playback prints each track as its first sample plays, then the CPU use every 5 s.
 */
#include "SAEngine.h"
#include "SADSP.h"

#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/resource.h>
#include <sys/time.h>

static volatile int stop;
static void on_sigint(int s) { stop = 1; }

static double now(void)
{
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return tv.tv_sec + tv.tv_usec / 1e6;
}

static double cpu_time(void)
{
    struct rusage ru;
    getrusage(RUSAGE_SELF, &ru);
    return ru.ru_utime.tv_sec + ru.ru_utime.tv_usec / 1e6 + ru.ru_stime.tv_sec + ru.ru_stime.tv_usec / 1e6;
}

static void usage(void)
{
    fprintf(stderr, "usage: sonoraplay [-n] [-p dB] [-r Hz] [-b [-o out.f32]] [-t secs] file[,gain_dB[,peak]] ...\n");
    exit(2);
}

int main(int argc, char **argv)
{
    int leveling = 1, rate = 0, bench = 0, c, i, last = -2;
    double preamp = 0, limit = 0;
    const char *outpath = NULL;
    char err[256];
    sa_engine *eng;
    sa_status st;

    while ((c = getopt(argc, argv, "np:r:bo:t:")) != -1) {
        switch (c) {
        case 'n': leveling = 0; break;
        case 'p': preamp = atof(optarg); break;
        case 'r': rate = atoi(optarg); break;
        case 'b': bench = 1; break;
        case 'o': outpath = optarg; break;
        case 't': limit = atof(optarg); break;
        default: usage();
        }
    }
    if (optind >= argc)
        usage();

    eng = sa_engine_create(rate, bench, err, sizeof err);
    if (!eng) {
        fprintf(stderr, "sonoraplay: %s\n", err);
        return 1;
    }
    sa_engine_set_leveling(eng, leveling, preamp);
    for (i = optind; i < argc; i++) {
        char *arg = strdup(argv[i]), *g = strrchr(arg, ','), *pk = NULL;
        sa_track t;
        memset(&t, 0, sizeof t);
        t.gain_db = SA_NO_GAIN;
        t.peak = 0;
        /* file,gain or file,gain,peak (a comma inside the file name is fine if no numbers follow) */
        if (g && (g[1] == '-' || g[1] == '+' || (g[1] >= '0' && g[1] <= '9') || g[1] == '.')) {
            *g = 0;
            pk = strrchr(arg, ',');
            if (pk && (pk[1] == '-' || pk[1] == '+' || (pk[1] >= '0' && pk[1] <= '9') || pk[1] == '.')) {
                *pk = 0;
                t.gain_db = atof(pk + 1);
                t.peak = atof(g + 1);
            } else {
                t.gain_db = atof(g + 1);
            }
        }
        t.path = arg;
        t.id = i - optind;
        t.source = NULL;
        sa_engine_append(eng, &t);
        free(arg);
    }

    sa_engine_get_status(eng, &st);
    printf("sonoraplay: %s slice, %s DSP, output %d Hz%s\n", PPC_SLICE, sa_dsp_path(),
           st.out_rate, bench ? " (offline)" : "");
    signal(SIGINT, on_sigint);

    if (bench) {
        FILE *out = outpath ? fopen(outpath, "wb") : NULL;
        float *buf = malloc(8192 * 2 * sizeof(float));
        double t0 = now(), c0 = cpu_time(), frames = 0;
        int got;
        sa_engine_play_index(eng, 0, 0);
        while (!stop && (got = sa_engine_render(eng, buf, 8192)) > 0) {
            frames += got;
            if (out)
                fwrite(buf, sizeof(float), 2 * got, out);
            sa_engine_get_status(eng, &st);
            if (st.index != last) {
                last = st.index;
                printf("  [%d] %s %d Hz %d-bit, %.1f s, gain %+.2f dB\n", st.index, st.codec, st.src_rate,
                       st.bits, st.duration, st.applied_gain_db);
            }
        }
        {
            double wall = now() - t0, cpu = cpu_time() - c0;
            int r = st.out_rate;
            printf("decoded %.1f s of audio in %.2f s (CPU %.2f s): %.1fx real time; "
                   "about %.1f%% of one CPU when playing\n",
                   frames / r, wall, cpu, frames / r / (cpu > 0 ? cpu : 1e-9), 100.0 * cpu / (frames / r));
        }
        sa_engine_get_status(eng, &st);
        if (st.error[0])
            printf("error: %s\n", st.error);
        if (out)
            fclose(out);
        free(buf);
        sa_engine_destroy(eng);
        return 0;
    }

    sa_engine_play_index(eng, 0, 0);
    {
        double t0 = now(), tc = t0, cc = cpu_time();
        for (;;) {
            usleep(100000);
            sa_engine_get_status(eng, &st);
            if (st.index != last && st.index >= 0) {
                last = st.index;
                printf("> [%d] %s %d Hz %d-bit, %.1f s, gain %+.2f dB\n", st.index, st.codec, st.src_rate,
                       st.bits, st.duration, st.applied_gain_db);
                fflush(stdout);
            }
            if (now() - tc >= 5) {
                double c2 = cpu_time();
                printf("  %5.1f s  CPU %.1f%%  underruns %u%s%s\n", st.position, 100 * (c2 - cc) / (now() - tc),
                       st.underruns, st.error[0] ? "  error: " : "", st.error);
                fflush(stdout);
                tc = now();
                cc = c2;
            }
            if (st.state == SA_ENDED || stop || (limit > 0 && now() - t0 >= limit))
                break;
        }
    }
    sa_engine_destroy(eng);
    return 0;
}
