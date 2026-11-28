#!/bin/bash
# Host driver for the static ffmpeg build.
#
#   ./build/build_static.sh          # rebuild from scratch
#
# Stages the result into ./build/static/ (gitignored):
#   ffmpeg, lib/ (NVIDIA .so), share/libvmaf (models), tools, README,
#   BUILDINFO/VERSION/BUILDCONF, sha256.
#
# The build is long (source deps + ffmpeg with nvcc, ~30-60 min on 32
# cores). Docker layer caching makes re-runs after a script edit cheap
# for the layers above the changed one.
set -e
cd "$(dirname "$0")/.."

IMAGE=boris271142/ffmpeg-static-builder:latest

docker build -f build/static.Dockerfile -t "$IMAGE" build/

docker rm -f static-stage 2>/dev/null || true
docker create --name static-stage "$IMAGE" true
rm -rf build/static
mkdir -p build/static
docker cp "static-stage:/out/." build/static/
docker rm static-stage

cd build/static
# Hash REGULAR FILES only, recursively (lib/ and share/ are directories —
# build #15's top-level-name loop died on "sha256sum: lib: Is a directory",
# the first build to ever reach this step).
( find . -type f ! -name SHA256SUMS ! -name ffmpeg.sha256 -printf '%P\0' \
    | sort -z | xargs -0 sha256sum > SHA256SUMS )
ls -la
echo
./ffmpeg -version 2>&1 | head -3 || true
echo
echo "Static build staged in ./build/static/"
