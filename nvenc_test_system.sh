#!/usr/bin/env bash
# NVENC GPU re-encode tests — tr4 (b760one), SYSTEM ffmpeg (/usr/local/bin/ffmpeg,
# n9.0.2 built with CUDA 13.0, 11 CUDA filters) — no docker.
#
# GPU selection on the host: CUDA_VISIBLE_DEVICES accepts UUIDs — USE THEM.
# CUDA enumeration order != nvidia-smi index order on tr4: plain
# CUDA_VISIBLE_DEVICES=1 maps to a 3090, NOT the 3080 Ti.
#   0, 2 : RTX 3090      — NVENC/NVDEC/CUDA all work
#   1    : RTX 3080 Ti (display-attached, mining variant) — NVENC WORKS on host
#          (verified with gpu_unlock enabled AND disabled)
set -x

MEDIA=/dd2/andrei/fass/media
FF=/usr/local/bin/ffmpeg
T4TI=GPU-4fccb0bc-ead6-3306-6d15-b1d1cb6f8f9c   # RTX 3080 Ti UUID (nvidia-smi index 1)

# ---- GPU NVENC h264 -> h264 (on 3090) ----
CUDA_VISIBLE_DEVICES=0 $FF -hide_banner -y \
  -i $MEDIA/input/8_input1.mp4 \
  -c:v h264_nvenc -preset p5 -cq 28 -c:a copy \
  $MEDIA/output/8_reenc_h264_nvenc_sys.mp4

# ---- GPU NVENC h264 -> h265 (on 3090) ----
CUDA_VISIBLE_DEVICES=0 $FF -hide_banner -y \
  -i $MEDIA/input/8_input1.mp4 \
  -c:v hevc_nvenc -preset p5 -cq 28 -c:a copy \
  $MEDIA/output/8_reenc_h265_nvenc_sys.mp4

# ---- GPU NVENC h265 -> h265 (on 3090; v9.mp4 is VP9 source) ----
CUDA_VISIBLE_DEVICES=0 $FF -hide_banner -y \
  -i $MEDIA/output/v9.mp4 \
  -c:v hevc_nvenc -preset p5 -cq 28 -c:a copy \
  $MEDIA/output/v9_reenc_h265_nvenc_sys.mp4

# ---- 3080 Ti (UUID-pinned): NVENC works on host ----
CUDA_VISIBLE_DEVICES=$T4TI $FF -hide_banner -y \
  -i $MEDIA/input/8_input1.mp4 \
  -c:v hevc_nvenc -preset p5 -cq 28 -c:a copy \
  $MEDIA/output/8_reenc_h265_3080ti_sys.mp4

# ---- 3080 Ti working path: CUDA filter on GPU + CPU encode ----
# h264 hybrid (scale_cuda on 3080 Ti + libx264 on CPU)
CUDA_VISIBLE_DEVICES=$T4TI $FF -hide_banner -y \
  -i $MEDIA/input/8_input1.mp4 \
  -vf "hwupload_cuda,scale_cuda=w=1280:h=720,hwdownload,format=yuv420p" \
  -c:v libx264 -crf 28 -preset medium -c:a copy \
  $MEDIA/output/8_reenc_3080ti_sysffmpeg.mp4

# h265 hybrid (scale_cuda on 3080 Ti + libx265 on CPU)
CUDA_VISIBLE_DEVICES=$T4TI $FF -hide_banner -y \
  -i $MEDIA/input/8_input1.mp4 \
  -vf "hwupload_cuda,scale_cuda=w=1280:h=720,hwdownload,format=yuv420p" \
  -c:v libx265 -crf 28 -preset medium -c:a copy \
  $MEDIA/output/8_reenc_h265_3080ti_cpu_sys.mp4
