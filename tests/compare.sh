#!/bin/sh
# compare.sh BIN : run denoiseprint with settings matching each ACL2016 run, analyse both, print a table
T=$(cd "$(dirname "$0")" && pwd); B=${1:-$T/../denoiseprint}
# needs: sig/ (python3 gen.py sig && python3 comp.py sig), rec/ with the reference denoiser outputs
# (Wm12.wav etc., not included), and PY = a python3 with numpy
cd "$T" || exit 1; mkdir -p mine
run() { # name acl_file mine_args input noiseprint
  $B -b 16 -N sig/$5 $3 sig/$4 mine/$1.wav >/dev/null 2>&1 || echo "FAIL $1"
  for w in acl:rec/$2.wav mine:mine/$1.wav; do
    lab=${w%%:*}; f=${w#*:}
    ${PY:-python3} ana.py sig $f "$1 $lab" $T/sig/$4 2>/dev/null | ${PY:-python3} row.py 2>/dev/null
  done
}
run red12_sens50 Wm12 "-r 12 -s 50" X_noisy.wav A_noiseprint.wav
run red24_sens50 Wm24 "-r 24 -s 50" X_noisy.wav A_noiseprint.wav
run red40_sens50 Wm40 "-r 58 -s 50" X_noisy.wav A_noiseprint.wav
run red12_sens0 Wm12_dh0 "-r 12 -s 0" X_noisy.wav A_noiseprint.wav
run red12_sens100 Wm12_dh100 "-r 12 -s 100" X_noisy.wav A_noiseprint.wav
run red12_fft4096 Wm12_4096 "-r 12 -s 50 -f 4096" X_noisy.wav A_noiseprint.wav
run pink_red12 Pm12 "-r 12 -s 50" P_noisy.wav P_noiseprint.wav
