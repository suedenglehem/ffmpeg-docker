#!/usr/bin/env bash
# End-to-end bit-exactness test: run the CPU "vca" filter and the "vca_cuda"
# filter over identical synthesized clips INSIDE the docker image and compare
# the CSV files byte-for-byte.
#
# Both filters get the same fixed -threads value (they use the same slice
# partitioning formula, and the reduction is order-independent for E/L; h is
# summed slice-by-slice — matching thread counts keep them identical).
#
# Usage: [IMG=...] [GPU=<CUDA_VISIBLE_DEVICES value>] ./csv_parity.sh
set -euo pipefail

IMG="${IMG:-boris271142/ffmpeg-sm_75_120:git-vca-cuda}"
T="${T:-8}"
GPU="${GPU:-0}"                       # index or UUID passed as CUDA_VISIBLE_DEVICES
OUT="${OUT:-$(mktemp -d /tmp/vca_parity.XXXXX)}"
mkdir -p "$OUT"
echo "CSV dir: $OUT"

fails=0; runs=0

# name | -i lavfi | explicit sw format fed to both filters | vf opts
# (the explicit format= keeps the CPU and CUDA inputs byte-identical: testsrc
#  would otherwise hand hwupload_cuda rgb0 while the CPU graph picks yuv420p)
run_case() {
    local name="$1" src="$2" sw="$3" opts="$4"
    runs=$((runs+1))

    docker run --rm -v "$OUT:/out" "$IMG" \
        -hide_banner -loglevel warning -threads "$T" \
        -f lavfi -i "$src" \
        -vf "format=${sw},vca=${opts}:file=/out/${name}.cpu.csv" \
        -f null - > "$OUT/${name}.cpu.log" 2>&1

    docker run --rm --gpus all -e CUDA_VISIBLE_DEVICES="$GPU" -v "$OUT:/out" "$IMG" \
        -hide_banner -loglevel warning -threads "$T" \
        -f lavfi -i "$src" \
        -vf "format=${sw},hwupload_cuda,vca_cuda=${opts}:file=/out/${name}.cuda.csv" \
        -f null - > "$OUT/${name}.cuda.log" 2>&1

    runs=$((runs))
    if cmp -s "$OUT/${name}.cpu.csv" "$OUT/${name}.cuda.csv"; then
        echo "PASS $name ($(wc -l < "$OUT/${name}.cpu.csv") rows)"
    else
        echo "FAIL $name"
        diff "$OUT/${name}.cpu.csv" "$OUT/${name}.cuda.csv" | head -6 || true
        fails=$((fails+1))
    fi
}

S8='testsrc=size=1918x1078:rate=24:duration=0.5'      # 12 frames, odd edges
S8S='testsrc2=size=100x68:rate=24:duration=0.5'       # noisy, padded blocks
S444='testsrc=size=640x360:rate=24:duration=0.5,format=yuv444p'
S10='testsrc=size=320x180:rate=24:duration=0.5,format=yuv420p10le'
S10_422='testsrc=size=322x182:rate=24:duration=0.5,format=yuv422p10le'

run_case b32_lp1        "$S8"     yuv420p    "blocksize=32:lowpass=1"
run_case b32_lp0        "$S8"     yuv420p    "blocksize=32:lowpass=0"
run_case b16_lp1        "$S8"     yuv420p    "blocksize=16:lowpass=1"
run_case b16_lp0        "$S8S"    yuv420p    "blocksize=16:lowpass=0"
run_case b8_lp1         "$S8S"    yuv420p    "blocksize=8:lowpass=1"
run_case b8_lp0         "$S8S"    yuv420p    "blocksize=8:lowpass=0"
run_case bright         "$S8S"    yuv420p    "blocksize=16:brightness=1"
run_case chroma_bright  "$S8"     yuv420p    "blocksize=16:chroma=1:brightness=1"
run_case chroma_444     "$S444"   yuv444p    "blocksize=32:chroma=1"
run_case p10            "$S10"    yuv420p10le "blocksize=32:brightness=1"
run_case p10_422        "$S10_422" yuv422p10le "blocksize=16:chroma=1"
run_case n5             "$S8"     yuv420p    "blocksize=32:n=5"

echo "----"
echo "$((runs-fails))/$runs cases bit-exact"
[ "$fails" -eq 0 ]
