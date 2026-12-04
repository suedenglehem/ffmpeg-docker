#!/usr/bin/env bash
# Verify the staged static ffmpeg build (build/static/) end to end.
#
#   ./build/verify_static.sh              # full suite (GPU included)
#   ./build/verify_static.sh --no-gpu     # CPU-only checks
#
# GPU tests pin the 3080 Ti by UUID (host rule: never a device ordinal).
# Parity: vca / vca_cuda outputs are cmp'd bit-exact against reference CSVs
# produced by the docker image (boris271142/ffmpeg-sm_75_120:latest) on the
# same input — expected location /tmp/vca2test/{input.mp4,vca_cpu.csv,vca_gpu.csv}.
#
# Exit 0 = all checks passed. Each check prints PASS/FAIL.

set -u

cd "$(dirname "$0")/.."
STAGE=build/static
REF=${REF_DIR:-/tmp/vca2test}
GPU_UUID=GPU-4fccb0bc-ead6-3306-6d15-b1d1cb6f8f9c
WITH_GPU=1
[ "${1:-}" = "--no-gpu" ] && WITH_GPU=0

# Host GPU driver override (bare-metal only): the staged lib/libcuda.so.1 is
# the CUDA 12.8 compat driver (570.124.06), and the binary's $ORIGIN/lib
# RUNPATH would load it even when the host has a NEWER driver — whose kernel
# module the compat driver cannot address (cuInit:
# CUDA_ERROR_SYSTEM_DRIVER_MISMATCH; seen on tr4, host driver 610).
# LD_LIBRARY_PATH outranks RUNPATH, so this makes cuInit take the host
# driver. No-op inside a container (no libcuda in /usr/lib there) — and in a
# container the staged compat driver is exactly the right one anyway.
export LD_LIBRARY_PATH=/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}

[ -x "$STAGE/ffmpeg" ] || { echo "FATAL: $STAGE/ffmpeg missing — run ./build/build_static.sh first" >&2; exit 2; }
# FF can be pointed at a scratch stage (hardlinked binary + lib/ symlinks
# with the host libcuda.so.1) when the host driver differs from the staged
# compat driver and LD_LIBRARY_PATH is unavailable to the loader.
FF=${FF:-$STAGE/ffmpeg}
TMP=$(mktemp -d /tmp/staticverify.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()   { echo "PASS: $1"; pass=$((pass+1)); }
bad()  { echo "FAIL: $1"; fail=$((fail+1)); }
# Label = LAST argument, command = the rest (calls pass the label last).
check(){ local label=${!#}; if "${@:1:$#-1}" >/dev/null 2>&1; then ok "$label"; else bad "$label"; fi }

# --- 0. staticness (hybrid model: static vs EVERY third-party lib, dynamic
#     only vs the glibc family + C++ runtime + libcuda — the NVIDIA driver
#     API is .so-only on Linux, so a fully -static exe is impossible; see
#     static-README "Linking model") -----------------------------------------
F1=$(file -b "$FF" | cut -d, -f1)
case "${F1}" in
    "ELF 64-bit LSB executable"|"ELF 64-bit LSB pie executable")
        ok "ffmpeg is an x86-64 ELF executable (${F1})" ;;
    *)
        bad "ffmpeg not a plain x86-64 ELF: ${F1}" ;;
esac
NEEDED=$(readelf -d "$FF" 2>/dev/null | grep '(NEEDED)' \
    | sed 's/.*Shared library: \[\(.*\)\].*/\1/' || true)
echo "${NEEDED}" | sed 's/^/      NEEDED: /'
# (ld-linux-x86-64.so.2 = glibc's own loader, allowed as glibc family;
#  see build_ffmpeg2.sh's gate comment)
BADN=$(echo "${NEEDED}" | grep -vE '^(libc|libm|libdl|librt|libpthread|libstdc\+\+|libgcc_s|libcuda|ld-linux-x86-64)\.so' || true)
if [ -n "${NEEDED}" ] && [ -z "${BADN}" ]; then
    ok "static vs all third-party libs (NEEDED = glibc family + C++ runtime + libcuda only)"
else
    bad "unexpected NEEDED entries (must be static): ${BADN}"
fi
if readelf -d "$FF" 2>/dev/null | grep '(RUNPATH)' | grep -qF '$ORIGIN/lib'; then
    ok "RUNPATH carries \$ORIGIN/lib (staged lib/ resolves next to the binary)"
else
    bad "RUNPATH missing \$ORIGIN/lib"
fi

# --- 1. version / feature surface -------------------------------------------
check "$FF" -version "ffmpeg -version runs"
check bash -c "$FF -filters 2>/dev/null | grep -qE '^\s*\S+ vca ' && $FF -filters 2>/dev/null | grep -q vca_cuda" "vca + vca_cuda filters present"
check bash -c "$FF -filters 2>/dev/null | grep -qE 'libvmaf(_cuda)?'" "libvmaf(_cuda) filters present"
check bash -c "$FF -protocols 2>/dev/null | grep -q rist" "rist protocol present"
check bash -c "$FF -protocols 2>/dev/null | grep -qE '\bsrt\b'" "srt protocol present"
check bash -c "$FF -encoders 2>/dev/null | grep -q h264_nvenc" "h264_nvenc encoder present"
check bash -c "$FF -decoders 2>/dev/null | grep -q libdav1d" "libdav1d decoder present"
check bash -c "$FF -encoders 2>/dev/null | grep -qE 'libx265|libsvtav1|libaom-av1'" "x265/svtav1/aom encoders present"
check bash -c "$FF -decoders 2>/dev/null | grep -q h264_cuvid" "h264_cuvid decoder present"
# new libs, 2026-12-04 — exact registered names, read off the built binary:
# libxevd (codec evc), libfdk_xhe_aac (underscore, not hyphen) included
check bash -c "$FF -decoders 2>/dev/null | grep -q libdavs2" "libdavs2 (AVS2) decoder present"
check bash -c "$FF -decoders 2>/dev/null | grep -q libxevd" "libxevd (MPEG-5 EVC) decoder present"
check bash -c "$FF -decoders 2>/dev/null | grep -q libzvbi_teletextdec" "libzvbi_teletextdec (DVB teletext) decoder present"
check bash -c "$FF -encoders 2>/dev/null | grep -q libsvtjpegxs" "libsvtjpegxs (JPEG XS) encoder present"
check bash -c "$FF -decoders 2>/dev/null | grep -q libsvtjpegxs" "libsvtjpegxs (JPEG XS) decoder present"
check bash -c "$FF -encoders 2>/dev/null | grep -q libvvenc" "libvvenc (H.266/VVC) encoder present"
check bash -c "$FF -encoders 2>/dev/null | grep -q libfdk_xhe_aac" "libfdk_xhe_aac (xHE-AAC) encoder present"

# --- 2. VCA CPU parity (bit-exact vs image reference) ------------------------
if [ -f "$REF/input.mp4" ] && [ -f "$REF/vca_cpu.csv" ]; then
    if "$FF" -hide_banner -loglevel error -i "$REF/input.mp4" -vf "vca=file=$TMP/vca_cpu.csv" -f null - \
        && cmp -s "$TMP/vca_cpu.csv" "$REF/vca_cpu.csv"; then
        ok "vca CPU output bit-exact vs docker-image reference"
    else
        bad "vca CPU parity (input: $REF/input.mp4)"
        diff "$TMP/vca_cpu.csv" "$REF/vca_cpu.csv" 2>&1 | head -5 | sed 's/^/      /'
    fi
else
    bad "vca CPU parity — reference missing: need $REF/{input.mp4,vca_cpu.csv}"
fi

# --- 3. VCA GPU parity -------------------------------------------------------
if [ "$WITH_GPU" = 1 ]; then
    if [ -f "$REF/input.mp4" ] && [ -f "$REF/vca_gpu.csv" ]; then
        if CUDA_VISIBLE_DEVICES="$GPU_UUID" "$FF" -hide_banner -loglevel error -i "$REF/input.mp4" \
             -vf "hwupload_cuda,vca_cuda=file=$TMP/vca_gpu.csv" -f null - \
            && cmp -s "$TMP/vca_gpu.csv" "$REF/vca_gpu.csv"; then
            ok "vca_cuda GPU output bit-exact vs docker-image reference"
        else
            bad "vca_cuda GPU parity"
            diff "$TMP/vca_gpu.csv" "$REF/vca_gpu.csv" 2>&1 | head -5 | sed 's/^/      /'
        fi
    else
        bad "vca GPU parity — reference missing: need $REF/{input.mp4,vca_gpu.csv}"
    fi
fi

# --- 4. libvmaf CUDA smoke (score near 100 on identity) -----------------------
# Two subtests:
#  (a) NO model= at all — the filter's default is model=version=vmaf_v0.6.1,
#      which resolves against the models BUILT INTO the static libvmaf (meson
#      built_in_models, default on). Proves the embedded path: works from any
#      directory with zero files.
#  (b) model=path= against the staged file — proves share/libvmaf/model/ is
#      usable from a relocated stage. (In filtergraph syntax the value of
#      model= is itself a key=value string — `model:path=` would parse as
#      two separate filter options and fail with "Option not found".)
# The CUDA filter prints "VMAF score: X" (not "VMAF: X") and only at info
# level or above — error level suppresses the score line.
VMAF_MODEL="$STAGE/share/libvmaf/model/vmaf_v0.6.1.json"
if [ "$WITH_GPU" = 1 ] && [ -f "$REF/input.mp4" ]; then
    if CUDA_VISIBLE_DEVICES="$GPU_UUID" "$FF" -hide_banner -loglevel info \
         -i "$REF/input.mp4" -i "$REF/input.mp4" \
         -lavfi "[0:v]hwupload_cuda[ref];[1:v]hwupload_cuda[dis];[ref][dis]libvmaf_cuda" \
         -f null - 2>"$TMP/vmaf_builtin.err"; then
        SCORE=$(grep -oE 'VMAF score: [0-9.]+' "$TMP/vmaf_builtin.err" | tail -1 | awk '{print $3}')
        if [ -n "$SCORE" ]; then ok "libvmaf_cuda embedded model (identity VMAF=$SCORE)"; else
            bad "libvmaf_cuda embedded model (no VMAF score in output)"; fi
    else
        bad "libvmaf_cuda embedded model"; tail -5 "$TMP/vmaf_builtin.err" 2>/dev/null | sed 's/^/      /'
    fi
    if CUDA_VISIBLE_DEVICES="$GPU_UUID" "$FF" -hide_banner -loglevel info \
         -i "$REF/input.mp4" -i "$REF/input.mp4" \
         -lavfi "[0:v]hwupload_cuda[ref];[1:v]hwupload_cuda[dis];[ref][dis]libvmaf_cuda=model=path=$VMAF_MODEL" \
         -f null - 2>"$TMP/vmaf.err"; then
        SCORE=$(grep -oE 'VMAF score: [0-9.]+' "$TMP/vmaf.err" | tail -1 | awk '{print $3}')
        if [ -n "$SCORE" ]; then ok "libvmaf_cuda staged model (identity VMAF=$SCORE)"; else
            bad "libvmaf_cuda staged model (no VMAF score in output)"; fi
    else
        bad "libvmaf_cuda staged model"; tail -5 "$TMP/vmaf.err" 2>/dev/null | sed 's/^/      /'
    fi
else
    [ -f "$VMAF_MODEL" ] || echo "NOTE: $VMAF_MODEL missing — libvmaf models not staged"
fi

# --- 5. NVENC smoke (30 frames, GPU) ------------------------------------------
if [ "$WITH_GPU" = 1 ]; then
    if CUDA_VISIBLE_DEVICES="$GPU_UUID" "$FF" -hide_banner -loglevel error -f lavfi \
         -i testsrc=duration=1:size=640x360:rate=30 -frames:v 30 -c:v h264_nvenc -f null - 2>"$TMP/nvenc.err"; then
        ok "h264_nvenc 30-frame encode"
    else
        bad "h264_nvenc smoke"; tail -5 "$TMP/nvenc.err" 2>/dev/null | sed 's/^/      /'
    fi
fi

# --- 6. RIST loopback round-trip (CPU, IP URL — static glibc has no DNS) ------
# URL roles (librist udpsocket_parse_url): the SENDER (ffmpeg output) must
# LISTEN — URL with the @ prefix binds the port (rist://@host:port); the
# RECEIVER (ffmpeg input) CONNECTS (rist://host:port) and retries its
# handshake until the listener is up. Both sides without @ are "connect"
# mode and can never find each other (deadlock — the pre-fix recipe).
# Start the receiver first: when the sender then starts, it streams from
# frame 0 (IDR first), so the receiver gets a clean stream start instead
# of a mid-GOP join (undecodable h264, "non-existing PPS").
if [ -f "$REF/input.mp4" ]; then
    timeout 25 "$FF" -hide_banner -loglevel error -i "rist://127.0.0.1:1985" -t 2 -f null - 2>"$TMP/rist.err" &
    RECEIVER=$!
    sleep 2
    timeout 30 "$FF" -hide_banner -loglevel error -re -stream_loop 5 -i "$REF/input.mp4" \
        -c:v libx264 -preset ultrafast -f mpegts "rist://@127.0.0.1:1985" 2>/dev/null &
    SENDER=$!
    # the receiver exits by itself after -t 2 once data flows; timeout 25
    # caps the wait so a broken RIST path fails the check instead of
    # hanging the suite
    if wait "$RECEIVER" 2>/dev/null; then
        ok "RIST loopback round-trip"
    else
        bad "RIST loopback"; tail -5 "$TMP/rist.err" 2>/dev/null | sed 's/^/      /'
    fi
    kill "$SENDER" "$RECEIVER" 2>/dev/null
    wait "$SENDER" 2>/dev/null; wait "$RECEIVER" 2>/dev/null
fi

# --- 7. codec transcode smokes (CPU) ------------------------------------------
if [ -f "$REF/input.mp4" ]; then
    check bash -c "$FF -hide_banner -loglevel error -i '$REF/input.mp4' -t 1 -c:v libx264 -f null -" "x264 transcode"
    check bash -c "$FF -hide_banner -loglevel error -i '$REF/input.mp4' -t 1 -c:v libx265 -preset ultrafast -f null -" "x265 transcode"
    check bash -c "$FF -hide_banner -loglevel error -i '$REF/input.mp4' -t 1 -c:v libsvtav1 -preset 8 -f null -" "svtav1 encode"
    # aom encode -> av1 in matroska -> dav1d decode (the raw av1 muxer is
    # not built in either this binary or the reference image; no -c:v on
    # the decode — it would select an *encoder*; the null output lets
    # libdav1d be picked by codec negotiation, as -loglevel verbose shows)
    if "$FF" -hide_banner -loglevel error -i "$REF/input.mp4" -t 1 -c:v libaom-av1 -f matroska "$TMP/t.mkv" \
        && "$FF" -hide_banner -loglevel error -i "$TMP/t.mkv" -f null -; then
        ok "aom encode -> dav1d decode"
    else
        bad "aom->dav1d round-trip"
    fi
    # new libs, 2026-12-04 round-trips (encode -> FFmpeg's own decoder -> null;
    # matroska carries VVC). vvenc's preset is its own integer scale (0..4,
    # 0 = fastest), NOT x264 strings. AVS2/EVC/zvbi: presence only — no
    # sample bitstreams for those formats on this machine.
    if "$FF" -hide_banner -loglevel error -i "$REF/input.mp4" -t 1 -c:v libvvenc -preset 0 -f matroska "$TMP/t_vvc.mkv" \
        && "$FF" -hide_banner -loglevel error -i "$TMP/t_vvc.mkv" -f null -; then
        ok "vvenc (VVC) encode -> native vvc decode"
    else
        bad "vvenc round-trip"
    fi
    # JPEG XS: encode-to-null only. Master 2c28a8c carries the SVT encoder,
    # the decoder and the jpegxs_pipe demuxer, but NO muxer registers a codec
    # tag for jpegxs (matroska and mp4 both refuse it) — a file round-trip is
    # impossible until upstream ships a raw muxer. Encoding to the null muxer
    # still forces real SVT-JPEG-XS compression of every frame.
    check bash -c "$FF -hide_banner -loglevel error -i '$REF/input.mp4' -t 1 -c:v libsvtjpegxs -f null -" "libsvtjpegxs (JPEG XS) encode (null mux; no jpegxs container muxer in master)"
    # xHE-AAC: encoder name derived from the binary itself (libfdk-xhe-aac
    # module; name grep loose), lavfi sine input so the check is independent
    # of what input.mp4 carries.
    XHE_ENC="$("$FF" -hide_banner -encoders 2>/dev/null | awk 'tolower($0) ~ /xhe/ && NF {print $2; exit}')"
    if [ -n "$XHE_ENC" ] \
        && "$FF" -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:duration=2" -c:a "$XHE_ENC" "$TMP/t_xhe.m4a" \
        && "${FF%ffmpeg}ffprobe" -hide_banner -loglevel error -show_streams "$TMP/t_xhe.m4a" >/dev/null; then
        ok "xHE-AAC ($XHE_ENC) encode -> ffprobe"
    else
        bad "xHE-AAC encode (encoder found: '${XHE_ENC:-none}')"
    fi
fi

echo
echo "== $pass passed, $fail failed =="
[ "$fail" = 0 ]
