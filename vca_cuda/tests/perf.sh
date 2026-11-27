#!/usr/bin/env bash
# VCA CPU vs vca_cuda perf on the 3080 Ti (tr4 = this host, 192.168.0.30).
# Runs each filter alone and reports wall time + ffmpeg speed for the same clip.
# Usage: [IMG=...] [GPU=<index|UUID>] [T=8] ./perf.sh
set -euo pipefail

IMG="${IMG:-boris271142/ffmpeg-sm_75_120:git-vca-cuda}"
T="${T:-8}"
GPU="${GPU:-0}"

S8='testsrc=size=1918x1078:rate=24:duration=5'      # 120 frames, odd edges
S10='testsrc=size=1920x1080:rate=24:duration=5,format=yuv420p10le'

perf_case() {
    local name="$1" src="$2" sw="$3" opts="$4"
    local vfilter
    for which in cpu cuda; do
        if [ "$which" = cpu ]; then
            vfilter="format=${sw},vca=${opts}"
            args=(docker run --rm -v /tmp/vca_perf:/out "$IMG")
        else
            vfilter="format=${sw},hwupload_cuda,vca_cuda=${opts}"
            args=(docker run --rm --gpus all -e CUDA_VISIBLE_DEVICES="$GPU" -v /tmp/vca_perf:/out "$IMG")
        fi
        mkdir -p /tmp/vca_perf
        local t0 t1
        t0=$(date +%s.%N)
        "${args[@]}" -hide_banner -loglevel warning -threads "$T" \
            -f lavfi -i "$src" -vf "$vfilter" -f null - \
            2> "/tmp/vca_perf/${name}.${which}.log"
        t1=$(date +%s.%N)
        local wall
        wall=$(echo "$t1 $t0" | awk '{printf "%.2f", $1-$2}')
        echo "$name ${which}: wall=${wall}s"
    done
}

perf_case big8   "$S8"  yuv420p     "blocksize=32:lowpass=1"
perf_case big10  "$S10" yuv420p10le "blocksize=32:lowpass=1:brightness=1"
echo "----"
echo "(wall includes docker startup + lavfi generation + filter; both sides equal overhead)"
