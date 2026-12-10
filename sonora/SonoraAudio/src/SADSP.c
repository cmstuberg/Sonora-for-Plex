#include "SADSP.h"

#include <math.h>
#include <stdint.h>
#include <string.h>

#ifdef __VEC__
#include <altivec.h>
#endif

const char *sa_dsp_path(void)
{
#ifdef __VEC__
    return "altivec";
#else
    return "scalar";
#endif
}

void sa_dsp_scale(float *buf, int n, float gain)
{
    int i = 0;
    if (gain == 1.0f)
        return;
#ifdef __VEC__
    {
        /* scalar head up to 16-byte alignment, then 16 floats a turn */
        while (i < n && ((uintptr_t)(buf + i) & 15)) {
            buf[i] *= gain;
            i++;
        }
        if (n - i >= 16) {
            union { float f[4]; vector float v; } g;
            vector float vg, zero = (vector float)vec_splat_u32(0);
            g.f[0] = g.f[1] = g.f[2] = g.f[3] = gain;
            vg = g.v;
            for (; i + 16 <= n; i += 16) {
                float *p = buf + i;
                vector float a = vec_ld(0, p), b = vec_ld(16, p);
                vector float c = vec_ld(32, p), d = vec_ld(48, p);
                vec_st(vec_madd(a, vg, zero), 0, p);
                vec_st(vec_madd(b, vg, zero), 16, p);
                vec_st(vec_madd(c, vg, zero), 32, p);
                vec_st(vec_madd(d, vg, zero), 48, p);
            }
        }
    }
#endif
    for (; i < n; i++)
        buf[i] *= gain;
}

float sa_dsp_peak(const float *buf, int n)
{
    float peak = 0.0f;
    int i = 0;
#ifdef __VEC__
    while (i < n && ((uintptr_t)(buf + i) & 15)) {
        float a = fabsf(buf[i++]);
        if (a > peak)
            peak = a;
    }
    if (n - i >= 4) {
        vector float m = (vector float)vec_splat_u32(0);
        union { float f[4]; vector float v; } u;
        for (; i + 4 <= n; i += 4)
            m = vec_max(m, vec_abs(vec_ld(0, buf + i)));
        u.v = m;
        for (int k = 0; k < 4; k++)
            if (u.f[k] > peak)
                peak = u.f[k];
    }
#endif
    for (; i < n; i++) {
        float a = fabsf(buf[i]);
        if (a > peak)
            peak = a;
    }
    return peak;
}

/* ---- equalizer (RBJ peaking filters, Q 1.41: one octave) ---- */

const float sa_eq_freqs[SA_EQ_BANDS] = { 31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000 };

void sa_eq_make(sa_eq_design *d, int rate, const float *g, float preamp_db)
{
    int i;
    float top = 0;
    d->nb = 0;
    for (i = 0; i < SA_EQ_BANDS; i++) {
        double A, w0, al, cw, a0;
        if (g[i] > top)
            top = g[i];
        if (fabsf(g[i]) < 0.05f || sa_eq_freqs[i] >= rate * 0.45)
            continue;
        A = pow(10.0, g[i] / 40.0);
        w0 = 2 * M_PI * sa_eq_freqs[i] / rate;
        al = sin(w0) / (2 * 1.41);
        cw = cos(w0);
        a0 = 1 + al / A;
        d->c[d->nb][0] = (float)((1 + al * A) / a0);
        d->c[d->nb][1] = (float)(-2 * cw / a0);
        d->c[d->nb][2] = (float)((1 - al * A) / a0);
        d->c[d->nb][3] = (float)(-2 * cw / a0);
        d->c[d->nb][4] = (float)((1 - al / A) / a0);
        d->nb++;
    }
    d->pre = (float)pow(10.0, (preamp_db - top) / 20.0);
}

void sa_eq_run(const sa_eq_design *d, sa_eq_state *st, float *buf, int frames)
{
    int f, i, ch;
    if (d->nb != st->nb) {           /* a new set of filters: start them clean */
        memset(st->z, 0, sizeof st->z);
        st->nb = d->nb;
    }
    if (!d->nb) {
        sa_dsp_scale(buf, frames * 2, d->pre);
        return;
    }
    for (ch = 0; ch < 2; ch++)
        for (i = 0; i < d->nb; i++) {
            const float *c = d->c[i];
            float z1 = st->z[i][ch][0], z2 = st->z[i][ch][1];
            float *p = buf + ch;
            float pre = i == 0 ? d->pre : 1.0f;
            for (f = 0; f < frames; f++, p += 2) {
                /* transposed direct form II; the tiny offset keeps the delays out of
                 * denormals in silence (slow on the G4) */
                float x = *p * pre + 1e-18f, y = c[0] * x + z1;
                z1 = c[1] * x - c[3] * y + z2;
                z2 = c[2] * x - c[4] * y;
                *p = y;
            }
            st->z[i][ch][0] = z1;
            st->z[i][ch][1] = z2;
        }
}

/* ---- limiter ---- */

void sa_limiter_init(sa_limiter *l, int rate, float ceiling)
{
    memset(l, 0, sizeof *l);
    l->look = rate / 200;                               /* 5 ms */
    if (l->look > SA_LIM_MAXLOOK)
        l->look = SA_LIM_MAXLOOK;
    l->release = rate / 10;                             /* 100 ms */
    l->ceiling = ceiling;
    l->env = 1;
    l->pend = l->look;                                  /* starts with look frames of silence */
}

static void limit_block(sa_limiter *l, float *buf, int n)
{
    int total, j;
    float t = 1, up = 1.0f / l->release, down = 1.0f / l->look, env = l->env, least = 1;
    memcpy(l->dl + 2 * l->pend, buf, (size_t)n * 2 * sizeof(float));
    total = l->pend + n;
    /* the gain each frame needs, reached gradually over the look-ahead before it */
    for (j = total - 1; j >= 0; j--) {
        float a = fabsf(l->dl[2 * j]), b = fabsf(l->dl[2 * j + 1]), pk = a > b ? a : b;
        float r = pk > l->ceiling ? l->ceiling / pk : 1;
        t += down;
        if (r < t)
            t = r;
        l->tgt[j] = t;
    }
    for (j = 0; j < n; j++) {                           /* out: the oldest n frames */
        env += up;
        if (env > l->tgt[j])
            env = l->tgt[j];
        if (env < least)
            least = env;
        buf[2 * j] = l->dl[2 * j] * env;
        buf[2 * j + 1] = l->dl[2 * j + 1] * env;
    }
    memmove(l->dl, l->dl + 2 * n, (size_t)l->pend * 2 * sizeof(float));
    l->env = env;
    l->reduced_db = least < 1 ? 20 * log10f(least) : l->reduced_db * 0.98f;
}

void sa_limiter_run(sa_limiter *l, float *buf, int frames)
{
    while (frames > 0) {
        int n = frames > SA_LIM_BLOCK ? SA_LIM_BLOCK : frames;
        limit_block(l, buf, n);
        buf += 2 * n;
        frames -= n;
    }
}
