#!/bin/sh
# gui-vs-cli.sh APP CLI DIR : export through the Hushprint app's own export path (driven by its --hp-* test
# steps) and through the denoiseprint command line tool with the same settings, on both architectures,
# and compare the files byte for byte. DIR holds the test inputs. Runs on a Mac in a GUI session.
APP=${1:?app}; CLI=${2:?cli}; D=${3:?dir}
BIN="$APP/Contents/MacOS/Hushprint"
cd "$D" || exit 1
mkdir -p out
fail=0
# name | app steps | cli options | input
cat > cases.txt <<'EOF'
auto_default|--hp-set source=auto|-a|D_speech_noisy.wav
range_default|--hp-select 0.5-3.5 --hp-use-selection|-n 0.5-3.5|D_speech_noisy.wav
range_strong|--hp-select 0.25-2.75 --hp-use-selection --hp-set reduction=20 --hp-set level=70 --hp-set fft=4096|-n 0.25-2.75 -k 20 -s 70 -f 4096|D_speech_noisy.wav
knob40_tones|--hp-select 0.5-3.5 --hp-use-selection --hp-set reduction=40 --hp-set level=50|-n 0.5-3.5 -k 40 -s 50|X_noisy.wav
options|--hp-select 0.5-3.5 --hp-use-selection --hp-set overlap=50 --hp-set window=blackman --hp-set attack=80 --hp-set release=120 --hp-set dehiss=4000|-n 0.5-3.5 --overlap 50 --window blackman --attack 80 --release 120 --dehiss 4000|D_speech_noisy.wav
hamming66|--hp-select 0.5-3.5 --hp-use-selection --hp-set overlap=66 --hp-set window=hamming --hp-set level=30|-n 0.5-3.5 --overlap 66 --window hamming -s 30|D_speech_noisy.wav
noise_only_16|--hp-select 0.5-3.5 --hp-use-selection --hp-export-opts inverse16|-n 0.5-3.5 --inverse -b 16|D_speech_noisy.wav
mp3_in|--hp-select 0.5-3.5 --hp-use-selection|-n 0.5-3.5|D_speech_noisy.mp3
flac_in|--hp-set source=auto --hp-set reduction=18|-a -k 18|D_speech_noisy.flac
EOF
for a in arm64 x86_64; do
  while IFS='|' read -r name steps cli input; do
    [ -f "$input" ] || { echo "SKIP  $a $name (no $input here)"; continue; }
    fmt="--hp-format wav24"; extra=""
    case "$steps" in *inverse16*) steps=$(echo "$steps" | sed 's/--hp-export-opts inverse16//'); fmt="--hp-format wav16"; extra="--hp-inverse";; esac
    g=out/${name}_${a}_gui.wav; c=out/${name}_${a}_cli.wav
    rm -f "$g" "$c"
    # shellcheck disable=SC2086
    ( /usr/bin/arch -$a "$BIN" --hp-open "$D/$input" $steps --hp-export "$D/$g" $fmt $extra --hp-quit > out/${name}_${a}.log 2>&1 ) &
    pid=$!; n=0
    while kill -0 $pid 2>/dev/null; do sleep 1; n=$((n+1)); [ $n -gt 120 ] && { kill -9 $pid; echo "TIMEOUT $name $a"; }; done
    # shellcheck disable=SC2086
    /usr/bin/arch -$a "$CLI" $cli "$input" "$c" 2>/dev/null
    if [ -f "$g" ] && [ -f "$c" ] && cmp -s "$g" "$c"; then echo "SAME  $a $name ($(shasum -a 256 "$g" | cut -c1-12))"
    else echo "DIFF  $a $name"; ls -la "$g" "$c" 2>&1; tail -3 out/${name}_${a}.log; fail=1; fi
  done < cases.txt
done
for name in $(cut -d'|' -f1 cases.txt); do
  cmp -s out/${name}_arm64_gui.wav out/${name}_x86_64_gui.wav && echo "arm64 = x86_64: $name" || echo "arm64 != x86_64: $name"
done
# m4a export: readable, right length
/usr/bin/arch -arm64 "$BIN" --hp-open "$D/D_speech_noisy.wav" --hp-select 0.5-3.5 --hp-use-selection --hp-export "$D/out/export.m4a" --hp-format m4a --hp-quit >out/m4a.log 2>&1
afinfo out/export.m4a 2>&1 | grep -E 'File type|Data format|estimated duration' || { echo "m4a export failed"; fail=1; }
# never overwrite the source
cp D_speech_noisy.wav src_copy.wav; s0=$(shasum -a 256 src_copy.wav)
/usr/bin/arch -arm64 "$BIN" --hp-open "$D/src_copy.wav" --hp-export "$D/src_copy.wav" --hp-quit >out/overwrite.log 2>&1; rc=$?
s1=$(shasum -a 256 src_copy.wav)
[ "$s0" = "$s1" ] && [ $rc -ne 0 ] && echo "source protected: export onto the source was refused (rc $rc)" || { echo "SOURCE CHANGED or not refused (rc $rc)"; fail=1; }
exit $fail
