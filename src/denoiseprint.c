/*
 * denoiseprint - command-line front end of the noise-print spectral denoiser.
 * The engine is in dp_core.c and is shared with the Hushprint app, so both give the same output.
 *
 * Copyright (C) 2026 the Hushprint authors. AGPL-3.0 licence, see LICENSE.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "audio_io.h"
#include "dp_core.h"
#include "tuning.h"

#define VERSION "1.1.0"

static void usage(void)
{
    fprintf(stderr,
"denoiseprint " VERSION " - noise-print spectral denoiser\n\n"
"usage: denoiseprint [options] INPUT OUTPUT.wav\n\n"
"  INPUT is a WAV file (16/24/32-bit PCM or 32-bit float); on macOS also mp3, m4a/aac,\n"
"  aiff, flac, caf and anything else Core Audio can read. OUTPUT is always WAV.\n\n"
"noise print (pick one; default: automatic estimate from the quietest frames)\n"
"  -n, --noise START-END     seconds of noise-only audio in INPUT, e.g. 0-1.5\n"
"  -N, --noise-file FILE     a separate recording of the noise only\n"
"  -a, --auto                estimate the noise automatically (default)\n\n"
"strength\n"
"  -r, --reduction DB        how far noise is pushed down, in dB (default 12, 0..60)\n"
"  -k, --knob 0-40           the same as a \"Noise Reduction\" knob setting (0..24 = dB, 40 = 58 dB)\n"
"  -s, --sensitivity 0-100   how much is treated as noise (default 50; higher removes more,\n"
"                            and eats into quiet sound)\n\n"
"fine tuning\n"
"  -f, --fft 1024|2048|4096|8192   frame size (default 2048; larger = finer frequency, more smear)\n"
"      --overlap 50|66|75|87.5     frame overlap in %% (default 75)\n"
"      --window hann|hamming|blackman  analysis/synthesis window (default hann)\n"
"      --attack MS           look-ahead attack time (default %d)\n"
"      --release MS          release time (default %d)\n"
"      --smooth BINS         gain smoothing over frequency, +- bins (default %d)\n"
"      --knee DB             softness of the threshold (default %.1f)\n"
"      --spike 0-0.9         damping of one-frame noise peaks (\"musical noise\", default %.1f)\n"
"      --dehiss HZ           hiss mode: only work above HZ (e.g. 4000)\n"
"      --inverse             write only the removed noise (to check what is taken out)\n"
"  -b, --bits 16|24|32f      output sample format (default: 24)\n"
"  -v, --verbose\n"
"  -h, --help, --version\n",
        (int)DEF_ATT, (int)DEF_REL, DEF_FS, DEF_KNEE, DEF_SPIKE);
}

static int progress(void *ctx, double f) { (void)ctx; fprintf(stderr, "\r%3.0f %%", f * 100); if (f >= 1) fprintf(stderr, "\n"); return 0; }

int main(int argc, char **argv)
{
    dp_params P; const char *in = NULL, *out = NULL, *noise_file = NULL, *msg = NULL; int bits = 24, i, rc, verbose = 0;
    audio A, NA;
    dp_defaults(&P);
    for (i = 1; i < argc; i++) {
        const char *a = argv[i];
#define NEXT (i + 1 < argc ? argv[++i] : (fprintf(stderr, "missing value for %s\n", a), exit(2), ""))
        if (!strcmp(a, "-h") || !strcmp(a, "--help")) { usage(); return 0; }
        else if (!strcmp(a, "--version")) { printf("denoiseprint %s\n", VERSION); return 0; }
        else if (!strcmp(a, "-n") || !strcmp(a, "--noise")) {
            const char *v = NEXT; if (sscanf(v, "%lf-%lf", &P.noise_t0, &P.noise_t1) != 2 || P.noise_t1 <= P.noise_t0) { fprintf(stderr, "bad --noise range '%s' (use START-END in seconds)\n", v); return 2; }
            P.noise_mode = DP_NOISE_RANGE;
        }
        else if (!strcmp(a, "-N") || !strcmp(a, "--noise-file")) { noise_file = NEXT; P.noise_mode = DP_NOISE_FILE; }
        else if (!strcmp(a, "-a") || !strcmp(a, "--auto")) P.noise_mode = DP_NOISE_AUTO;
        else if (!strcmp(a, "-r") || !strcmp(a, "--reduction")) P.reduction_db = atof(NEXT);
        else if (!strcmp(a, "-k") || !strcmp(a, "--knob")) P.reduction_db = dp_knob_to_db(atof(NEXT));
        else if (!strcmp(a, "-s") || !strcmp(a, "--sensitivity")) P.sensitivity = atof(NEXT);
        else if (!strcmp(a, "-f") || !strcmp(a, "--fft")) P.nfft = atoi(NEXT);
        else if (!strcmp(a, "--overlap")) {
            double o = atof(NEXT);
            P.ovl = o < 58 ? 2 : o < 70 ? 3 : o < 80 ? 4 : 8;
        }
        else if (!strcmp(a, "--window")) {
            const char *v = NEXT;
            if (!strcmp(v, "hann")) P.window = DP_WIN_HANN; else if (!strcmp(v, "hamming")) P.window = DP_WIN_HAMMING;
            else if (!strcmp(v, "blackman")) P.window = DP_WIN_BLACKMAN; else { fprintf(stderr, "--window must be hann, hamming or blackman\n"); return 2; }
        }
        else if (!strcmp(a, "--attack")) P.attack_ms = atof(NEXT);
        else if (!strcmp(a, "--release")) P.release_ms = atof(NEXT);
        else if (!strcmp(a, "--smooth")) P.fsmooth = atoi(NEXT);
        else if (!strcmp(a, "--knee")) P.knee_db = atof(NEXT);
        else if (!strcmp(a, "--spike")) P.spike = atof(NEXT);
        else if (!strcmp(a, "--dehiss")) P.dehiss_hz = atof(NEXT);
        else if (!strcmp(a, "--inverse")) P.inverse = 1;
        else if (!strcmp(a, "-b") || !strcmp(a, "--bits")) { const char *v = NEXT; bits = !strcmp(v, "32f") ? 32 : atoi(v); }
        else if (!strcmp(a, "-v") || !strcmp(a, "--verbose")) verbose = 1;
        else if (a[0] == '-' && a[1]) { fprintf(stderr, "unknown option %s (see --help)\n", a); return 2; }
        else if (!in) in = a; else if (!out) out = a; else { fprintf(stderr, "too many arguments\n"); return 2; }
    }
    if (!in || !out) { usage(); return 2; }
    if ((msg = dp_check(&P))) { fprintf(stderr, "%s\n", msg); return 2; }
    if (P.knee_db <= 0) P.knee_db = 0.1;
    if (bits != 16 && bits != 24 && bits != 32) { fprintf(stderr, "--bits must be 16, 24 or 32f\n"); return 2; }
    if (audio_read(in, &A)) return 1;
    if (noise_file && audio_read(noise_file, &NA)) return 1;
    if (noise_file && NA.rate != A.rate) fprintf(stderr, "warning: noise file sample rate %d differs from input %d\n", NA.rate, A.rate);
    if (verbose) fprintf(stderr, "%s: %ld frames, %d ch, %d Hz; fft %d, overlap 1/%d, reduction %.1f dB, sensitivity %.0f (threshold %+.1f dB)\n",
                         in, A.frames, A.channels, A.rate, P.nfft, P.ovl, P.reduction_db, P.sensitivity, dp_threshold_db(P.sensitivity));
    rc = dp_process(&A, &P, noise_file ? &NA : NULL, verbose ? progress : NULL, NULL, &msg);
    if (rc) { fprintf(stderr, "%s\n", msg ? msg : "failed"); return 2; }
    if (audio_write_wav(out, &A, bits)) return 1;
    if (verbose) fprintf(stderr, "wrote %s\n", out);
    return 0;
}
