/* dp_core.h - the denoiser itself, shared by the command-line tool and the Hushprint app.
 * Small, stable C interface: fill a dp_params with dp_defaults(), change what you need,
 * call dp_process() on a copy of the audio. Same input + same params = same output, bit for bit,
 * whichever front end calls it. */
#ifndef DP_CORE_H
#define DP_CORE_H
#include "audio_io.h"

enum { DP_WIN_HANN = 0, DP_WIN_HAMMING = 1, DP_WIN_BLACKMAN = 2 };
enum { DP_NOISE_AUTO = 0, DP_NOISE_RANGE = 1, DP_NOISE_FILE = 2 };

typedef struct {
    int nfft;            /* FFT size: 1024, 2048 (default), 4096, 8192 */
    int ovl;             /* frames per window length: 2 = 50 %, 3 = 66 %, 4 = 75 % (default), 8 = 87.5 % */
    double reduction_db; /* depth of the spectral floor, dB (default 12) */
    double sensitivity;  /* 0..100, "Noise Level" (default 50) */
    double knee_db;      /* softness of the threshold */
    double attack_ms, release_ms;
    int fsmooth;         /* +- bins of gain smoothing over frequency */
    int inverse;         /* output only what was removed */
    double dehiss_hz;    /* > 0: only act above this frequency (hiss mode) */
    int window;          /* DP_WIN_* (default Hann) */
    int noise_mode;      /* DP_NOISE_* */
    double noise_t0, noise_t1; /* DP_NOISE_RANGE: seconds */
    double spike;        /* 0..0.9: damping of one-frame noise peaks */
} dp_params;

/* progress: frac 0..1; return nonzero to cancel */
typedef int (*dp_progress_fn)(void *ctx, double frac);

void dp_defaults(dp_params *P);
const char *dp_check(const dp_params *P);            /* NULL if valid, else a message */
double dp_threshold_db(double sensitivity);          /* threshold above the noise print, dB */
double dp_knob_to_db(double knob);                   /* "Noise Reduction" knob 0..40 to dB (0..24 = same, 40 = 58) */
void dp_make_window(int type, int n, float *w);

/* Denoise A in place. noise: the separate noise recording for DP_NOISE_FILE, else NULL.
 * Returns 0 ok, 1 bad parameters / noise range too short (msg set), -1 cancelled. */
int dp_process(audio *A, const dp_params *P, const audio *noise, dp_progress_fn cb, void *ctx, const char **msg);

/* Noise print of one channel (mean power per bin, nfft/2+1 values) as dp_process uses it. */
void dp_noise_print(const audio *A, int channel, const dp_params *P, const audio *noise, double *prof);

/* Mean power spectrum (nfft/2+1 values, 75 % overlap, window DP_WIN_*) of frames [f0, f1) of A, all channels averaged. */
void dp_avg_spectrum(const audio *A, long f0, long f1, int nfft, int window, double *out);

/* Coherent gain of a window: sum of its samples / n (0.5 Hann, 0.54 Hamming, 0.42 Blackman). */
double dp_window_gain(int type);

/* Start frame of the quietest stretch of len frames (RMS over all channels, 10 ms steps). */
long dp_find_quiet(const audio *A, long len);
#endif
