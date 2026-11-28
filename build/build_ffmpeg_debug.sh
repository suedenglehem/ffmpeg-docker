#!/bin/bash
# Build ffmpeg from the LATEST FFmpeg git master (https://github.com/FFmpeg/FFmpeg)
# with the VCA filter (https://github.com/cd-athena/VCA-FFmpeg), FULLY STATIC.
# Container script, run from static.Dockerfile.
#
# Feature set is identical to build_ffmpeg_git.sh; the only differences:
#   --enable-static + --disable-shared   (ffmpeg's own libs build as .a)
#   --pkg-config-flags=--static          (every dep resolves to its .a,
#                                         private libs included)
#   -static in the link flags            (static glibc + static libstdc++)
#   -Wl,-rpath,$ORIGIN/lib               (the few NEEDED NVIDIA .so files
#                                         are found in ./lib next to the
#                                         binary, no LD_LIBRARY_PATH needed)
set -e

cd /tmp/workdir
export PREFIX="${PREFIX:-/opt/ffmpeg}"

echo "=== Cloning FFmpeg git master ==="
git clone --depth 1 https://github.com/FFmpeg/FFmpeg.git ffmpeg-git
cd ffmpeg-git
echo "FFmpeg git revision: $(git rev-parse HEAD)"
git rev-parse HEAD > /tmp/workdir/ffmpeg_git_rev.txt

echo "=== Installing VCA filter ==="
bash /tmp/workdir/VCA-FFmpeg/install_vca.sh /tmp/workdir/ffmpeg-git

echo "=== Configure + build ==="
# shellcheck disable=SC2086
./configure --disable-debug \
    --disable-doc \
    --disable-ffplay \
    --enable-static \
    --disable-shared \
    --pkg-config-flags=--static \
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
    --enable-small \
    --enable-version3 \
    --enable-whisper \
    --extra-cflags="-I${PREFIX}/include -I${PREFIX}/include/ffnvcodec -I/usr/local/cuda/include/ -I/usr/include/x86_64-linux-gnu" \
    --extra-ldflags="-L${PREFIX}/lib -L/usr/local/cuda/lib64 -L/usr/local/cuda/lib32/ -L/usr/lib/x86_64-linux-gnu -Wl,-rpath,\$ORIGIN/lib -static" \
    --extra-libs=-ldl \
    --extra-libs=-lm \
    --extra-libs=-lpthread \
    --ld=g++ \
    --prefix="${PREFIX}" || { echo "=== DEBUG: configure failed; config.log aribb24 excerpt ==="; grep -n -B2 -A12 "aribb24" ffbuild/config.log 2>/dev/null | head -120; exit 1; }

# Sanity BEFORE spending ~30 min in make: the final exe link must carry
# -static (it must sit in LDFLAGS, which precedes the library list in
# ffbuild/common.mak's exe rule) and the $ORIGIN/lib rpath.
grep '^LDFLAGS' ffbuild/config.mak
grep -q -- '-static' ffbuild/config.mak || { echo "FATAL: -static missing from LDFLAGS"; exit 1; }
grep -q -- '-Wl,-rpath,$ORIGIN/lib' ffbuild/config.mak || { echo "FATAL: rpath missing from LDFLAGS"; exit 1; }

# NOTE: separate commands, not an &&-chain: a failing LHS of && is exempt
# from set -e, which silently skipped steps when compilation failed.
make
make install
make tools/zmqsend
cp -av tools/zmqsend ${PREFIX}/bin/
make distclean
hash -r
cd tools
make qt-faststart
cp qt-faststart ${PREFIX}/bin/
cd ..

echo "=== static ffmpeg git + VCA build complete ==="
file ${PREFIX}/bin/ffmpeg
readelf -d ${PREFIX}/bin/ffmpeg | grep -E 'NEEDED|RUNPATH|RPATH' || true
