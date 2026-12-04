# ffmpeg + ffprobe + ffplay — static builds (sm_75_120 feature set)

Self-contained `ffmpeg`, `ffprobe` and `ffplay` binaries from one build —
every third-party codec and filter dependency statically linked in — with
the **same feature set** as the `boris271142/ffmpeg-sm_75_120:latest`
image:

- ffmpeg **git master** (revision in `BUILDINFO.txt`)
- **VCA** (`vca`) and **vca_cuda** — video complexity analysis filter
  (bit-exact CPU/GPU pair)
- **CUDA libvmaf** (`libvmaf_cuda`) with the sm_75-PTX/sm_86-SASS fatbin
  fix; the default model is embedded in the binary, model files in
  `share/libvmaf/model/`
- **RIST** and **SRT** streaming protocols (NVENC, cuvid, NPP as in the image)
- full codec set: x264, x265, aom, SVT-AV1, dav1d, kvazaar, vpx, theora,
  xvid, mp3lame, fdk-aac (+ xHE-AAC encoder), opus, vorbis, opencore-amr,
  openjpeg, webp, vvenc (H.266/VVC), SVT-JPEG-XS, davs2 (AVS2), xevd
  (MPEG-5 EVC), ass/harfbuzz/fribidi, zvbi (DVB teletext), bluray, zimg,
  zmq, whisper, …

## Contents

```
ffmpeg          the binary: all third-party libs linked in statically;
                dynamic only against the system glibc/libstdc++ and
                libcuda.so.1 (see "Linking model")
ffprobe         media analysis — same static linking, no windowing/audio
ffplay          player — links dynamically against libSDL2 (bundled in
                lib/); see "ffplay" below
lib/            NEEDED shared objects bundled for launch (libcuda.so.1
                compat driver, libSDL2 for ffplay) — resolved via the
                embedded $ORIGIN/lib rpath, no LD_LIBRARY_PATH needed
share/libvmaf/model/  VMAF model files, for `model:path=` and custom
                models (the default model is already built into the
                binary — see "libvmaf / libvmaf_cuda")
README.md       this file
BUILDINFO.txt   build date, ffmpeg git revision, builder image
VERSION.txt     `ffmpeg -version` / `ffprobe -version` / `ffplay -version`
BUILDCONF.txt   `ffmpeg -buildconf` output
ffmpeg.sha256   checksums — one file per tool
ffprobe.sha256
ffplay.sha256
```

## Quick start

```bash
# VCA analysis (CPU) — no GPU needed:
./ffmpeg -i input.mp4 -vf vca=file=vca.csv -f null -

# VCA analysis (GPU):
CUDA_VISIBLE_DEVICES=<id-or-UUID> \
./ffmpeg -i input.mp4 -vf hwupload_cuda,vca_cuda=file=vca_gpu.csv -f null -
```

`vca_cuda` only accepts frames already on the GPU — `hwupload_cuda` must
precede it in the filter graph. CPU and GPU produce bit-exact identical
CSVs.

### libvmaf / libvmaf_cuda

The default model (`model=version=vmaf_v0.6.1`) is **embedded in the
binary** — libvmaf was built with its models compiled in, so the filter
works out of the box, from any directory, with no model files:

```
./ffmpeg -i dist.mp4 -i ref.mp4 -lavfi \
  "[0:v]hwupload_cuda[ref];[1:v]hwupload_cuda[dis]; \
   [ref][dis]libvmaf_cuda=log_fmt=json" -f null -
```

`share/libvmaf/model/` is additionally staged so `model:path=` works and
custom models can be dropped in (keep the `share/libvmaf` layout if you
relocate the directory):

```
./ffmpeg -i dist.mp4 -i ref.mp4 -lavfi \
  "[0:v]hwupload_cuda[ref];[1:v]hwupload_cuda[dis]; \
   [ref][dis]libvmaf_cuda=model=path=/opt/share/libvmaf/model/vmaf_v0.6.1.json" -f null -
```

## ffplay

`ffplay` is the one tool that is deliberately dynamic against
`libSDL2-2.0.so.0` (bundled in `lib/`, found via the same `$ORIGIN/lib`
rpath): SDL2 is the player's windowing/audio client. SDL2 itself resolves
its display/audio backends (X11, ALSA, PulseAudio) from the **system** —
the dynamic loader does not search a binary's RUNPATH for a dependency's
own dependencies. That is fine wherever ffplay makes sense: a desktop
session (any Linux desktop ships those libraries). `ffmpeg` and `ffprobe`
carry none of that and run anywhere, exactly as before.

## Linking model

Every third-party library (all codecs, filters, protocols, the CUDA
runtime) is linked statically. The binary is deliberately **not**
`-static` against the system C runtime, for a hard technical reason: the
NVIDIA driver API (`libcuda`) is shared-object **only** on Linux — no
`libcuda.a` exists — and `ld` refuses to use a `.so` as a symbol provider
under `-static` ("attempted static link of dynamic object"). Every
standard "static" CUDA binary on Linux is therefore dynamic against
exactly: the system `glibc`/`libstdc++` (present on any Linux) and
`libcuda.so.1` (staged in `lib/`, found via the embedded `$ORIGIN/lib`
rpath). Consequence: the binary runs on any Linux whose glibc is at
least as new as the build's (Noble 24.04, glibc 2.39 — in practice any
current distro), plus the NVIDIA driver for GPU features.

## Runtime requirements

- **CPU features**: everything runs without a GPU (the bundled
  `libcuda.so.1` satisfies the dynamic linker; non-CUDA paths never call
  cuInit). DNS name resolution, NSS and i18n work normally (glibc is
  linked dynamically — `srt:`, `udp:`, `tcp:`, `rist:` URLs may use host
  names as usual).
- **GPU features** (`vca_cuda`, `libvmaf_cuda`, `h264_nvenc`,
  `hevc_nvenc`, cuvid decoders): NVIDIA GPU **sm_75…sm_120** (Turing →
  Blackwell) with a recent enough host driver. The CUDA libraries the
  filters dlopen at runtime (`libnvcuvid`, `libnvidia-encode`, `libnpp*`)
  come from the host driver's standard paths — on a bare host without a
  driver the GPU paths fail cleanly, CPU paths are unaffected.
- **GPU driver selection**: `lib/libcuda.so.1` is the CUDA 12.8
  *compatibility* driver (570.124.06), so GPU features work in a
  container even when the host driver is old or absent. On a
  **bare-metal host with a newer driver**, export
  `LD_LIBRARY_PATH=/usr/lib/x86_64-linux-gnu` when running GPU commands:
  the embedded `$ORIGIN/lib` rpath would otherwise load the bundled
  compat driver, whose kernel-module version cannot match the host's
  (cuInit then fails with `CUDA_ERROR_SYSTEM_DRIVER_MISMATCH`). The
  export is not needed — and has no effect — inside a container.
- **Fonts** (`drawtext`, `ass`): pass the font file explicitly
  (`drawtext=fontfile=/path/to.ttf:text=...`) or set up a fontconfig
  environment (`FONTCONFIG_FILE`).

## Rebuilding

The build is reproducible from this repository:

```
./build/build_static.sh     # docker build + stage into ./build/static/
```

See `build/static.Dockerfile`, `build/build_static_libs.sh`,
`build/build_static_ffmpeg.sh`, `build/stage_static.sh`.

## Provenance

- Base: `nvcr.io/nvidia/cuda:12.8.1-devel-ubuntu24.04` (CUDA 12.8.1,
  Ubuntu 24.04, gcc 13)
- Deps: Ubuntu 24.04 distro static archives where available; SVT-AV1,
  dav1d, harfbuzz, vid.stab built from source at the distro versions
  (no distro `.a`); kvazaar 2.3.1, libvmaf 3.0.0 (CUDA), whisper.cpp
  1.7.6, librist 0.2.20, nvidia-codec-headers n13.1.15.0 as in the
  image build. Source-built extras (2026-12-04, static + PIC into the
  install prefix): fdk-aac 3.0.0 (replaces the distro 2.0.2 — the
  separate `fdk-xhe-aac` encoder lib needs ≥ 3.0.0), davs2 1.7,
  xevd 0.8.0, zvbi 0.2.46, SVT-JPEG-XS 0.10.0, vvenc 1.14.0.
- License: same mix as the docker image (LGPL/GPL/nonfree components —
  see `BUILDCONF.txt`).
