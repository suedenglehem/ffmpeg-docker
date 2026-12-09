# Static build of the qp_probe ffmpeg — see build_static_qp.sh (host driver).
#
# Same dep set/feature set as static.Dockerfile (RIST + SRT + CUDA libvmaf +
# full codec set + whisper), statically linked against ALL third-party
# libraries, but the SOURCE is the local ffmpeg-src tree (branch
# qpmap-qp-probe: libavfilter/vf_qp_probe.c — the per-GOP QP-offset actuator
# of the pertitle content-aware bitrate optimizer — plus the roi_side
# libsvtav1 and mpegtsenc edits). No VCA filter in this build.
#
# (Original static.Dockerfile header follows:) Same feature set as build/Dockerfile's
# :latest image (ffmpeg git master + VCA/vca_cuda + ...), statically linked: distro .a files where apt ships
# them, source-built static libs for the noble deps without a usable .a
# (SVT-AV1, dav1d, harfbuzz, vid.stab — pinned to the distro versions; plus
# libunibreak, libzmq-minus-GSSAPI, libudfread in the late layer), and the
# same source deps as the image build (nvidia-codec-headers, kvazaar,
# libvmaf-CUDA, whisper, librist) built as static.
#
# NOT -static against the system C runtime: the NVIDIA driver API (libcuda)
# is shared-object ONLY on Linux (no libcuda.a exists) and ld refuses a .so
# as a symbol provider under -static — so glibc/libstdc++ and libcuda.so.1
# remain dynamic NEEDED entries, as in every standard "static" CUDA binary.
# Output: /out/ = ffmpeg + lib/ (the compat libcuda.so.1 + libvmaf models)
# + provenance; an $ORIGIN/lib RUNPATH is embedded so the binary finds lib/
# next to itself without LD_LIBRARY_PATH. Any Linux with a glibc and the
# NVIDIA driver runs it.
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
## NB (2026-12-04): no libfdk-aac-dev — noble ships 2.0.2, which predates the
## separate fdk-xhe-aac encoder library (needs >= 3.0.0) and whose .pc/headers
## would shadow the source build. fdk-aac 3.0.0 is built by
## build_static_libs_extra.sh.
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
        ${XVIDCORE_PKGS} ${OPENJP_PKGS} ${FREETYPE_PKGS} \
        ${FONTCONFIG_PKGS} ${VIDSTAB_PKGS} ${FRIBIDI_PKGS} ${LIBASS_PKGS} \
        ${AOM_PKGS} ${SVTAV1_PKGS} ${DAV1D_PKGS} ${XAU_PKGS} ${XML2_PKGS} \
        ${BLURAY_PKGS} ${ZMQ_PKGS} ${PNG_PKGS} ${ARIBB24_PKGS} \
        ${ZIMG_PKGS} ${THEORA_PKGS} ${SRT_PKGS} ${LIBDRM_PKGS}

WORKDIR /tmp/workdir
COPY build_static_libs.sh build_static_libs_rist.sh build_static_ffmpeg.sh stage_static.sh static-README.md /tmp/workdir/
# NB: VCA-FFmpeg is COPYed LATE (right before the ffmpeg build RUN, not
# here) — it is only consumed by build_ffmpeg2.sh, so iterating on the VCA
# sources never invalidates the deps/rist/late layers (moved 2026-11-27,
# build #15, after the vf_vca.asm ff_pd_* static-link collision fix).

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
#
# build_ffmpeg2.sh (late COPY below) is the live ffmpeg build:
# build_static_ffmpeg.sh (kept byte-identical in the first COPY for the
# layer-cache key) plus --extra-libs=-lz -lpng16 — the aribb24 static-link
# fix (noble's 1.0.3 aribb24.a needs libpng, its .pc declares none of it;
# see build_ffmpeg2.sh's header).
RUN chmod +x /tmp/workdir/build_static_libs.sh && /tmp/workdir/build_static_libs.sh
COPY build_static_libs_rist2.sh /tmp/workdir/
RUN chmod +x /tmp/workdir/build_static_libs_rist2.sh && /tmp/workdir/build_static_libs_rist2.sh
# Extra codec libs (davs2, xevd, zvbi, fdk-aac 3.0.0 + fdk-xhe-aac,
# SVT-JPEG-XS, vvenc — 2026-12-04): own layer between rist2 and late so the
# late layer's [5] MODLIST closure audit verifies their static tokens. Same
# script + digests as build/Dockerfile's :latest build.
COPY build_static_libs_extra.sh /tmp/workdir/
RUN chmod +x /tmp/workdir/build_static_libs_extra.sh && /tmp/workdir/build_static_libs_extra.sh
# Static-link closure fixups — source builds of the two deps noble ships
# without a usable .a (libunibreak 5.1, libzmq 4.3.5 minus GSSAPI) plus
# .pc patches for -lcuda / -lgcc_s and a full --static closure verify.
# Own late layer so iterating on it never invalidates the deps cache.
COPY build_static_libs_late.sh /tmp/workdir/
RUN chmod +x /tmp/workdir/build_static_libs_late.sh && /tmp/workdir/build_static_libs_late.sh
# Shadow pc tree: pins every -l<name> to an explicit lib<name>.a path — GNU
# ld prefers .so over .a in -l searches, so without it the exe links every
# apt dep dynamically (probe 9 regression, 2026-11-27). Own layer, and it
# must come AFTER the late layer's [4] pc patches (it shadows their output).
COPY build_static_pcs.sh /tmp/workdir/
RUN chmod +x /tmp/workdir/build_static_pcs.sh && /tmp/workdir/build_static_pcs.sh
# x265 ROI lifetime fix (2026-12-09): patched x265 4.2 built from source
# (build/x265-roi-fix) replaces apt's 3.5; shadow x265.pc re-pinned so the
# static ffmpeg links the patched libx265.a. Fixes the qp_probe ROI
# SIGSEGV (recycled Frame with unallocated m_quantOffsets -> memcpy NULL);
# notes in pertitle vendor/x265/roi-fix. Own layer after the pcs layer.
COPY x265-roi-fix /tmp/workdir/x265-roi-fix
COPY build_static_x265qp.sh /tmp/workdir/
RUN chmod +x /tmp/workdir/build_static_x265qp.sh && /tmp/workdir/build_static_x265qp.sh
# qp_probe variant: the ffmpeg-src export (branch qpmap-qp-probe, HEAD +
# uncommitted edits applied) replaces the VCA-FFmpeg + git-master clone.
# Everything ABOVE this line stays byte-identical to static.Dockerfile so
# the cached dep layers (apt + all static libs + shadow pcs) are reused.
COPY ffmpeg-src-qp /tmp/workdir/ffmpeg-src-qp
COPY ffmpeg-src-qp.rev /tmp/workdir/ffmpeg_src_rev.txt
COPY build_ffmpeg_qp.sh /tmp/workdir/
RUN chmod +x /tmp/workdir/build_ffmpeg_qp.sh && /tmp/workdir/build_ffmpeg_qp.sh
RUN chmod +x /tmp/workdir/stage_static.sh && /tmp/workdir/stage_static.sh
