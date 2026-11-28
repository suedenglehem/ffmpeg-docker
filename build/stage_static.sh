#!/bin/bash
# Stage the static release (container script, run from static.Dockerfile):
# the static binary + the NVIDIA .so files it cannot link statically +
# libvmaf models + tools + provenance, then a launch/filter/protocol smoke
# test so a broken stage never reaches the host.
set -e

PREFIX=/opt/ffmpeg
OUT=/out
rm -rf "$OUT"
mkdir -p "$OUT/lib" "$OUT/share"

cp -p ${PREFIX}/bin/ffmpeg "$OUT/ffmpeg"
[ -f ${PREFIX}/bin/zmqsend ] && cp -p ${PREFIX}/bin/zmqsend "$OUT/"
[ -f ${PREFIX}/bin/qt-faststart ] && cp -p ${PREFIX}/bin/qt-faststart "$OUT/"

# libvmaf models — for `model=path=...` usage. The DEFAULT
# model=version=vmaf_v0.6.1 needs NO file: meson's built_in_models (default
# on) xxd's the model JSONs into the static libvmaf.a, and libvmaf's
# vmaf_model_load() resolves version=... against those built-in tables.
# meson's install does not copy model/ into ${PREFIX}/share (the check for
# it below would always miss), so stage from the deps-layer source tree,
# which still exists at this point. other_models/ is python-VMAF-only.
VMAF_MODEL_SRC=/tmp/workdir/vmaf-3.0.0/model
if [ -d "${VMAF_MODEL_SRC}" ]; then
    mkdir -p "$OUT/share/libvmaf/model"
    cp -rp "${VMAF_MODEL_SRC}/." "$OUT/share/libvmaf/model/"
    rm -rf "$OUT/share/libvmaf/model/other_models"
elif [ -d ${PREFIX}/share/libvmaf ]; then
    cp -rp ${PREFIX}/share/libvmaf "$OUT/share/libvmaf"
else
    echo "FATAL: libvmaf models not found (neither ${VMAF_MODEL_SRC} nor ${PREFIX}/share/libvmaf)" >&2
    exit 1
fi

# Every NEEDED entry the dynamic linker still resolves at launch (expected:
# libcuda.so.1, possibly libcudart.so.12 if libvmaf's CUDA objects kept a
# dynamic cudart reference). Bundle each one from the builder image.
for soname in $(readelf -d "$OUT/ffmpeg" | sed -n 's/.*NEEDED.*\[\(.*\)\].*/\1/p'); do
    echo "NEEDED: $soname"
    found=$(find /usr/local/cuda-12.8/compat /usr/local/cuda/lib64 /usr/lib/x86_64-linux-gnu /usr/lib -xdev -name "$soname" 2>/dev/null | head -1)
    if [ -z "$found" ]; then
        echo "FATAL: cannot find $soname in the builder image"
        exit 1
    fi
    cp -p "$found" "$OUT/lib/"
    echo "  bundled: $found"
done

# Provenance
{
    echo "build_date_utc: $(date -u '+%Y-%m-%d %H:%M:%S')"
    echo "ffmpeg_git_revision: $(cat /tmp/workdir/ffmpeg_git_rev.txt 2>/dev/null || echo unknown)"
    echo "builder_image: nvcr.io/nvidia/cuda:12.8.1-devel-ubuntu24.04"
    echo "builder: docker, build/static.Dockerfile"
} > "$OUT/BUILDINFO.txt"

"$OUT/ffmpeg" -version > "$OUT/VERSION.txt" 2>&1 \
    || LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffmpeg" -version > "$OUT/VERSION.txt"
LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffmpeg" -buildconf > "$OUT/BUILDCONF.txt"
( cd "$OUT" && sha256sum ffmpeg > ffmpeg.sha256 )
cp /tmp/workdir/static-README.md "$OUT/README.md"

# Smoke test: launches, key filters + protocols present
echo "=== smoke: filters ==="
LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffmpeg" -hide_banner -filters 2>/dev/null | grep -E 'VCA|vca|libvmaf'
echo "=== smoke: protocols ==="
LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffmpeg" -hide_banner -protocols 2>/dev/null | grep -E 'rist|srt'
echo "=== smoke: file/size ==="
file "$OUT/ffmpeg"
du -sh "$OUT"
