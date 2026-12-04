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

# Three tools (2026-11-29): ffmpeg + ffprobe + ffplay, all from the same
# make run (build_ffmpeg2.sh now configures --enable-ffplay).
for t in ffmpeg ffprobe ffplay; do
    test -x "${PREFIX}/bin/${t}" || { echo "FATAL: ${PREFIX}/bin/${t} missing"; exit 1; }
    cp -p "${PREFIX}/bin/${t}" "$OUT/${t}"
done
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

# Every NEEDED entry the dynamic linker still resolves at launch, over ALL
# THREE tools, deduped (expected: libcuda.so.1 for the CUDA tools, the
# glibc family as before, and libSDL2-2.0.so.0 for ffplay — the loader does
# not search a binary's RUNPATH for a dependency's OWN deps, so SDL2's
# X11/ALSA backends stay system-resolved: ffplay needs a desktop session,
# ffmpeg/ffprobe do not). Bundle each one from the builder image.
for t in ffmpeg ffprobe ffplay; do
    for soname in $(readelf -d "$OUT/${t}" | sed -n 's/.*NEEDED.*\[\(.*\)\].*/\1/p'); do
        [ -f "$OUT/lib/$soname" ] && continue
        echo "NEEDED(${t}): $soname"
        found=$(find /usr/local/cuda-12.8/compat /usr/local/cuda/lib64 /usr/lib/x86_64-linux-gnu /usr/lib -xdev -name "$soname" 2>/dev/null | head -1)
        if [ -z "$found" ]; then
            echo "FATAL: cannot find $soname in the builder image"
            exit 1
        fi
        cp -p "$found" "$OUT/lib/"
        echo "  bundled: $found"
    done
done

# Provenance
{
    echo "build_date_utc: $(date -u '+%Y-%m-%d %H:%M:%S')"
    echo "ffmpeg_git_revision: $(cat /tmp/workdir/ffmpeg_git_rev.txt 2>/dev/null || echo unknown)"
    echo "builder_image: nvcr.io/nvidia/cuda:12.8.1-devel-ubuntu24.04"
    echo "builder: docker, build/static.Dockerfile"
} > "$OUT/BUILDINFO.txt"

for t in ffmpeg ffprobe ffplay; do
    {
        echo "===== ${t} ====="
        LD_LIBRARY_PATH="$OUT/lib" "$OUT/${t}" -version 2>&1 || true
    } >> "$OUT/VERSION.txt"
done
LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffmpeg" -buildconf > "$OUT/BUILDCONF.txt"
( cd "$OUT" && sha256sum ffmpeg > ffmpeg.sha256 && sha256sum ffprobe > ffprobe.sha256 && sha256sum ffplay > ffplay.sha256 )
cp /tmp/workdir/static-README.md "$OUT/README.md"

# Smoke test: launches, key filters + protocols present
echo "=== smoke: filters ==="
LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffmpeg" -hide_banner -filters 2>/dev/null | grep -E 'VCA|vca|libvmaf'
echo "=== smoke: protocols ==="
LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffmpeg" -hide_banner -protocols 2>/dev/null | grep -E 'rist|srt'
echo "=== smoke: codec extras (2026-12-04) ==="
# hard presence gate: a missing grep exit-code fails the stage (set -e)
LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffmpeg" -hide_banner -encoders 2>/dev/null | grep -E 'libsvtjpegxs|libvvenc|xhe'
LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffmpeg" -hide_banner -decoders 2>/dev/null | grep -E 'libdavs2|\bevc\b|libzvbi_teletextdec|libsvtjpegxs'
echo "=== smoke: ffprobe encode round trip ==="
LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffmpeg" -v error -y -f lavfi -i testsrc=size=64x36:rate=10 -frames:v 2 /tmp/smoke.mp4
codec=$(LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffprobe" -v error -select_streams v:0 -show_entries stream=codec_name -of csv=p=0 /tmp/smoke.mp4)
[ "$codec" = h264 ] || { echo "FATAL: ffprobe round-trip got codec '${codec}', expected h264"; exit 1; }
echo "  ffprobe: $codec OK"
echo "=== smoke: ffplay launches (SDL2 resolves) ==="
LD_LIBRARY_PATH="$OUT/lib" "$OUT/ffplay" -version | head -1
echo "=== smoke: file/size ==="
file "$OUT/ffmpeg" "$OUT/ffprobe" "$OUT/ffplay"
du -sh "$OUT"
