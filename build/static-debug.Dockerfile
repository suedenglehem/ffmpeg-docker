# Static build of the sm_75_120 ffmpeg — see build_static.sh (host driver).
#
# Same feature set as build/Dockerfile's :latest image (ffmpeg git master +
# VCA/vca_cuda + RIST + SRT + CUDA libvmaf + full codec set), but linked
# fully statically: distro .a files where apt ships them, source-built
# static libs for the four apt deps without a .a on noble (SVT-AV1, dav1d,
# harfbuzz, vid.stab — pinned to the distro versions), and the same source
# deps as the image build (nvidia-codec-headers, kvazaar, libvmaf-CUDA,
# whisper, librist) built as static.
#
# Output: /out/ = static ffmpeg + the NVIDIA .so files it cannot link
# statically (libcuda.so.1 — ffnvcodec dlopens it at runtime) + libvmaf
# models + provenance. A $ORIGIN/lib rpath is embedded so the binary finds
# lib/ next to itself without LD_LIBRARY_PATH.
FROM nvcr.io/nvidia/cuda:12.8.1-devel-ubuntu24.04

ENV     DEBIAN_FRONTEND=noninteractive
ENV     NVIDIA_DRIVER_CAPABILITIES=compute,utility,video
ENV     MAKEFLAGS=-j32
ENV     PREFIX=/opt/ffmpeg
ENV     PKG_CONFIG_PATH="/opt/ffmpeg/share/pkgconfig:/opt/ffmpeg/lib/pkgconfig:/opt/ffmpeg/lib64/pkgconfig:/opt/ffmpeg/lib/x86_64-linux-gnu/pkgconfig:/usr/lib/x86_64-linux-gnu/pkgconfig:/usr/lib/pkgconfig"

## Same apt dep set as build/Dockerfile (headers + pkg-config + the distro
## .a files), minus runtime-only libs. Probed 2026-11-27 in this exact base
## image: every codec dep ships a .a except svtav1 / dav1d / harfbuzz /
## vidstab (built from source in build_static_libs.sh).
ARG OPENCORE_PKGS="libopencore-amrnb-dev libopencore-amrwb-dev"
ARG X264_PKGS="libx264-dev"
ARG X265_PKGS="libx265-dev libnuma-dev"
ARG OGG_PKGS="libogg-dev"
ARG OPUS_PKGS="libopus-dev"
ARG VORBIS_PKGS="libvorbis-dev"
ARG VPX_PKGS="libvpx-dev"
ARG WEBP_PKGS="libwebp-dev"
ARG MP3LAME_PKGS="libmp3lame-dev"
ARG XVIDCORE_PKGS="libxvidcore-dev"
ARG FDKAAC_PKGS="libfdk-aac-dev"
ARG OPENJP_PKGS="libopenjp2-7-dev"
ARG FREETYPE_PKGS="libfreetype6-dev"
ARG FONTCONFIG_PKGS="fontconfig-config libfontconfig-dev fonts-dejavu-core fonts-dejavu-mono"
ARG VIDSTAB_PKGS="libvidstab-dev"
ARG FRIBIDI_PKGS="libfribidi-dev"
ARG LIBASS_PKGS="libass-dev"
ARG AOM_PKGS="libaom-dev"
ARG SVTAV1_PKGS="libsvtav1enc-dev libsvtav1dec-dev"
ARG DAV1D_PKGS="libdav1d-dev"
ARG XAU_PKGS="libxau-dev"
ARG XML2_PKGS="libxml2-dev"
ARG BLURAY_PKGS="libbluray-dev"
ARG ZMQ_PKGS="libzmq3-dev"
ARG PNG_PKGS="libpng-dev"
ARG ARIBB24_PKGS="libaribb24-dev"
ARG ZIMG_PKGS="libzimg-dev"
ARG THEORA_PKGS="libtheora-dev"
ARG SRT_PKGS="libssl-dev libsrt-openssl-dev"
ARG LIBDRM_PKGS="libdrm-dev"
## Note on libbluray: noble's libbluray.so.2 records DT_NEEDED entries for
## glib/icu/krb5/cairo (link-line artifacts), but nm -A -u on libbluray.a
## (probed 2026-11-27) shows the archive's objects reference NONE of them —
## its real static closure is freetype + fontconfig + expat, all of which
## ship .a. So no extra static-tree packages are needed.

RUN apt-get -yqq update && \
    apt-get install -yq --no-install-recommends \
        curl wget python3 file bzip2 ca-certificates \
        autoconf automake cmake meson ninja-build nasm yasm perl \
        pkg-config build-essential g++ xxd git make libtool gperf \
        libexpat1-dev zlib1g-dev

RUN apt-get install -yq --no-install-recommends \
        ${OPENCORE_PKGS} ${X264_PKGS} ${X265_PKGS} ${OGG_PKGS} ${OPUS_PKGS} \
        ${VORBIS_PKGS} ${VPX_PKGS} ${WEBP_PKGS} ${MP3LAME_PKGS} \
        ${XVIDCORE_PKGS} ${FDKAAC_PKGS} ${OPENJP_PKGS} ${FREETYPE_PKGS} \
        ${FONTCONFIG_PKGS} ${VIDSTAB_PKGS} ${FRIBIDI_PKGS} ${LIBASS_PKGS} \
        ${AOM_PKGS} ${SVTAV1_PKGS} ${DAV1D_PKGS} ${XAU_PKGS} ${XML2_PKGS} \
        ${BLURAY_PKGS} ${ZMQ_PKGS} ${PNG_PKGS} ${ARIBB24_PKGS} \
        ${ZIMG_PKGS} ${THEORA_PKGS} ${SRT_PKGS} ${LIBDRM_PKGS}

WORKDIR /tmp/workdir
COPY build_static_libs.sh build_static_libs_rist.sh build_static_ffmpeg.sh stage_static.sh static-README.md /tmp/workdir/
COPY VCA-FFmpeg /tmp/workdir/VCA-FFmpeg

# nvidia-codec-headers must run before libvmaf (ffnvcodec headers), and all
# deps before ffmpeg — four separate RUN layers (clean per-step failure
# isolation). NOTE: the first COPY above must stay byte-identical to build
# #7's (it still references build_static_libs_rist.sh, which is kept
# unmodified on purpose) so the cached 15-min deps layer is reused. The
# librist step itself now runs build_static_libs_rist2.sh (late COPY below):
# build #7 showed even a fresh buildkit container fails to cd into the
# freshly extracted librist-v0.2.20/ (host kernel 7.0.0-30-generic
# chdir-ENOENT bug, 5/5 attempts); rist2 carries the workaround ladder
# (fresh parent dir, 90 s retries, rename to a fresh dentry slot, re-extract).
RUN chmod +x /tmp/workdir/build_static_libs.sh && /tmp/workdir/build_static_libs.sh
COPY build_static_libs_rist2.sh /tmp/workdir/
RUN chmod +x /tmp/workdir/build_static_libs_rist2.sh && /tmp/workdir/build_static_libs_rist2.sh
COPY build_ffmpeg_debug.sh /tmp/workdir/
RUN chmod +x /tmp/workdir/build_ffmpeg_debug.sh && /tmp/workdir/build_ffmpeg_debug.sh
RUN chmod +x /tmp/workdir/stage_static.sh && /tmp/workdir/stage_static.sh
