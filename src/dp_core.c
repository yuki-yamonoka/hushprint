/*
 * dp_core.c - noise-print (noise profile) spectral denoiser, the shared engine.
 *
 * An independent implementation of a classic method from the public literature:
 *   - short-time Fourier transform with weighted overlap-add (Hann by default, 75 % overlap)
 *   - a noise profile (mean noise power per frequency bin) taken from a noise-only stretch,
 *     a separate noise file, or estimated automatically from the quietest frames
 *   - a per-bin soft-threshold gain driven by the a-posteriori SNR (spectral subtraction
 *     with over-subtraction and a spectral floor: Boll 1979; Berouti, Schwartz & Makhoul 1979)
 *   - time smoothing of the gain (look-ahead attack, one-pole release) and smoothing over
 *     frequency, which keep "musical noise" away (cf. Cappe 1994 on the residual-noise problem)
 * Tuned against measurements of a consumer audio editor's denoiser; no third-party code.
 *
 * Copyright (C) 2026 the Hushprint authors. AGPL-3.0 licence, see LICENSE.
 */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "dp_core.h"
#include "tuning.h"

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

typedef struct { float re, im; } cpx;

/* ---------- FFT: iterative radix-2, complex, in place ---------- */
typedef struct { int n; int *rev; cpx *tw; } fft_plan;

static fft_plan fft_make(int n)
{
    fft_plan p; int i, bits = 0; p.n = n;
    while ((1 << bits) < n) bits++;
    p.rev = malloc(sizeof(int) * n); p.tw = malloc(sizeof(cpx) * n / 2);
    for (i = 0; i < n; i++) { int r = 0, b; for (b = 0; b < bits; b++) if (i & (1 << b)) r |= 1 << (bits - 1 - b); p.rev[i] = r; }
    for (i = 0; i < n / 2; i++) { double a = -2.0 * M_PI * i / n; p.tw[i].re = (float)cos(a); p.tw[i].im = (float)sin(a); }
    return p;
}
static void fft_free(fft_plan *p) { free(p->rev); free(p->tw); }

static void fft_run(const fft_plan *p, cpx *x, int inverse)
{
    int n = p->n, i, len;
    for (i = 0; i < n; i++) if (i < p->rev[i]) { cpx t = x[i]; x[i] = x[p->rev[i]]; x[p->rev[i]] = t; }
    for (len = 2; len <= n; len <<= 1) {
        int half = len >> 1, step = n / len, j, k;
        for (j = 0; j < n; j += len)
            for (k = 0; k < half; k++) {
                cpx w = p->tw[k * step], a = x[j + k], b = x[j + k + half], t;
                if (inverse) w.im = -w.im;
                t.re = b.re * w.re - b.im * w.im; t.im = b.re * w.im + b.im * w.re;
                x[j + k].re = a.re + t.re; x[j + k].im = a.im + t.im;
                x[j + k + half].re = a.re - t.re; x[j + k + half].im = a.im - t.im;
            }
    }
}

/* ---------- parameters ---------- */
void dp_defaults(dp_params *P)
{
    memset(P, 0, sizeof *P);
    P->nfft = 2048; P->ovl = 4; P->reduction_db = 12.0; P->sensitivity = 50.0;
    P->knee_db = DEF_KNEE; P->attack_ms = DEF_ATT; P->release_ms = DEF_REL; P->fsmooth = DEF_FS;
    P->window = DP_WIN_HANN; P->noise_mode = DP_NOISE_AUTO; P->noise_t0 = 0; P->noise_t1 = -1; P->spike = DEF_SPIKE;
}

const char *dp_check(const dp_params *P)
{
    if (P->nfft != 1024 && P->nfft != 2048 && P->nfft != 4096 && P->nfft != 8192) return "FFT size must be 1024, 2048, 4096 or 8192";
    if (P->ovl != 2 && P->ovl != 3 && P->ovl != 4 && P->ovl != 8) return "overlap must be 50, 66, 75 or 87.5 %";
    if (P->reduction_db < 0 || P->reduction_db > 60) return "reduction must be 0..60 dB";
    if (P->sensitivity < 0 || P->sensitivity > 100) return "sensitivity must be 0..100";
    if (P->window < 0 || P->window > 2) return "unknown window";
    if (P->spike < 0 || P->spike > 0.95) return "spike damping must be 0..0.9";
    return NULL;
}

/* threshold above the noise profile, in dB, from sensitivity 0..100 (fitted, see README) */
double dp_threshold_db(double s)
{
    return s <= 50 ? THR_AT_0 + (THR_AT_50 - THR_AT_0) * s / 50.0 : THR_AT_50 + (THR_AT_100 - THR_AT_50) * (s - 50) / 50.0;
}

/* measured: knob 0..24 gives exactly that many dB, 40 gives about 58 dB; straight line in between */
double dp_knob_to_db(double k)
{
    if (k < 0) k = 0;
    if (k > 40) k = 40;
    return k <= 24 ? k : 24.0 + (k - 24.0) * (58.0 - 24.0) / 16.0;
}

void dp_make_window(int type, int n, float *w)
{
    int i;
    for (i = 0; i < n; i++) {
        double x = 2 * M_PI * i / n;
        if (type == DP_WIN_HAMMING) w[i] = (float)(0.54 - 0.46 * cos(x));
        else if (type == DP_WIN_BLACKMAN) w[i] = (float)(0.42 - 0.5 * cos(x) + 0.08 * cos(2 * x));
        else w[i] = (float)(0.5 - 0.5 * cos(2 * M_PI * i / n));   /* periodic Hann, as in 1.0.0 */
    }
}

double dp_window_gain(int type) { return type == DP_WIN_HAMMING ? 0.54 : type == DP_WIN_BLACKMAN ? 0.42 : 0.5; }

/* ---------- noise profile ---------- */
static void frame_power(const float *x, long n, long pos, const float *win, int N, cpx *buf, const fft_plan *fp, double *pw)
{
    int i;
    for (i = 0; i < N; i++) { long k = pos + i; buf[i].re = (k >= 0 && k < n) ? x[k] * win[i] : 0.f; buf[i].im = 0.f; }
    fft_run(fp, buf, 0);
    for (i = 0; i <= N / 2; i++) pw[i] = (double)buf[i].re * buf[i].re + (double)buf[i].im * buf[i].im;
}

static int cmp_d(const void *a, const void *b) { double x = *(const double *)a, y = *(const double *)b; return x < y ? -1 : x > y; }

/* mean power per bin over [s0, s1) of x; if auto_est, use the quietest 10 % of frames of the whole signal */
static void noise_profile(const float *x, long n, long s0, long s1, int auto_est, const dp_params *P,
                          const float *win, const fft_plan *fp, double *prof)
{
    int N = P->nfft, B = N / 2 + 1, hop = N / P->ovl, i;
    cpx *buf = malloc(sizeof(cpx) * N); double *pw = malloc(sizeof(double) * B);
    memset(prof, 0, sizeof(double) * B);
    if (!auto_est) {
        long pos, cnt = 0;
        if (s1 - s0 < N) { s1 = s0 + N; }
        for (pos = s0; pos + N <= s1 || cnt == 0; pos += hop) {
            frame_power(x, n, pos, win, N, buf, fp, pw);
            for (i = 0; i < B; i++) prof[i] += pw[i];
            cnt++;
            if (pos + N > s1) break;
        }
        for (i = 0; i < B; i++) prof[i] /= cnt;
    } else {
        long nf = n > N ? (n - N) / hop + 1 : 1, f, keep;
        double *en = malloc(sizeof(double) * nf), *srt = malloc(sizeof(double) * nf), lim;
        for (f = 0; f < nf; f++) {
            double e = 0; long k;
            for (k = 0; k < N; k++) { long j = f * hop + k; double v = j < n ? x[j] * win[k] : 0; e += v * v; }
            en[f] = srt[f] = e;
        }
        qsort(srt, nf, sizeof(double), cmp_d);
        keep = nf / 10; if (keep < 1) keep = 1;
        lim = srt[keep - 1]; keep = 0;
        for (f = 0; f < nf; f++) if (en[f] <= lim) {
            frame_power(x, n, f * hop, win, N, buf, fp, pw);
            for (i = 0; i < B; i++) prof[i] += pw[i];
            keep++;
        }
        for (i = 0; i < B; i++) prof[i] /= keep;
        free(en); free(srt);
    }
    free(buf); free(pw);
}

/* ---------- the denoiser, one channel ---------- */
typedef struct { dp_progress_fn cb; void *ctx; double base, span; } prog;
static int report(const prog *pr, double frac) { return pr->cb ? pr->cb(pr->ctx, pr->base + pr->span * frac) : 0; }

static int denoise_channel(const float *x, long n, const double *prof, const dp_params *P,
                           const float *win, const fft_plan *fp, float *y, double sr, const prog *pr)
{
    int N = P->nfft, B = N / 2 + 1, hop = N / P->ovl, i, rc = 0;
    long nf = (n + 2L * N) / hop + 1, f;
    double floor_g = pow(10.0, -P->reduction_db / 20.0);
    double thr = dp_threshold_db(P->sensitivity);
    double a_rel = P->release_ms > 0 ? exp(-hop / (sr * P->release_ms / 1000.0)) : 0;
    double a_att = P->attack_ms > 0 ? exp(-hop / (sr * P->attack_ms / 1000.0)) : 0;
    int b0 = P->dehiss_hz > 0 ? (int)(P->dehiss_hz * N / sr) : 0;
    double knee = P->knee_db > 0 ? P->knee_db : 0.1;
    float *G = malloc(sizeof(float) * nf * B);   /* raw gain per frame and bin */
    double *pw = malloc(sizeof(double) * B), *prev = malloc(sizeof(double) * B), *tmp = malloc(sizeof(double) * B);
    double *ps = calloc(B, sizeof(double));
    double *ola = calloc(n + 3L * N, sizeof(double)), *norm = calloc(n + 3L * N, sizeof(double));
    double kern[64]; int kw = P->fsmooth;
    cpx *buf = malloc(sizeof(cpx) * N);
    if (kw > 30) kw = 30;
    if (kw < 0) kw = 0;
    { double s = 0; for (i = -kw; i <= kw; i++) { kern[i + kw] = 0.5 + 0.5 * cos(M_PI * i / (kw + 1)); s += kern[i + kw]; }
      for (i = 0; i < 2 * kw + 1; i++) kern[i] /= s; }

    /* pass 1: raw gains */
    for (f = 0; f < nf; f++) {
        long pos = f * hop - N;
        if ((f & 63) == 0 && report(pr, 0.45 * f / nf)) { rc = -1; goto out; }
        frame_power(x, n, pos, win, N, buf, fp, pw);
        for (i = 0; i < B; i++) {   /* [1 2 1]/4 smoothing of the power over frequency */
            int l = i > 0 ? i - 1 : 1, r = i < B - 1 ? i + 1 : B - 2;
            tmp[i] = 0.25 * pw[l] + 0.5 * pw[i] + 0.25 * pw[r];
        }
        for (i = 0; i < B; i++) {   /* a lone peak in one frame counts less than a sustained one */
            double sm = P->spike * ps[i] + (1.0 - P->spike) * tmp[i];
            ps[i] = tmp[i];
            if (sm < tmp[i]) tmp[i] = sm;
        }
        for (i = 0; i < B; i++) {
            double g, snr_db;
            if (i < b0) { G[f * B + i] = 1.f; continue; }
            snr_db = 10.0 * log10((tmp[i] + 1e-30) / (prof[i] + 1e-30));
            g = 1.0 / (1.0 + pow(10.0, -(snr_db - thr) / knee));
            G[f * B + i] = (float)(floor_g + (1.0 - floor_g) * g);
        }
    }
    /* pass 2: release (forward) and look-ahead attack (backward), combined by max */
    for (i = 0; i < B; i++) prev[i] = 1.0;
    {
        float *R = malloc(sizeof(float) * nf * B);
        for (f = 0; f < nf; f++) for (i = 0; i < B; i++) {
            double c = G[f * B + i];
            prev[i] = c >= prev[i] ? c : a_rel * prev[i] + (1 - a_rel) * c;
            R[f * B + i] = (float)prev[i];
        }
        if (a_att > 0) {
            for (i = 0; i < B; i++) prev[i] = G[(nf - 1) * B + i];
            for (f = nf - 1; f >= 0; f--) for (i = 0; i < B; i++) {
                double c = G[f * B + i], v = a_att * prev[i] + (1 - a_att) * c;
                prev[i] = v > c ? v : c;
                if (prev[i] > R[f * B + i]) R[f * B + i] = (float)prev[i];
            }
        }
        free(G); G = R;
    }
    if (report(pr, 0.55)) { rc = -1; goto out; }
    /* pass 3: frequency smoothing of the gain, apply, overlap-add */
    for (f = 0; f < nf; f++) {
        long pos = f * hop - N;
        float *g = G + f * B;
        if ((f & 63) == 0 && report(pr, 0.55 + 0.45 * f / nf)) { rc = -1; goto out; }
        for (i = 0; i < B; i++) {
            double s = 0; int k;
            for (k = -kw; k <= kw; k++) { int j = i + k; if (j < 0) j = -j; if (j >= B) j = 2 * (B - 1) - j; s += kern[k + kw] * g[j]; }
            tmp[i] = s;
        }
        for (i = 0; i < N; i++) { long k = pos + i; buf[i].re = (k >= 0 && k < n) ? x[k] * win[i] : 0.f; buf[i].im = 0.f; }
        fft_run(fp, buf, 0);
        for (i = 0; i < B; i++) {
            double gg = P->inverse ? 1.0 - tmp[i] : tmp[i];
            buf[i].re *= (float)gg; buf[i].im *= (float)gg;
            if (i > 0 && i < N / 2) { buf[N - i].re = buf[i].re; buf[N - i].im = -buf[i].im; }
        }
        fft_run(fp, buf, 1);
        for (i = 0; i < N; i++) {
            long k = pos + i + N;   /* ola index offset by N so it is never negative */
            if (k < 0 || k >= n + 3L * N) continue;
            ola[k] += buf[i].re / N * win[i]; norm[k] += (double)win[i] * win[i];
        }
    }
    for (f = 0; f < n; f++) { long k = f + N; y[f] = (float)(norm[k] > 1e-9 ? ola[k] / norm[k] : 0.0); }
out:
    free(G); free(pw); free(prev); free(tmp); free(ps); free(ola); free(norm); free(buf);
    return rc;
}

static int profile_for(const audio *A, const float *chan, int c, const dp_params *P, const audio *noise,
                       const float *win, const fft_plan *fp, double *prof, const char **msg)
{
    long k;
    if (P->noise_mode == DP_NOISE_FILE && noise && noise->frames > 0) {
        int nc = c < noise->channels ? c : noise->channels - 1;
        float *nch = malloc(sizeof(float) * noise->frames);
        for (k = 0; k < noise->frames; k++) nch[k] = noise->data[k * noise->channels + nc];
        noise_profile(nch, noise->frames, 0, noise->frames, 0, P, win, fp, prof);
        free(nch);
    } else if (P->noise_mode == DP_NOISE_RANGE) {
        long s0 = (long)(P->noise_t0 * A->rate), s1 = (long)(P->noise_t1 * A->rate);
        if (s0 < 0) s0 = 0;
        if (s1 > A->frames) s1 = A->frames;
        if (s1 - s0 < P->nfft) { if (msg) *msg = "the noise print is shorter than one FFT frame"; return 1; }
        noise_profile(chan, A->frames, s0, s1, 0, P, win, fp, prof);
    } else noise_profile(chan, A->frames, 0, 0, 1, P, win, fp, prof);
    return 0;
}

int dp_process(audio *A, const dp_params *P, const audio *noise, dp_progress_fn cb, void *ctx, const char **msg)
{
    float *win, *chan, *res; fft_plan fp; double *prof; int c, rc = 0; long k;
    const char *e = dp_check(P);
    if (msg) *msg = NULL;
    if (e) { if (msg) *msg = e; return 1; }
    if (P->noise_mode == DP_NOISE_FILE && (!noise || noise->frames <= 0)) { if (msg) *msg = "no noise recording"; return 1; }
    win = malloc(sizeof(float) * P->nfft);
    dp_make_window(P->window, P->nfft, win);
    fp = fft_make(P->nfft);
    prof = malloc(sizeof(double) * (P->nfft / 2 + 1));
    chan = malloc(sizeof(float) * (A->frames > 0 ? A->frames : 1));
    res = malloc(sizeof(float) * (A->frames > 0 ? A->frames : 1));
    for (c = 0; c < A->channels && rc == 0; c++) {
        prog pr = { cb, ctx, (double)c / A->channels, 1.0 / A->channels };
        for (k = 0; k < A->frames; k++) chan[k] = A->data[k * A->channels + c];
        if ((rc = profile_for(A, chan, c, P, noise, win, &fp, prof, msg))) break;
        if ((rc = denoise_channel(chan, A->frames, prof, P, win, &fp, res, A->rate, &pr))) break;
        for (k = 0; k < A->frames; k++) A->data[k * A->channels + c] = res[k];
    }
    if (rc == 0 && cb) cb(ctx, 1.0);
    free(chan); free(res); free(prof); free(win); fft_free(&fp);
    return rc;
}

void dp_noise_print(const audio *A, int channel, const dp_params *P, const audio *noise, double *prof)
{
    float *win = malloc(sizeof(float) * P->nfft), *chan = malloc(sizeof(float) * (A->frames > 0 ? A->frames : 1));
    fft_plan fp = fft_make(P->nfft); long k;
    dp_make_window(P->window, P->nfft, win);
    for (k = 0; k < A->frames; k++) chan[k] = A->data[k * A->channels + channel];
    if (profile_for(A, chan, channel, P, noise, win, &fp, prof, NULL)) memset(prof, 0, sizeof(double) * (P->nfft / 2 + 1));
    free(win); free(chan); fft_free(&fp);
}

void dp_avg_spectrum(const audio *A, long f0, long f1, int nfft, int window, double *out)
{
    int B = nfft / 2 + 1, i, c; long pos, cnt = 0;
    float *win = malloc(sizeof(float) * nfft), *x = malloc(sizeof(float) * nfft);
    cpx *buf = malloc(sizeof(cpx) * nfft); double *pw = malloc(sizeof(double) * B);
    fft_plan fp = fft_make(nfft);
    dp_make_window(window, nfft, win);
    memset(out, 0, sizeof(double) * B);
    if (f0 < 0) f0 = 0;
    if (f1 > A->frames) f1 = A->frames;
    for (pos = f0; pos + nfft <= f1 || (cnt == 0 && pos < f1); pos += nfft / 4) {
        for (c = 0; c < A->channels; c++) {
            for (i = 0; i < nfft; i++) { long k = pos + i; x[i] = k < A->frames ? A->data[k * A->channels + c] : 0.f; }
            frame_power(x, nfft, 0, win, nfft, buf, &fp, pw);
            for (i = 0; i < B; i++) out[i] += pw[i];
            cnt++;
        }
    }
    if (cnt) for (i = 0; i < B; i++) out[i] /= cnt;
    free(win); free(x); free(buf); free(pw); fft_free(&fp);
}

long dp_find_quiet(const audio *A, long len)
{
    long step = A->rate / 100, nb, b, best = 0, i; double *e, run = 0, bestv = -1; int c, w;
    if (step < 1) step = 1;
    if (len >= A->frames) return 0;
    nb = A->frames / step;
    w = (int)(len / step); if (w < 1) w = 1;
    e = calloc(nb + 1, sizeof(double));
    for (b = 0; b < nb; b++) for (i = b * step; i < (b + 1) * step; i++) for (c = 0; c < A->channels; c++) {
        double v = A->data[i * A->channels + c]; e[b] += v * v;
    }
    for (b = 0; b < nb; b++) {
        run += e[b];
        if (b >= w) run -= e[b - w];
        if (b >= w - 1 && (bestv < 0 || run < bestv)) { bestv = run; best = (b - w + 1) * step; }
    }
    free(e);
    if (best + len > A->frames) best = A->frames - len;
    return best < 0 ? 0 : best;
}
