#!/bin/bash
# Build ffmpeg from a PINNED FFmpeg git master revision
# (https://github.com/FFmpeg/FFmpeg) with the VCA filter
# (https://github.com/cd-athena/VCA-FFmpeg) installed, replacing the
# release-tarball ffmpeg step of build_source.sh.
# Configure flags are identical to build_source.sh's build_ffmpeg().
set -e

cd /tmp/workdir

echo "=== Fetching pinned FFmpeg revision ==="
# Pin (2026-12-01): FFmpeg git-2026-11-27-73de978 — the exact revision the
# shipped :latest base was certified against (VCA/vca_cuda CSV parity 12/12,
# RIST round-trip, libvmaf_cuda identity, NEEDED gate). The old
# `--depth 1 master` clone silently drifted the base on every rebuild; bump
# this only together with a fresh verification battery. GitHub accepts a
# full-SHA fetch, so we still pay for one commit, not history.
FFMPEG_REV=73de9781b6319e0051249b73e7d9b4c09451edf2
git init -q ffmpeg-git
cd ffmpeg-git
git remote add origin https://github.com/FFmpeg/FFmpeg.git
git fetch -q --depth 1 origin "$FFMPEG_REV"
git checkout -q --detach FETCH_HEAD
echo "FFmpeg git revision: $(git rev-parse HEAD)"

echo "=== Installing VCA filter ==="
bash /tmp/workdir/VCA-FFmpeg/install_vca.sh /tmp/workdir/ffmpeg-git

echo "=== Configure + build ==="
# shellcheck disable=SC2086
./configure --disable-debug \
    --disable-doc \
    --disable-ffplay \
    --enable-cuda \
    --enable-cuda-nvcc \
    --nvccflags='-gencode arch=compute_75,code=compute_75 -O2' \
    --enable-cuvid \
    --enable-fontconfig \
    --enable-gpl \
    --enable-libaom \
    --enable-libaribb24 \
    --enable-libass \
    --enable-libbluray \
    --enable-libdav1d \
    --enable-libfdk-aac \
    --enable-libfontconfig \
    --enable-libfreetype \
    --enable-libfribidi \
    --enable-libharfbuzz \
    --enable-libkvazaar \
    --enable-libmp3lame \
    --enable-libnpp \
    --enable-libopencore-amrnb \
    --enable-libopencore-amrwb \
    --enable-libopenjpeg \
    --enable-libopus \
    --enable-libsrt \
    --enable-librist \
    --enable-libsvtav1 \
    --enable-libtheora \
    --enable-libvidstab \
    --enable-libvmaf \
    --enable-libvorbis \
    --enable-libvpx \
    --enable-libwebp \
    --enable-libx264 \
    --enable-libx265 \
    --enable-libxvid \
    --enable-libzimg \
    --enable-libzmq \
    --enable-nonfree \
    --enable-nvenc \
    --enable-openssl \
    --enable-shared \
    --enable-small \
    --enable-version3 \
    --enable-whisper \
    --extra-cflags="-I${PREFIX}/include -I${PREFIX}/include/ffnvcodec -I/usr/local/cuda/include/ -I/usr/include/x86_64-linux-gnu -I/usr/include/aarch64-linux-gnu" \
    --extra-ldflags="-L${PREFIX}/lib -L/usr/local/cuda/lib64 -L/usr/local/cuda/lib32/ -L/usr/lib/x86_64-linux-gnu -L/usr/lib/aarch64-linux-gnu -L/usr/lib" \
    --extra-ldflags=-L/opt/ffmpeg/lib/aarch64-linux-gnu \
    --extra-ldflags=-L/opt/ffmpeg/lib/x86_64-linux-gnu \
    --extra-libs=-ldl \
    --extra-libs=-lm \
    --extra-libs=-lpthread \
    --ld=g++ \
    --prefix="${PREFIX}"

# NOTE: separate commands, not an &&-chain: a failing LHS of && is exempt from
# set -e, which silently skipped `make install` when compilation failed.
make
make install
make tools/zmqsend
cp -av tools/zmqsend ${PREFIX}/bin/
make distclean
hash -r
cd tools
make qt-faststart
cp qt-faststart ${PREFIX}/bin/

echo "=== ffmpeg git + VCA build complete ==="
