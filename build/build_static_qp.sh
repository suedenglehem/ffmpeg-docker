#!/bin/bash
# Host driver for the STATIC qp_probe ffmpeg build (task 2026-12-09).
#
#   ./build/build_static_qp.sh
#
# Same pipeline as build_static.sh (cached dep layers in static-qp.Dockerfile
# are byte-identical above the ffmpeg layer), but the source is the
# ffmpeg-src-qp export (branch qpmap-qp-probe — qp_probe actuator) and the
# result stages into ./build/static-qp/ (gitignored):
#   ffmpeg, ffprobe, ffplay, lib/ (NVIDIA .so), share/libvmaf, README,
#   BUILDINFO/VERSION/BUILDCONF, sha256.
set -e
cd "$(dirname "$0")/.."

IMAGE=boris271142/ffmpeg-static-qp-builder:latest

# Regenerate the source export: ffmpeg-src @ HEAD + uncommitted working-tree
# edits (the roi_side/mpegtsenc changes ship with the release).
rm -rf build/ffmpeg-src-qp
mkdir -p build/ffmpeg-src-qp
git -C ffmpeg-src archive HEAD | tar -x -C build/ffmpeg-src-qp
git -C ffmpeg-src diff | git -C build/ffmpeg-src-qp apply -
git -C ffmpeg-src rev-parse HEAD > build/ffmpeg-src-qp.rev

docker build -f build/static-qp.Dockerfile -t "$IMAGE" build/

docker rm -f static-qp-stage 2>/dev/null || true
docker create --name static-qp-stage "$IMAGE" true
rm -rf build/static-qp
mkdir -p build/static-qp
docker cp "static-qp-stage:/out/." build/static-qp/
docker rm static-qp-stage

# qp_probe release delta (2026-12-09): drop the bundled CUDA-12.8 compat
# libcuda — it REFUSES the host's 615.x (CUDA-13-series) driver
# (measured: cuInit -> CUDA_ERROR_SYSTEM_DRIVER_MISMATCH). The system
# driver's libcuda.so.1 is the right provider: the CUDA-12.8 runtime in
# this binary is minor-version-compatible with 12.x AND 13.x drivers.
rm -f build/static-qp/lib/libcuda.so.1

cd build/static-qp
( find . -type f ! -name SHA256SUMS ! -name ffmpeg.sha256 -printf '%P\0' \
    | sort -z | xargs -0 sha256sum > SHA256SUMS )
ls -la
echo
./ffmpeg -version 2>&1 | head -3 || true
echo
echo "Static qp_probe build staged in ./build/static-qp/"
