#!/bin/bash
# Build every source dependency STatically into ${PREFIX} (container script,
# run from static.Dockerfile).
#
# The apt -dev packages provide .a files for all codec deps (x264/x265/aom/
# opus/vorbis/vpx/webp/lame/xvid/fdk-aac/openjpeg/zmq/theora/aribb24/zimg/
# ass/fontconfig/freetype/fribidi/bluray/xml2/expat/srt/ssl/crypto, probed
# 2026-11-27 in the builder image). Four of them ship NO .a on noble, so
# they are built from source pinned to the distro's own version:
#   libsvtav1enc-dev -> libSvtAv1Enc.a   (SVT-AV1)
#   libdav1d-dev     -> libdav1d.a       (dav1d)
#   libharfbuzz-dev  -> libharfbuzz.a    (harfbuzz)
#   libvidstab-dev   -> libvidstab.a     (vid.stab)
# The image-build source deps (nvidia-codec-headers, kvazaar, libvmaf with
# CUDA, whisper, librist) are rebuilt here as static; kvazaar/libvmaf/
# whisper/librist versions match build/Dockerfile's manifest exactly.
set -e

cd /tmp/workdir
export PREFIX="${PREFIX:-/opt/ffmpeg}"
mkdir -p "${PREFIX}"

# strip the debian revision: "1.8.1-1build1" -> "1.8.1"
ver() { dpkg-query -W -f='${Version}' "$1" | cut -d- -f1; }

# cd with retry. Observed 2026-11-27: a freshly extracted/cloned directory
# intermittently returns ENOENT on chdir (reproducible 3x in docker buildkit;
# the dir is visible in readdir/stat the whole time, then recovers on its
# own after ~30s on the host). Working model: a failed lookup caches a
# negative dentry that lingers until the parent dir's mtime changes — so
# bump the parent mtime before each attempt.
cdsafe() {
    local i
    for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
        touch . 2>/dev/null || true
        cd "$1" && return 0
        sleep 1
    done
    echo "FATAL: cannot cd into $1 after 12 retries" >&2
    ls -la >&2
    return 1
}

echo "=== nvidia-codec-headers (ffnvcodec) — must run FIRST ==="
# libvmaf's CUDA build below includes <ffnvcodec/dynlink_loader.h> from
# ${PREFIX}/include, so the headers must be in place before it.
git clone --depth 1 --branch n13.1.15.0 https://github.com/FFmpeg/nv-codec-headers
cdsafe nv-codec-headers
make PREFIX="${PREFIX}"
make install PREFIX="${PREFIX}"
cd /tmp/workdir

echo "=== SVT-AV1 (static; apt ships no libSvtAv1Enc.a) ==="
SVTAV1_VER="$(ver libsvtav1enc1d1 | sed 's/+.*//')"
echo "SVT-AV1 version: ${SVTAV1_VER}"
git clone --depth 1 --branch "v${SVTAV1_VER}" https://github.com/AOMediaCodec/SVT-AV1
cdsafe SVT-AV1
cmake -B build -S . -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" -DBUILD_SHARED_LIBS=OFF
cmake --build build -j32
cmake --install build
cd /tmp/workdir

echo "=== dav1d (static; apt ships no libdav1d.a) ==="
DAV1D_VER="$(ver libdav1d7 | sed 's/+.*//')"
echo "dav1d version: ${DAV1D_VER}"
# VideoLAN tags are bare versions (1.4.1), not dav1d-1.4.1
git clone --depth 1 --branch "${DAV1D_VER}" https://code.videolan.org/videolan/dav1d
cdsafe dav1d
meson setup build -Ddefault_library=static -Dprefix="${PREFIX}" --buildtype=release
ninja -C build
ninja -C build install
cd /tmp/workdir

echo "=== harfbuzz (static; apt ships no libharfbuzz.a) ==="
HARFBUZZ_VER="$(ver libharfbuzz0b | sed 's/+.*//')"
echo "harfbuzz version: ${HARFBUZZ_VER}"
git clone --depth 1 --branch "${HARFBUZZ_VER}" https://github.com/harfbuzz/harfbuzz
cdsafe harfbuzz
# graphite/cairo/icu backends off: noble ships no static archive for any of
# those; the freetype backend (what libass needs for glyph outlines) stays
# on and links the distro libfreetype.a.
meson setup build -Ddefault_library=static -Dprefix="${PREFIX}" \
    --buildtype=release -Dgraphite=disabled -Dcairo=disabled -Dicu=disabled
ninja -C build
ninja -C build install
cd /tmp/workdir

echo "=== vid.stab (static; apt ships no libvidstab.a) ==="
VIDSTAB_VER="$(ver libvidstab1.1 | sed 's/+.*//')"
echo "vid.stab version: ${VIDSTAB_VER}"
git clone --depth 1 --branch "v${VIDSTAB_VER}" https://github.com/georgmartius/vid.stab
cdsafe vid.stab
# vid.stab v1.1.0 is CMake-built (no autogen.sh). BUILD_SHARED_LIBS defaults
# ON; USE_OMP defaults ON — off here to keep the static closure free of gomp.
cmake -B build -S . -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" -DBUILD_SHARED_LIBS=OFF -DUSE_OMP=OFF
cmake --build build -j"$(nproc --all)"
cmake --install build
cd /tmp/workdir

echo "=== kvazaar 2.3.1 (static) ==="
curl -fsSL -o kvazaar-2.3.1.tar.gz \
    https://github.com/ultravideo/kvazaar/releases/download/v2.3.1/kvazaar-2.3.1.tar.gz
tar xzf kvazaar-2.3.1.tar.gz
cdsafe kvazaar-2.3.1
./configure --prefix="${PREFIX}" --enable-static --disable-shared
make
make install
cd /tmp/workdir

echo "=== libvmaf 3.0.0 with CUDA (static; same fatbin arch fix as the image build) ==="
curl -fsSL -o vmaf-v3.0.0.tar.gz \
    https://github.com/Netflix/vmaf/archive/refs/tags/v3.0.0.tar.gz
tar xzf vmaf-v3.0.0.tar.gz
# the meson project lives in the repo's libvmaf/ subdir (src/meson.build is
# at vmaf-3.0.0/libvmaf/src/meson.build) — same layout as the image build's ./libvmaf
cdsafe vmaf-3.0.0/libvmaf
export CPATH="${PREFIX}/include:/usr/local/cuda/include"
mkdir build
cd build
# CUDA arch fix (2026-11-10, carried over from build_source.sh): libvmaf
# v3.0.0's meson builds each CUDA kernel with `nvcc --ptx` and NO arch flag
# -> embedded PTX defaults to sm_52, which CUDA 13.x drivers refuse to JIT
# (CUDA_ERROR_INVALID_PTX in init_fex_cuda). Patch to a fatbin: sm_75 PTX
# (JIT-able on sm_75..sm_120) + native sm_86 SASS. Guarded against
# double-patch; verified below.
grep -q "'-fatbin', '-gencode'" ../src/meson.build || \
    sed -i "s/nvcc_exe, '--ptx', '@INPUT@'/nvcc_exe, '-fatbin', '-gencode', 'arch=compute_75,code=compute_75', '-gencode', 'arch=compute_86,code=sm_86', '@INPUT@'/" ../src/meson.build
meson setup -Denable_tests=false -Denable_docs=false -Denable_cuda=true \
    -Dcuda_architectures="75;86;90-virtual" \
    --buildtype=release --default-library=static --prefix "${PREFIX}" ..
ninja
for p in $(find . -name '*.ptx'); do
    magic=$(head -c 4 "$p" | od -An -tx1 | tr -d ' \n')
    case "$magic" in
        7db15fba|50ed55ba) ;;
        *) echo "VMAF CUDA arch fix FAILED (not a fatbin): $p"; exit 1 ;;
    esac
done
echo "vmaf cuda arch fix verified: all kernel modules are fatbins (sm_75 ptx + sm_86 sass)"
ninja install
cd /tmp/workdir

echo "=== whisper.cpp 1.7.6 (static) ==="
curl -fsSL -o whisper-v1.7.6.tar.gz \
    https://github.com/ggml-org/whisper.cpp/archive/refs/tags/v1.7.6.tar.gz
tar xzf whisper-v1.7.6.tar.gz
cdsafe whisper.cpp-1.7.6
cmake -B build -S . -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" -DBUILD_SHARED_LIBS=OFF
cmake --build build -j32
cmake --install build
cd /tmp/workdir

# librist 0.2.20 is built in build_static_libs_rist.sh — a SEPARATE docker
# layer (fresh buildkit container): in this long layer a post-extraction cd
# into librist-v0.2.20/ deterministically hits a stale-dentry ENOENT.

echo "=== source deps done (librist in its own layer) ==="
ls -la "${PREFIX}/lib/" | head -50
