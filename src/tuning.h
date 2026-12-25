/* tuning.h - defaults fitted to measurements of the reference denoiser (see docs/FINDINGS.md) */
#ifndef TUNING_H
#define TUNING_H
#define THR_AT_0    1.0   /* threshold above the noise profile (dB) at sensitivity 0   */
#define THR_AT_50  14.0   /* ... at sensitivity 50 (default)                           */
#define THR_AT_100 30.0   /* ... at sensitivity 100                                    */
#define DEF_KNEE    3.0   /* dB, logistic soft knee of the gain curve                  */
#define DEF_ATT    40.0   /* ms, look-ahead (backward) attack smoothing of the gain    */
#define DEF_REL    45.0   /* ms, release smoothing of the gain                         */
#define DEF_FS      2     /* +- bins of gain smoothing over frequency                  */
#define DEF_SPIKE   0.8   /* one-frame peak damping (previous-frame mix)               */
#endif
