# What MAGIX Audio Cleaning Lab 2016's DeNoiser does

Measured on 2026-12-20. I read ACL2016's own files (static reading of strings, exports, imports and preset files, no disassembly) and ran the real program under Wine on Linux with synthetic test files, exporting the DeNoiser's output as WAV. No MAGIX code or files are part of this repository.

**Observed** is what the files or measurements show directly. **Inferred** is my reading of it.

## 1. From the program's files

Observed:
- The DeNoiser lives in `DspDll/DSP_DLL_08_vc12.dll`. Its classes are `CDenoiserModule`, `CVirtualDenoiser`, `CAENoisePrint`, `CCompoundDenoisDehiss` (the DeNoiser and DeHisser in one module), `CAEAnalyse_DenoiseParaDetection` (automatic parameter detection) and `CDlgNoisePrintWizard`. The copyright line is "MAGIX Software GmbH 2015". The DLL exports only `DspDllMain` and `FilterDspDllMsg` (MAGIX's plug-in message interface).
- The FFT comes from Intel IPP 6 in `samsig60_04.dll`: `ippsFFTInitAlloc_R_32f`, `ippsFFTFwd_RToCCS_32f_I`, `ippsFFTInv_CCSToR_32f_I`, `ippsPowerSpectr_32fc`, `ippsSqrt_32f_I`. No other DSP vendor is named anywhere.
- The interface strings are: "Noise Reduction" and "Noise Level" (two knobs); "Artifact Suppression" with "Smooth Attack", "Smooth Release", "Static Smooth" and "Transient sustain."; "Adaptive Noise Level Correction"; "Damp Tonal Noise Maximal"; "De-Rumble"; "Inverse" (output only the removed part); "Overlap:" with Low (50 %), Medium (66 %), High (75 %), Very High (87.5 %), "Low (50 %) and smoothed" and "Low (50 %) and strong smoothed"; windows Hamming, Hamming quick, Blackman quick; audio types Default, Speech, Solo instrument, Orchestra, High.
- Preset format, from `fx-preset/DeNoiser/000#Default.MXDN` with min and max values:
  - `mix` 0–40, default 12
  - `strenghtdehiss` 0–100, default 50
  - `sizefftfilter` 128–16384, default 2048 (presets use 2048 or 4096)
  - `modefftfilter` 1–16, presets use 2 and 11
  - `NoisePrintFFTSize` 128–16384, default 2048
  - `Length` (noise print length) 500–10000 ms, default 2500
  - `StrenghtAdaptive` −25 to +25
  - `HumNoiseRatio` 0–100
  - `AudioType` −1 to 3
  - flags `AdaptiveThresholdFlag`, `SubBassFilterFlag`, `CamcorderNoiseFlag`, `RemovedNoiseFlag`, `FlagDirectMode`, `WorkQuality`
  - `NoiseSample=<name>`, which names a noise print WAV in `fx-preset/NoisePrintSamples/`
- The `.NRD` files are the same settings in an INI `[Denoiser]` section, including `SmoothAttack=1`, `SmoothRelease=10`, `SmoothStatic=1` and `KeepTransients=0`. The `.NRDW` files and the built-in noise prints are plain PCM WAV recordings of the noise.

## 2. Measurements

Setup:
- 44.1 kHz, 16-bit stereo (same signal on both channels), 28 s long.
- 0–4 s: white noise only, −40 dBFS RMS.
- 4–12 s: 24 steady tones at bin-centred frequencies from 300 Hz to 12 kHz, each at a different SNR from −12 to +34 dB. SNR here means per 2048-point Hann bin.
- 12–20 s: 1 kHz bursts at +20 dB (0.5 s on, 0.5 s off) and short 3 kHz bursts (50 ms).
- 20–28 s: a synthetic voiced, speech-like signal, +15.6 dB SNR overall.
- The noise print was a separate 3 s white noise file with the same level, loaded as the preset's `NoiseSample`. I made custom presets and exported with File > Export audio > Wave. There was a pink-noise version as well.
- Analysis and test scripts are in `tests/`.

Observed:

| Setting (mix, strenghtdehiss) | Noise-only output | Residual-noise kurtosis* | Tone gain at +12 / +16 / +20 / +26 / +34 dB SNR |
|---|---|---|---|
| 0, 50  | 0.0 dB (unchanged) | 1.99 | 0 / 0 / 0 / 0 / 0 |
| 12, 50 | −12.0 dB in every band | 1.99 | −9.2 / −6.2 / −3.3 / −1.7 / −0.8 |
| 24, 50 | −24.0 dB | 1.99 | −14.8 / −8.9 / −4.4 / −2.2 / −0.9 |
| 40, 50 | −52 to −59 dB per band (above 20 kHz only −26 dB) | 2.58 | −17.7 / −10.0 / −4.8 / −2.4 / −1.0 |
| 12, 0  | −3.6 dB | 2.38 | −1.3 / −0.9 / −0.5 / −0.3 / −0.1 |
| 12, 100 | −12.0 dB | 1.99 | everything up to +30 dB at −12; −6.2 at +32 |

\* Kurtosis of the residual noise power over time and frequency: 2.0 means it is still smooth Gaussian noise, and higher values mean isolated peaks ("musical noise"). The input is 1.99.

- Pink noise with mix 12 gave −12.0 dB in every band from 44 Hz to 20 kHz, so the noise print is used per frequency bin. Below about 40 Hz it removes less.
- FFT size 4096 instead of 2048 shifts the tone curve by about 3 dB (−6.4 at +12 dB instead of −9.2), which matches a per-bin SNR. It also roughly doubles the pre-echo.
- `modefftfilter` 2 and 11 gave bit-identical results on this material.
- Time behaviour at 1 kHz, +20 dB, mix 12: the gain drops by −4.7, −7.1, −8.0, −9.9 and −11 dB at 20, 30, 50, 90 and 130 ms after the tone stops, and reaches −12 after about 250 ms. Before an onset the output already rises 40–70 ms early: −9.2 dB at 60 ms before, −4 dB at 40 ms before.
- Measured SNR, mix 12, strenghtdehiss 50: tones 10.0 → 14.9 dB, speech 15.6 → 21.0 dB.

Inferred:
- `mix` is the **noise reduction depth in dB**: a spectral floor at −mix dB, at least up to 24. The top of the scale (40) gives about −58 dB, so the mapping is not linear near the end, or 40 is a "maximum" setting. The noise-only output is the input scaled exactly to the floor, so no musical noise at normal settings.
- `strenghtdehiss` is **the threshold, i.e. the "Noise Level" knob**, not a separate de-hiss stage. It sets how far above the noise print a bin must be before it passes: about +1 dB at 0, +14 dB at 50 and +30 dB at 100, per 2048-point bin.
- The gain rule is a soft threshold on the per-bin a-posteriori SNR (|X|² over the noise-print power), going from the floor to unity over roughly 10 dB. That is spectral subtraction with over-subtraction and a floor (Boll; Berouti et al.), not a Wiener filter with a decision-directed a-priori SNR. The slow approach to 0 dB at high SNR (still −0.8 dB at +34 dB) points to the gain being smoothed across neighbouring frequency bins.
- Time smoothing: release of roughly 40–50 ms (one-pole on the linear gain), and a non-causal "attack". The gain opens before onsets, which an offline effect can do by smoothing backwards in time or by looking ahead about one frame. This is probably the Smooth Attack and Smooth Release in the presets.
- Default analysis: FFT 2048 with Hann-like windows and 75 % overlap. This fits the pre-echo length and the "High (75 %)" option, but which overlap the preset modes map to is not certain.

Not measured: the adaptive noise level option, the tonal or hum mode, Transient sustain, Static Smooth, the audio types, and the automatic noise-print finder (`NoiseSampleFinder`, "Search up to max. %d dB").
