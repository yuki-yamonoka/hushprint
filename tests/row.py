import json,sys
r=json.load(sys.stdin)
t=r["tones_freq_snr_gainVsNoisy_gainVsClean"]; g=" ".join(f"{x[2]:.1f}" for x in t if x[1] in (12,16,20,26,34))
print(f"{r['label']:<20} noise {r['noise_only_atten_db']:6.1f} dB kurt {r['resid_kurtosis']:.2f} | tones SNR {r['A_snr_in_db']:.1f}->{r['A_snr_out_db']:.1f} | speech {r['D_snr_in_db']:.1f}->{r['D_snr_out_db']:.1f} seg {r['D_segsnr_out_db']:.1f} LSD {r['D_LSD_db']:.1f} | bursts {r['C_snr_in_db']:.1f}->{r['C_snr_out_db']:.1f} | tone gain @12/16/20/26/34dB {g}")
