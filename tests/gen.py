#!/usr/bin/env python3
"""Synthetic test signals for denoiser black-box measurement (44.1 kHz, 16-bit stereo, same L/R)."""
import numpy as np, wave, sys, os, json
SR = 44100
rng = np.random.default_rng(1234)
out = sys.argv[1]
os.makedirs(out, exist_ok=True)

def wr(name, x):
    x = np.clip(x, -1, 1)
    s = (x * 32767).astype('<i2')
    st = np.stack([s, s], 1).ravel()
    with wave.open(os.path.join(out, name), 'wb') as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(st.tobytes())

def white(n, rms):
    return rng.standard_normal(n) * rms

def pink(n, rms):
    f = np.fft.rfftfreq(n, 1 / SR); X = np.fft.rfft(rng.standard_normal(n))
    f[0] = f[1]; X /= np.sqrt(f); x = np.fft.irfft(X, n)
    return x / np.sqrt(np.mean(x ** 2)) * rms

meta = {}
# A: noise-only 4 s, then noise + 24 steady tones at stepped per-bin SNR, 8 s.
# Noise white rms 0.01 (-40 dBFS). Per-bin noise power with N-pt FFT; tone SNR quoted vs noise
# level in a 2048 Hann bin: noise per bin power ~ rms^2 * sum(w^2); tone power ~ (A/2)^2 (sum w)^2.
N = 2048; w = np.hanning(N); nb = 0.01 ** 2 * np.sum(w ** 2); tb = (np.sum(w) / 2) ** 2
freqs = np.round(np.geomspace(300, 12000, 24) / (SR / N)) * (SR / N) + 0.5 * 0  # bin-centred
snrs = np.linspace(-12, 34, 24)
rng2 = np.random.default_rng(7); order = rng2.permutation(24)  # decorrelate freq and snr
amps = []
t = np.arange(8 * SR) / SR
sig = np.zeros_like(t)
for i, f in enumerate(freqs):
    snr = snrs[order[i]]; A = np.sqrt(nb * 10 ** (snr / 10) / tb) * 2 / 2 * 2  # amplitude
    A = 2 * np.sqrt(nb * 10 ** (snr / 10)) / np.sum(w)
    amps.append(A); sig += A * np.sin(2 * np.pi * f * t + rng2.uniform(0, 6.28))
x = np.concatenate([white(4 * SR, 0.01), sig + white(8 * SR, 0.01)])
wr('A_white_tones.wav', x)
meta['A'] = dict(freqs=freqs.tolist(), snr_db=[float(snrs[order[i]]) for i in range(24)], amps=amps, noise_rms=0.01, tones_start_s=4)
wr('A_noiseprint.wav', white(3 * SR, 0.01))

# B: pink noise, same layout
bsig = sig.copy()
x = np.concatenate([pink(4 * SR, 0.01), bsig + pink(8 * SR, 0.01)])
wr('B_pink_tones.wav', x)

# C: tone bursts for time constants: noise-only 4 s, then 1 kHz bursts 0.5 s on / 0.5 s off at +20 dB bin SNR
# plus 3 kHz burst 50 ms on / 450 ms off (transient).
t = np.arange(8 * SR) / SR
A1 = 2 * np.sqrt(nb * 10 ** (20 / 10)) / np.sum(w)
f1 = round(1000 / (SR / N)) * SR / N
g1 = ((t % 1.0) < 0.5).astype(float)
f3 = round(3000 / (SR / N)) * SR / N
g3 = ((t % 0.5) < 0.05).astype(float)
c = A1 * g1 * np.sin(2 * np.pi * f1 * t) + A1 * g3 * np.sin(2 * np.pi * f3 * t)
x = np.concatenate([white(4 * SR, 0.01), c + white(8 * SR, 0.01)])
wr('C_bursts.wav', x)
meta['C'] = dict(f1=f1, f3=f3, A=A1)

# D: speech-like: harmonic vowel sequence with syllabic AM (3-5 Hz), pitch glide, formant shaping, + white noise.
t = np.arange(8 * SR) / SR
f0 = 140 + 30 * np.sin(2 * np.pi * 0.4 * t)
ph = 2 * np.pi * np.cumsum(f0) / SR
v = np.zeros_like(t)
formants = [(700, 1200, 2600), (300, 2200, 3000), (500, 900, 2400)]
seg = (t * 2.5).astype(int) % 3
for k in range(1, 60):
    fk = k * f0
    gain = np.zeros_like(t)
    for si, F in enumerate(formants):
        m = seg == si
        gk = sum(np.exp(-0.5 * ((fk[m] - Fi) / 120) ** 2) for Fi in F) + 0.05
        gain[m] = gk
    v += gain / k ** 0.5 * np.sin(k * ph)
env = np.clip(np.sin(2 * np.pi * 2.0 * t), 0, None) ** 0.7
v = v * env
v = v / np.sqrt(np.mean(v ** 2)) * 0.06   # ~ +15.6 dB vs noise rms 0.01
wr('D_speech_clean.wav', np.concatenate([np.zeros(4 * SR), v]))
x = np.concatenate([white(4 * SR, 0.01), v + white(8 * SR, 0.01)])
wr('D_speech_noisy.wav', x)
# exact clean refs for A
wr('A_clean.wav', np.concatenate([np.zeros(4 * SR), sig]))
json.dump(meta, open(os.path.join(out, 'meta.json'), 'w'), indent=1)
print('ok')
