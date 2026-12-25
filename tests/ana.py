#!/usr/bin/env python3
"""Analyse a denoiser output against the composite test file.
usage: ana.py SIGDIR OUT.wav [label]
Aligns OUT to X_noisy by cross-correlation, then reports:
 - noise-only attenuation (dB) in 0-4 s, and spectrum of residual
 - per-tone gain vs input bin SNR for section A (4-12 s)
 - burst envelope at 1 kHz in section C (12-20 s): attack/release times
 - SNR (segmental + global) for A and D vs clean reference; residual-noise spectral variance (musical noise index)
"""
import numpy as np, wave, sys, json
SR = 44100
def rd(p):
    with wave.open(p) as w:
        n = w.getnchannels(); sw = w.getsampwidth(); fr = w.getframerate()
        b = w.readframes(w.getnframes())
    if sw == 2: x = np.frombuffer(b, '<i2') / 32768.0
    elif sw == 4: x = np.frombuffer(b, '<f4').astype(float)
    elif sw == 3:
        a = np.frombuffer(b, np.uint8).reshape(-1, 3); x = ((a[:, 0].astype(np.int32) | (a[:, 1].astype(np.int32) << 8) | (a[:, 2].astype(np.int32) << 16)) << 8 >> 8) / 8388608.0
    x = x.reshape(-1, n)
    return x[:, 0], fr
d, outp = sys.argv[1], sys.argv[2]
lab = sys.argv[3] if len(sys.argv) > 3 else outp
noisy, _ = rd(f'{d}/X_noisy.wav'); clean, _ = rd(f'{d}/X_clean.wav')
if len(sys.argv) > 4: noisy, _ = rd(sys.argv[4])
y, fr = rd(outp)
# align: use 1 s of section D/A envelope correlation via FFT
L = len(noisy)
def xcorr_lag(a, b):
    n = 1 << int(np.ceil(np.log2(len(a) + len(b))))
    c = np.fft.irfft(np.fft.rfft(a, n) * np.conj(np.fft.rfft(b, n)), n)
    k = int(np.argmax(c)); return k if k < n // 2 else k - n
ref = noisy[4 * SR:28 * SR]
lag = xcorr_lag(y[: len(y)], np.concatenate([np.zeros(4 * SR), ref]))
y = y[lag:] if lag >= 0 else np.concatenate([np.zeros(-lag), y])
y = np.concatenate([y, np.zeros(max(0, L - len(y)))])[:L]
res = {'label': lab, 'lag_samples': lag}
def db(p): return 10 * np.log10(np.maximum(p, 1e-30))
# overall gain check on a high-SNR region: D section voiced portion
# noise-only attenuation 0.5-3.5 s
seg = slice(int(0.5 * SR), int(3.5 * SR))
res['noise_only_atten_db'] = float(db(np.mean(y[seg] ** 2)) - db(np.mean(noisy[seg] ** 2)))
# residual noise spectrum in noise-only, 2048 Hann frames
N = 2048; w = np.hanning(N)
def stft(x, hop=512):
    nf = (len(x) - N) // hop + 1
    idx = np.arange(N)[None, :] + hop * np.arange(nf)[:, None]
    return np.fft.rfft(x[idx] * w, axis=1)
Yn = np.abs(stft(y[seg])) ** 2; Xn = np.abs(stft(noisy[seg])) ** 2
f = np.fft.rfftfreq(N, 1 / SR)
bands = [(100, 300), (300, 1000), (1000, 3000), (3000, 8000), (8000, 16000), (16000, 20000)]
res['noise_atten_by_band_db'] = {f'{a}-{b}': float(db(Yn[:, (f >= a) & (f < b)].mean()) - db(Xn[:, (f >= a) & (f < b)].mean())) for a, b in bands}
# musical noise index: std over time-frequency of residual noise in dB (higher = more isolated peaks), plus kurtosis
m = (f > 200) & (f < 16000)
R = Yn[:, m]; Rn = R / np.maximum(R.mean(0, keepdims=True), 1e-30)
res['resid_kurtosis'] = float(np.mean(Rn ** 2) / np.mean(Rn) ** 2)   # 2.0 for Gaussian noise (exp-dist power)
Xr = Xn[:, m] / Xn[:, m].mean(0, keepdims=True); res['input_kurtosis'] = float(np.mean(Xr ** 2) / np.mean(Xr) ** 2)
# A: tone gains
meta = json.load(open(f'{d}/meta.json'))
segA = slice(int(6 * SR), int(11.5 * SR))  # skip first 2 s of A (adaptation)
YA = np.abs(stft(y[segA])) ** 2; XA = np.abs(stft(noisy[segA])) ** 2; CA = np.abs(stft(clean[segA])) ** 2
tones = []
for fr_, snr in zip(meta['A']['freqs'], meta['A']['snr_db']):
    k = int(round(fr_ / (SR / N)))
    g = db(YA[:, k].mean()) - db(XA[:, k].mean())
    gc = db(YA[:, k].mean()) - db(CA[:, k].mean())
    tones.append((round(fr_), round(snr, 1), round(float(g), 2), round(float(gc), 2)))
res['tones_freq_snr_gainVsNoisy_gainVsClean'] = sorted(tones, key=lambda t: t[1])
# between-tone noise attenuation during A (bins far from tones)
tb = set()
for fr_ in meta['A']['freqs']:
    k = int(round(fr_ / (SR / N))); tb.update(range(k - 4, k + 5))
far = np.array([i for i in range(20, 700) if i not in tb])
res['A_between_tone_atten_db'] = float(db(YA[:, far].mean()) - db(XA[:, far].mean()))
# C: 1 kHz envelope with 256-sample hop narrowband (Goertzel-like: band-pass via STFT N=1024)
Nc = 1024; wc = np.hanning(Nc); hop = 64
xC = y[12 * SR:20 * SR]; nf = (len(xC) - Nc) // hop
idx = np.arange(Nc)[None, :] + hop * np.arange(nf)[:, None]
k1 = int(round(meta['C']['f1'] / (SR / Nc)))
env = db(np.abs(np.fft.rfft(xC[idx] * wc, axis=1)[:, k1]) ** 2)
xCn = noisy[12 * SR:20 * SR]; envn = db(np.abs(np.fft.rfft(xCn[idx] * wc, axis=1)[:, k1]) ** 2)
t = (np.arange(nf) * hop + Nc / 2) / SR
# fold over the 1 s period (skip first period)
ph = t % 1.0; sel = t > 1.0
bins = np.linspace(0, 1, 101)
fold = [float(np.mean(env[sel & (ph >= bins[i]) & (ph < bins[i + 1])])) for i in range(100)]
foldn = [float(np.mean(envn[sel & (ph >= bins[i]) & (ph < bins[i + 1])])) for i in range(100)]
res['C_1k_env_out_db_per10ms'] = [round(v, 1) for v in fold]
res['C_1k_env_in_db_per10ms'] = [round(v, 1) for v in foldn]
# SNR: output vs clean (after least-squares scale) for A and D sections
def snr(c, z):
    return float(db(np.sum(c ** 2)) - db(np.sum((z - c) ** 2)))
for name, s in (('A', slice(5 * SR, 12 * SR)), ('D', slice(20 * SR, 28 * SR)), ('C', slice(13 * SR, 20 * SR))):
    res[f'{name}_snr_in_db'] = snr(clean[s], noisy[s]); res[f'{name}_snr_out_db'] = snr(clean[s], y[s])
    # segmental SNR (20 ms frames, clipped -10..35) only over frames with clean energy
    fl = 882; c = clean[s]; z = y[s]; zn = noisy[s]; nfr = len(c) // fl
    cs = c[:nfr * fl].reshape(nfr, fl); zs = z[:nfr * fl].reshape(nfr, fl); zns = zn[:nfr * fl].reshape(nfr, fl)
    act = (cs ** 2).mean(1) > 1e-6
    sg = np.clip(db((cs ** 2).sum(1)) - db(((zs - cs) ** 2).sum(1)), -10, 35)[act].mean()
    sgi = np.clip(db((cs ** 2).sum(1)) - db(((zns - cs) ** 2).sum(1)), -10, 35)[act].mean()
    res[f'{name}_segsnr_in_db'] = float(sgi); res[f'{name}_segsnr_out_db'] = float(sg)
# Speech-band log-spectral distance D: output vs clean, active frames
YD = np.abs(stft(y[20 * SR:28 * SR])) ** 2; CD = np.abs(stft(clean[20 * SR:28 * SR])) ** 2
act = CD.sum(1) > np.percentile(CD.sum(1), 40)
mm = (f > 100) & (f < 6000)
res['D_LSD_db'] = float(np.sqrt(np.mean((db(YD[act][:, mm] + 1e-10) - db(CD[act][:, mm] + 1e-10)) ** 2)))
json.dump(res, sys.stdout, indent=None)
print()
