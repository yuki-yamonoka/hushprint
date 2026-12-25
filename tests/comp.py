#!/usr/bin/env python3
"""Composite test file: 4 s noise only | 8 s A tones | 8 s C bursts | 8 s D speech, continuous white noise rms 0.01.
Also writes the clean reference (same without noise) and the noise itself."""
import numpy as np, wave, sys, os
SR = 44100
d = sys.argv[1]
def rd(p):
    with wave.open(p) as w:
        x = np.frombuffer(w.readframes(w.getnframes()), '<i2').reshape(-1, 2)[:, 0] / 32767.0
    return x
def wr(p, x):
    s = (np.clip(x, -1, 1) * 32767).astype('<i2'); st = np.stack([s, s], 1).ravel()
    with wave.open(p, 'wb') as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(st.tobytes())
A = rd(f'{d}/A_clean.wav')[4 * SR:]
Dc = rd(f'{d}/D_speech_clean.wav')[4 * SR:]
# C clean: rebuild from noisy minus impossible; regenerate deterministically instead
N = 2048; w = np.hanning(N); nb = 0.01 ** 2 * np.sum(w ** 2)
A1 = 2 * np.sqrt(nb * 10 ** 2) / np.sum(w)
t = np.arange(8 * SR) / SR
f1 = round(1000 / (SR / N)) * SR / N; f3 = round(3000 / (SR / N)) * SR / N
C = A1 * ((t % 1.0) < 0.5) * np.sin(2 * np.pi * f1 * t) + A1 * ((t % 0.5) < 0.05) * np.sin(2 * np.pi * f3 * t)
clean = np.concatenate([np.zeros(4 * SR), A, C, Dc])
rng = np.random.default_rng(99)
noise = rng.standard_normal(len(clean)) * 0.01
wr(f'{d}/X_clean.wav', clean); wr(f'{d}/X_noise.wav', noise); wr(f'{d}/X_noisy.wav', clean + noise)
# pink composite
f = np.fft.rfftfreq(len(clean), 1 / SR); Xp = np.fft.rfft(rng.standard_normal(len(clean))); f[0] = f[1]; Xp /= np.sqrt(f)
pn = np.fft.irfft(Xp, len(clean)); pn = pn / np.sqrt(np.mean(pn ** 2)) * 0.01
wr(f'{d}/P_noise.wav', pn); wr(f'{d}/P_noisy.wav', clean + pn)
f = np.fft.rfftfreq(3 * SR, 1 / SR); Xp = np.fft.rfft(rng.standard_normal(3 * SR)); f[0] = f[1]; Xp /= np.sqrt(f)
pp = np.fft.irfft(Xp, 3 * SR); wr(f'{d}/P_noiseprint.wav', pp / np.sqrt(np.mean(pp ** 2)) * 0.01)
print(len(clean) / SR)
