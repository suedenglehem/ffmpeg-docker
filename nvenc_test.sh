#!/usr/bin/env bash
# NVENC GPU re-encode tests — tr4 (b760one), image boris271142/ffmpeg-sm_75_120
#
# GPU map on tr4 (docker --gpus uses nvidia-smi index):
#   device=0, device=2 : RTX 3090  — NVENC/NVDEC/CUDA all work in containers
#   device=1           : RTX 3080 Ti
#
# IMPORTANT (root cause found 2026-11-09): NVENC/NVDEC on the 3080 Ti FAILS in
# containers started with --gpus '"device=1"' ("OpenEncodeSessionEx failed:
# unsupported device (2)") — exposing only that GPU breaks the driver-unit <->
# CUDA-device mapping. FIX: expose ALL GPUs (--gpus all) and pin the target GPU
# inside the container with CUDA_VISIBLE_DEVICES=<UUID>. With this pattern NVENC
# works on the 3080 Ti in-container (h264 1500f @228fps, h265 1500f @292fps).
# (gpu_unlock on/off and monitor attached/detached make no difference.)
set -x

MEDIA=/dd2/andrei/fass/media
IMG=boris271142/ffmpeg-sm_75_120:latest
T4TI=GPU-4fccb0bc-ead6-3306-6d15-b1d1cb6f8f9c   # RTX 3080 Ti UUID (nvidia-smi index 1)

# ---- GPU NVENC h264 -> h264 (on 3090) ----
docker run --rm --gpus '"device=0"' -v $MEDIA:/media $IMG \
  -hide_banner -y -i /media/input/8_input1.mp4 \
  -c:v h264_nvenc -preset p5 -cq 28 -c:a copy \
  /media/output/8_reenc_h264_nvenc.mp4

# ---- GPU NVENC h264 -> h265 (on 3090) ----
docker run --rm --gpus '"device=0"' -v $MEDIA:/media $IMG \
  -hide_banner -y -i /media/input/8_input1.mp4 \
  -c:v hevc_nvenc -preset p5 -cq 28 -c:a copy \
  /media/output/8_reenc_h265_nvenc.mp4

# ---- GPU NVENC h265 -> h265 (on 3090; v9.mp4 is VP9 source) ----
docker run --rm --gpus '"device=0"' -v $MEDIA:/media $IMG \
  -hide_banner -y -i /media/output/v9.mp4 \
  -c:v hevc_nvenc -preset p5 -cq 28 -c:a copy \
  /media/output/v9_reenc_h265_nvenc.mp4

# ---- 3080 Ti: NVENC h264 -> h264 (all GPUs exposed + UUID pin) ----
docker run --rm --gpus all -e CUDA_VISIBLE_DEVICES=$T4TI -v $MEDIA:/media $IMG \
  -hide_banner -y -i /media/input/8_input1.mp4 \
  -c:v h264_nvenc -preset p5 -cq 28 -c:a copy \
  /media/output/8_reenc_h264_3080ti.mp4

# ---- 3080 Ti: NVENC h264 -> h265 ----
docker run --rm --gpus all -e CUDA_VISIBLE_DEVICES=$T4TI -v $MEDIA:/media $IMG \
  -hide_banner -y -i /media/input/8_input1.mp4 \
  -c:v hevc_nvenc -preset p5 -cq 28 -c:a copy \
  /media/output/8_reenc_h265_3080ti.mp4

# ---- 3080 Ti: NVENC h265 -> h265 (v9.mp4 is VP9 source) ----
docker run --rm --gpus all -e CUDA_VISIBLE_DEVICES=$T4TI -v $MEDIA:/media $IMG \
  -hide_banner -y -i /media/output/v9.mp4 \
  -c:v hevc_nvenc -preset p5 -cq 28 -c:a copy \
  /media/output/v9_reenc_h265_3080ti.mp4

# ---- 3080 Ti: CUDA filter on GPU + CPU encode (h264 hybrid) ----
docker run --rm --gpus all -e CUDA_VISIBLE_DEVICES=$T4TI -v $MEDIA:/media $IMG \
  -hide_banner -y -i /media/input/8_input1.mp4 \
  -vf "hwupload_cuda,scale_cuda=w=1280:h=720,hwdownload,format=yuv420p" \
  -c:v libx264 -crf 28 -preset medium -c:a copy \
  /media/output/8_reenc_3080ti.mp4

# ---- 3080 Ti: CUDA filter on GPU + CPU encode (h265 hybrid) ----
docker run --rm --gpus all -e CUDA_VISIBLE_DEVICES=$T4TI -v $MEDIA:/media $IMG \
  -hide_banner -y -i /media/input/8_input1.mp4 \
  -vf "hwupload_cuda,scale_cuda=w=1280:h=720,hwdownload,format=yuv420p" \
  -c:v libx265 -crf 28 -preset medium -c:a copy \
  /media/output/8_reenc_h265_3080ti_cpu.mp4
