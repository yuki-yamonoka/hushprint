# Hushprint

Download: the dmg is in the [latest release](https://github.com/yuki-yamonoka/hushprint/releases/latest), and also at [skoland.tech/software/hushprint](https://skoland.tech/software/hushprint/). Installed copies update themselves from the `updates` release, which holds the update feed (`appcast.xml`).

**Hushprint** is a Mac app (Apple silicon and Intel, macOS 12 or later) for removing steady noise such as hiss, hum, fan and room noise from a recording. Its command-line tool (the `denoiseprint` command) is the same engine. Both use one shared C core (`src/dp_core.c`), so with the same settings they write byte-identical files.

## Hushprint (the app)

1. **Open** an audio file (wav, mp3, m4a/AAC, aiff, flac, caf; decoded by macOS itself) or drop one on the window. The file itself is never changed, and Export refuses to write over it.
2. The **waveform** shows the whole file. The strip on top is an overview: click or drag it to move around. Zoom with **− / + / Fit**, ⌘-scroll or pinch, and pan by scrolling. Drag on the waveform to select. Click to place the playhead, and click or drag the time ruler to scrub.
3. **Noise print:** select a stretch that holds only noise and press **Use selection**, or press **Find noise** to pick the quietest stretch of the chosen length (0.5–10 s, default 2.5 s). The noise print is marked in orange. You can also use **Automatic** (the quietest tenth of the file) or a **separate noise recording**.
4. **Reduction:** **Noise Reduction** runs 0–40 (default 12). From 0 to 24 it equals that many dB; 40 is about 58 dB. **Noise Level** runs 0–100 (default 50) and sets how far above the noise print a sound must be to pass, about +1, +14 and +30 dB at 0, 50 and 100. **De-hiss above** limits the work to frequencies above 2–10 kHz.
5. **Analysis:** FFT size 1024/2048/4096/8192, overlap 50/66/75/87.5 %, window Hann/Hamming/Blackman. The defaults (2048, 75 %, Hann) are the measured, verified setting. **Smoothing:** attack (look-ahead, default 40 ms) and release (default 45 ms).
6. **Listen** (A/B) switches between **Original**, **Cleaned** and **Noise only** (what is being removed), also while playing. **Loop selection** loops the selection. The waveform shows the cleaned result over the original, and the spectrum shows before, after and the noise print for the selection or the visible part.
7. **Export:** WAV 24-bit, 16-bit or 32-bit float, or M4A (AAC 256 kbit/s). There is an option to export only the removed noise.

The preview reprocesses in the background after every change. Playback runs on its own thread: if the Mac's audio output doesn't answer within 5 s, preview playback switches off with a message, and processing and export keep working.

Build: `make app VERSION=1.0.1 BUILD=3` gives `build/Hushprint.app`, universal2 (macOS 12 or later, which Sparkle 2.10 needs; BUILD defaults to the commit count, as in Neutron). `tests/release-mac.sh SRC OUT VERSION BUILD KEYFILE [PREVIOUS]` signs, notarizes, staples, builds the dmg, checks a Finder copy and makes the update archive and `appcast.xml`. `tests/gui-vs-cli.sh APP CLI DIR` exports through the app's own export path and through the command-line tool with the same settings, on both architectures, and compares the files byte for byte. The app has `--hp-*` test steps (open, select, set, export, snapshot, update-check); see `startScript` in `app/main.m`.

Updates work as in Neutron: Sparkle 2.10.0 (`make sparkle` fetches the same archive SwiftPM uses, checksum-pinned), feed URL and EdDSA public key in `app/Info.plist`, automatic checks on, and **Check for Updates…** in the app menu. The feed is the rolling `updates` release of this repository (its URL is baked into every installed copy, so that release must never be removed or renamed): `scripts/publish.sh fetch DIR` gets the newest archives for deltas, `scripts/publish.sh VERSION OUT` uploads the archive, deltas and `appcast.xml` there and the dmg to release `vVERSION`. Update archives are signed with the EdDSA key in 1Password (`op://Yuki/Hushprint Sparkle EdDSA key/credential`), passed to `generate_appcast --ed-key-file`. `tests/update-mac.sh SRC OUT` builds an older copy and checks that it finds, verifies and installs the live release.

# Hushprint command-line tool

A command-line noise remover for macOS on Apple silicon and Intel (one universal binary; it also builds on Linux). You give it a stretch of noise only, a separate noise recording, or let it guess, and it removes that noise from the whole file. It is tuned to behave like the DeNoiser in MAGIX Audio Cleaning Lab 2016, which was measured for this (see [docs/FINDINGS.md](docs/FINDINGS.md)). It is an independent implementation of well-known methods and contains no MAGIX code.

## Usage

```
denoiseprint [options] INPUT OUTPUT.wav
```

INPUT can be a WAV file on any system. On macOS it can also be mp3, m4a/AAC, AIFF, FLAC, CAF, or anything else Core Audio reads. OUTPUT is always WAV (24-bit by default).

```
# noise print from seconds 0 to 1.5 of the same file (best results)
denoiseprint -n 0-1.5 interview.m4a interview-clean.wav

# noise print from a separate recording of the room / tape hiss / fan
denoiseprint -N roomtone.wav take3.wav take3-clean.wav

# automatic noise estimate (quietest 10 % of the file); fine if the file has pauses
denoiseprint lecture.mp3 lecture-clean.wav

# stronger: 20 dB of reduction, slightly more sensitive
denoiseprint -n 0-2 -r 20 -s 60 in.wav out.wav

# hear what is being removed
denoiseprint -n 0-2 --inverse in.wav removed.wav
```

Main options:
- `-r, --reduction DB` sets how far the noise is pushed down, 0–60 dB (default 12). This equals ACL2016's "Noise Reduction" knob from 0 to about 24. ACL's 40 measured about 58 dB.
- `-s, --sensitivity 0–100` sets how much is treated as noise (default 50; ACL's "Noise Level"). Higher removes more noise but starts eating quiet parts of the wanted sound.
- `-f, --fft 1024|2048|4096|8192` sets the frame size (default 2048). Larger gives finer frequency detail with more smearing in time.
- `-k, --knob 0–40` gives the reduction as a "Noise Reduction" knob value, the same scale as the app.
- `--overlap 50|66|75|87.5` and `--window hann|hamming|blackman` set the frame overlap (default 75) and the window (default hann).
- `--dehiss HZ` is hiss mode: only frequencies above HZ are processed (for example `--dehiss 4000`).
- `--inverse` outputs only what was removed.
- `--attack`, `--release`, `--smooth`, `--knee` and `--spike` are fine tuning, see `--help`.
- `-b 16|24|32f` sets the output format.

Each channel is processed separately. The noise print should be noise only, about 0.5–3 s long.

## Method

1. Short-time Fourier transform: periodic Hann window, 2048 samples (46 ms at 44.1 kHz), 75 % overlap, weighted overlap-add with a Hann synthesis window.
2. Noise profile: the mean power of every frequency bin over the noise-print frames. In automatic mode it is the mean over the quietest 10 % of frames.
3. Per bin and frame, the a-posteriori SNR is the frame power (smoothed lightly over neighbouring bins, and with one-frame peaks damped) divided by the noise profile.
4. Gain: a soft threshold, `g = floor + (1 − floor) / (1 + 10^(−(SNR − T)/knee))`. T comes from the sensitivity (about +1, +14 and +30 dB at 0, 50 and 100), knee is 3 dB, and floor is −reduction dB. This is spectral subtraction with over-subtraction and a spectral floor (S. Boll, IEEE ASSP 1979; M. Berouti, R. Schwartz, J. Makhoul, ICASSP 1979). The floor and the smoothing below keep "musical noise" away (O. Cappé, IEEE SAP 1994).
5. Time smoothing of the gain: one-pole release (45 ms) and a backward one-pole attack (40 ms look-ahead), so onsets are not clipped. Then the gain is smoothed over ±2 bins.
6. Inverse FFT and overlap-add.

## How it compares with ACL2016's DeNoiser

The same synthetic test files went through both programs: white noise at −40 dBFS with steady tones at known SNRs, tone bursts, and a speech-like signal, plus a pink-noise version. The noise print was the same file for both, at matching settings.

| Setting | Noise-only output (ACL / mine) | Tones SNR, 10.0 dB in (ACL / mine) | Speech SNR, 15.6 dB in (ACL / mine) | Residual "musical noise" index* (ACL / mine) |
|---|---|---|---|---|
| reduction 12, sensitivity 50 | −12.0 / −12.0 dB | 14.9 / 16.9 | 21.0 / 22.4 | 1.99 / 1.99 |
| reduction 24 | −23.7 / −24.0 dB | 14.0 / 16.9 | 20.4 / 22.3 | 1.99 / 2.01 |
| ACL 40 / mine −r 58 | −35.5 (−58 per band) / −55.0 dB | 13.6 / 16.5 | 20.0 / 22.0 | 2.58 / 3.38 |
| sensitivity 0 | −3.6 / −3.5 dB | 13.1 / 13.1 | 18.5 / 18.5 | 2.38 / 2.91 |
| sensitivity 100 | −12.0 / −12.0 dB | 4.3 / 4.4 | 11.3 / 13.0 | 1.99 / 1.99 |
| FFT 4096 | −12.0 / −12.0 dB | 16.8 / 18.5 | 21.2 / 22.5 | 2.00 / 1.99 |
| pink noise, reduction 12 | −12.0 / −11.8 dB per band | 13.6 / 15.4 | 19.5 / 21.1 | 1.99 / 1.99 |

\* Kurtosis of the residual noise power: 2.0 is smooth noise, and higher values mean isolated chirps.

What is not matched:
- Strong tones lose 0.8–1 dB in ACL and 0.2 dB here, which is part of why the SNR numbers here are slightly higher.
- ACL's output opens 40–70 ms before an onset; this one opens a bit more gradually.
- At ACL's maximum setting (40), ACL leaves smoother residue (index 2.6 against 3.4 here).
- ACL's "Adaptive Noise Level Correction", tonal/hum damping, "Transient sustain", "Static Smooth", audio types and the DeHisser's own algorithm were not measured or reproduced.

## Building

```
make                 # native build (Linux: WAV only)
make universal       # macOS universal2 binary in build/denoiseprint (arm64 + x86_64)
make app             # the Hushprint app, build/Hushprint.app
```

No dependencies beyond the C library. On macOS it also uses AudioToolbox, which ships with the system on both Apple silicon and Intel. The tests in `tests/` need Python 3 with numpy: `gen.py` and `comp.py` make the test files, `ana.py` measures an output, and `compare.sh` runs the comparison table.

Licensed under the GNU Affero General Public License v3.0 (AGPL-3.0), see [LICENSE](LICENSE).
