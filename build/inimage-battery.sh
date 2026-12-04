#!/usr/bin/env bash
# In-image verification battery for the :latest candidate image. Runs
# INSIDE the container (entrypoint bash) with the fixture dir mounted at /w
# (needs input.mp4) and CUDA_VISIBLE_DEVICES=<GPU-UUID> set by the launcher.
# Mirrors build/verify_static.sh for the shared-build ffmpeg of the image.
# Not committed with the repo? It IS committed: it is how a :latest candidate
# gets certified before the Hub push.
set -u
pass=0; fail=0
ok()  { echo "PASS: $1"; pass=$((pass+1)); }
bad() { echo "FAIL: $1"; fail=$((fail+1)); }
check(){ local label=${!#}; if "${@:1:$#-1}" >/dev/null 2>&1; then ok "$label"; else bad "$label"; fi; }

[ -f /w/input.mp4 ] || { echo "FATAL: /w/input.mp4 missing" >&2; exit 2; }

# --- 0. boot + pin ------------------------------------------------------------
check ffmpeg -version "ffmpeg runs"
if ffmpeg -hide_banner -version 2>/dev/null | head -1 | grep -q '2c28a8c'; then
    ok "version carries the source pin 2c28a8c"
else
    bad "version pin"
fi

# --- 1. feature surface --------------------------------------------------------
check bash -c "ffmpeg -filters 2>/dev/null | grep -qE '^\s*\S+ vca '" "vca filter present"
check bash -c "ffmpeg -filters 2>/dev/null | grep -q vca_cuda" "vca_cuda filter present"
check bash -c "ffmpeg -filters 2>/dev/null | grep -qE 'libvmaf(_cuda)?'" "libvmaf filters present"
check bash -c "ffmpeg -protocols 2>/dev/null | grep -q rist" "rist protocol present"
check bash -c "ffmpeg -protocols 2>/dev/null | grep -qE '\bsrt\b'" "srt protocol present"
# six new modules (exact names) + the standing set
check bash -c "ffmpeg -encoders 2>/dev/null | grep -q libsvtjpegxs" "libsvtjpegxs encoder"
check bash -c "ffmpeg -decoders 2>/dev/null | grep -q libsvtjpegxs" "libsvtjpegxs decoder"
check bash -c "ffmpeg -encoders 2>/dev/null | grep -q libvvenc" "libvvenc encoder"
check bash -c "ffmpeg -encoders 2>/dev/null | grep -q libfdk_xhe_aac" "libfdk_xhe_aac encoder"
check bash -c "ffmpeg -decoders 2>/dev/null | grep -q libdavs2" "libdavs2 decoder"
check bash -c "ffmpeg -decoders 2>/dev/null | grep -q libxevd" "libxevd decoder"
check bash -c "ffmpeg -decoders 2>/dev/null | grep -q libzvbi_teletextdec" "libzvbi_teletextdec decoder"
check bash -c "ffmpeg -encoders 2>/dev/null | grep -q h264_nvenc" "h264_nvenc encoder"
check bash -c "ffmpeg -encoders 2>/dev/null | grep -qE 'libx265|libsvtav1|libaom-av1'" "x265/svtav1/aom encoders"

# --- 2. GPU: nvenc + vca_cuda + libvmaf_cuda (CUDA_VISIBLE_DEVICES=UUID) ------
check bash -c "ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc=duration=1:size=320x240:rate=30 -frames:v 30 -c:v h264_nvenc -f null -" "h264_nvenc 30-frame encode (GPU)"
if ffmpeg -hide_banner -loglevel error -i /w/input.mp4 -vf "hwupload_cuda,vca_cuda=file=/w/vca_gpu_check.csv" -f null - \
    && [ -s /w/vca_gpu_check.csv ]; then
    ok "vca_cuda GPU run produced CSV"
else
    bad "vca_cuda GPU run"
fi
if ffmpeg -hide_banner -loglevel info -i /w/input.mp4 -i /w/input.mp4 \
     -lavfi "[0:v]hwupload_cuda[ref];[1:v]hwupload_cuda[dis];[ref][dis]libvmaf_cuda" \
     -f null - 2>/w/vmaf.err; then
    SCORE=$(grep -oE 'VMAF score: [0-9.]+' /w/vmaf.err | tail -1 | awk '{print $3}')
    if [ -n "$SCORE" ]; then ok "libvmaf_cuda embedded model (identity VMAF=$SCORE)"; else
        bad "libvmaf_cuda (no score line)"; fi
else
    bad "libvmaf_cuda"; tail -3 /w/vmaf.err | sed 's/^/      /'
fi

# --- 3. new-codec round-trips (CPU) -------------------------------------------
if ffmpeg -hide_banner -loglevel error -i /w/input.mp4 -t 1 -c:v libvvenc -preset 0 -y -f matroska /w/t_vvc.mkv \
    && ffmpeg -hide_banner -loglevel error -i /w/t_vvc.mkv -f null -; then
    ok "vvenc (VVC) encode -> decode"
else
    bad "vvenc round-trip"
fi
# JPEG XS: encode-to-null only — master 2c28a8c carries no container muxer
# with a jpegxs codec tag (matroska/mp4 refuse it), so a file round-trip is
# impossible upstream-wise. Encoding to null still forces real SVT-JPEG-XS
# compression of every frame; the decoder gets a presence check in block 1.
if ffmpeg -hide_banner -loglevel error -i /w/input.mp4 -t 1 -c:v libsvtjpegxs -f null -; then
    ok "libsvtjpegxs (JPEG XS) encode (null mux; no jpegxs container muxer in master)"
else
    bad "svtjpegxs encode"
fi
XHE_ENC="$(ffmpeg -hide_banner -encoders 2>/dev/null | awk 'tolower($0) ~ /xhe/ && NF {print $2; exit}')"
if [ -n "$XHE_ENC" ] \
    && ffmpeg -hide_banner -loglevel error -f lavfi -i sine=frequency=440:duration=2 -c:a "$XHE_ENC" -y /w/t_xhe.m4a \
    && ffprobe -hide_banner -loglevel error -show_streams /w/t_xhe.m4a >/dev/null; then
    ok "xHE-AAC ($XHE_ENC) encode -> ffprobe"
else
    bad "xHE-AAC encode (encoder found: '${XHE_ENC:-none}')"
fi

# --- 4. RIST loopback (same container; receiver first, see verify_static.sh) --
timeout 25 ffmpeg -hide_banner -loglevel error -i "rist://127.0.0.1:1985" -t 2 -f null - 2>/w/rist.err &
RECEIVER=$!
sleep 2
timeout 30 ffmpeg -hide_banner -loglevel error -re -stream_loop 5 -i /w/input.mp4 \
    -c:v libx264 -preset ultrafast -f mpegts "rist://@127.0.0.1:1985" 2>/dev/null &
SENDER=$!
if wait "$RECEIVER" 2>/dev/null; then ok "RIST loopback round-trip"; else
    bad "RIST loopback"; tail -3 /w/rist.err | sed 's/^/      /'; fi
kill "$SENDER" "$RECEIVER" 2>/dev/null
wait "$SENDER" 2>/dev/null; wait "$RECEIVER" 2>/dev/null

echo
echo "== in-image: $pass passed, $fail failed =="
[ "$fail" = 0 ]
