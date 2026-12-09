#!/bin/bash
# Build ffmpeg from the LOCAL qp_probe tree (ffmpeg-docker/ffmpeg-src, branch
# qpmap-qp-probe — libavfilter/vf_qp_probe.c + roi_side/mpegtsenc edits),
# statically linked against every third-party library (see the linking-model
# note below). Container script, run from static-qp.Dockerfile.
# Derived from build_ffmpeg2.sh; deltas: cp -a source export instead of
# git clone, no install_vca.sh, no --enable-libfdk-xhe-aac (option absent
# from this tree's configure).
#
# build_ffmpeg2.sh = build_static_ffmpeg.sh (kept byte-identical in the
# first COPY for the layer-cache key) + the aribb24 static-link fix:
#
#   --extra-libs=.../libz.a --extra-libs=.../libpng16.a --extra-libs=-lm
#
# Why: today's FFmpeg master gates libaribb24 on `aribb24 > 1.0.3` (first
# branch) and only falls back to a no-version pkg-config check under GPL.
# Noble's libaribb24-dev is exactly 1.0.3 with a .pc that has NO Requires /
# Libs.private, so `--pkg-config-flags=--static` adds nothing — and the
# fallback's configure test link (the shadow pcs pin -laribb24 to
# /usr/lib/x86_64-linux-gnu/libaribb24.a) dies on 13 png_* undefined refs
# from libaribb24_la-drcs.o plus sqrt/log2 from libaribb24_la-parser.o.
# All 14 arib_* symbols today's libavcodec/libaribb24.c uses ARE exported by
# the 1.0.3 .a (nm-verified), and the .a's only non-libc deps are those
# png_* symbols + the two math refs, so png16.a + z.a + -lm is the complete
# closure. The main image's ffmpeg was compiled against these same 1.0.3
# headers, so the API surface is proven.
# NOTE the reversed source order: configure's add_extralibs PREPENDS, so
# writing z FIRST puts libpng16.a before its zlib dep on the link line
# (single-pass ld — probe 12's first .a attempt had them reversed and died
# on crc32/inflate undefs). -lm stays a BARE -l: ld prefers the .so over
# the .a in -l searches, and glibc 2.39's static libm.a is BROKEN in a
# hybrid link anyway (its ifunc resolvers reference the glibc-internal
# _dl_x86_cpu_features, which the dynamic libc.so.6 does not export —
# probe 12: e_log2.o -> __log2_ifunc undefined).
#
# Feature set is identical to build_ffmpeg_git.sh; the only differences:
#   --enable-static + --disable-shared   (ffmpeg's own libs build as .a)
#   --pkg-config-flags=--static          (every third-party dep resolves to
#                                         its .a, private libs included)
#   NO -static in the link flags         (linking model: the NVIDIA driver
#                                         API is shared-object ONLY on
#                                         Linux — no libcuda.a exists — and
#                                         ld refuses a .so as a symbol
#                                         provider under -static: "attempted
#                                         static link of dynamic object".
#                                         So the binary is static against
#                                         ALL third-party libs and dynamic
#                                         against exactly glibc/libstdc++
#                                         (present on every Linux) and
#                                         libcuda.so.1 (staged in ./lib))
#   $ORIGIN/lib RUNPATH                   (the NEEDED NVIDIA .so files are
#                                         found in ./lib next to the binary,
#                                         no LD_LIBRARY_PATH needed —
#                                         appended to ffbuild/config.mak
#                                         AFTER configure; passing it via
#                                         --extra-ldflags loses it to
#                                         configure's append() eval, probe 9)
set -e

cd /tmp/workdir
export PREFIX="${PREFIX:-/opt/ffmpeg}"

# ffplay (added 2026-11-29): the static release ships THREE tools —
# ffmpeg + ffprobe + ffplay. SDL2 is ffplay's windowing/audio client and
# the only build dep not already present as a static .a in the image;
# it is installed HERE, inside the ffmpeg-build layer, so the Dockerfile
# and every cached layer above it stay untouched. ffplay therefore links
# dynamically against libSDL2-2.0.so.0 (bundled in ./lib by stage_static.sh,
# resolved via the same $ORIGIN/lib RUNPATH); ffmpeg/ffprobe are unchanged.
# Belt and braces: the late-libs layer already repointed apt at
# mirrors.mit.edu (Canonical's archive is unreachable from this
# network, 2026-11-29) and the file is inherited here — re-run the
# idempotent sed so this layer works even if it is ever built alone.
# Mirror choice (2026-12-09): the late-libs layer pinned mirrors.mit.edu, but
# mit.edu now LAGS its own index (libdbus 1.14.10-4ubuntu4.2 404 on mit.edu,
# 200 on archive.ubuntu.com — probed from this host). Canonical is reachable
# again, so this layer prefers archive.ubuntu.com and falls back to mit.edu.
sed -ri "s#URIs: http://mirrors\.mit\.edu/ubuntu#URIs: http://archive.ubuntu.com/ubuntu#g" /etc/apt/sources.list.d/*.sources 2>/dev/null || true
apt-get -yqq update >/dev/null 2>&1 || true
apt-get install -yq --no-install-recommends libsdl2-dev || {
    echo "=== apt install failed — refresh index, retry, then fall back to mit.edu ==="
    apt-get -qq update && apt-get install -yq --no-install-recommends libsdl2-dev || {
        sed -ri "s#URIs: http://archive\.ubuntu\.com/ubuntu#URIs: http://mirrors.mit.edu/ubuntu#g" /etc/apt/sources.list.d/*.sources 2>/dev/null || true
        apt-get -qq update
        apt-get install -yq --no-install-recommends libsdl2-dev
    }
}

# Shadow pc tree (build_static_pcs.sh): every -l<name> pinned to an explicit
# lib<name>.a path. GNU ld resolves -l<name> by searching -L dirs in
# command-line order and preferring lib<name>.so over lib<name>.a in the
# same dir — noble's -dev packages ship both, so plain -lx264/-lsrt/
# -ldav1d/... would link the distro shared objects (probe 9).
export PKG_CONFIG_PATH="/opt/staticpcs:${PKG_CONFIG_PATH}"

echo "=== Using the qp_probe source tree (ffmpeg-docker/ffmpeg-src, export) ==="
# Source: /dd2/andrei/ffmpeg-docker/ffmpeg-src on branch qpmap-qp-probe,
# exported via `git archive HEAD` + `git diff | git apply` (the uncommitted
# doc/libsvtav1/mpegtsenc edits included). NO git clone, NO VCA: this build
# ships the qp_probe add-on (libavfilter/vf_qp_probe.c), not the VCA filter.
cp -a /tmp/workdir/ffmpeg-src-qp ffmpeg-git
cd ffmpeg-git
echo "FFmpeg qp_probe revision: $(cat /tmp/workdir/ffmpeg_src_rev.txt)"
cp /tmp/workdir/ffmpeg_src_rev.txt /tmp/workdir/ffmpeg_git_rev.txt

# test_ld() (configure:1314-1315; test_host_ld:1847-1848) only sends -l*/.so
# tokens AFTER the test object. The shadow pcs' full-path .a tokens would
# land BEFORE it, and single-pass ld cannot resolve the test's reference
# against an archive scanned before the object that introduces it (probe
# 10: aom "not found using pkg-config"). Add *.a to the after-object glob.
perl -i -pe 's/(filter_out|filter) \x27-l\*\|\*\.so\x27/$1 \x27-l*|*.so|*.a\x27/' configure
grep -qF "filter_out '-l*|*.so|*.a'" configure || { echo "FATAL: test_ld *.a glob patch failed"; exit 1; }

# Global symbol collision (static single-exe link only): libbluray.a
# (noble) defines a GLOBAL, non-static, NON-public dec_init
# (libbluray_la-dec.o, plus a U ref from another member), and today's
# FFmpeg master defines a global dec_init of its own in
# fftools/ffmpeg_dec.c. In the SHARED build the two never meet (separate
# .so's); in the static link ld dies with "multiple definition" (probe 15
# reached this as the first post-configure link failure, 2026-11-27).
# Rename the FFTOOLS side — the tree we build from source — to
# ffmpeg_dec_init (word-boundary, fftools/ only: def + declaration +
# call sites move together; libbluray's internal T/U pair stays intact).
# Idempotent: after the first pass the word is gone and the grep misses.
# NOTE: renaming the libbluray side instead is not available — binutils
# 2.42's objcopy has no --redefine-symbol, and --localize-symbol would
# break the other member's U ref (it would bind to this exe's dec_init).
if grep -rwl 'dec_init' fftools/ 2>/dev/null; then
    grep -rlw 'dec_init' fftools/ | xargs sed -i 's/\bdec_init\b/ffmpeg_dec_init/g'
    echo "=== renamed fftools dec_init -> ffmpeg_dec_init (libbluray.a collision) ==="
else
    echo "=== dec_init: not present in fftools/ (no rename needed) ==="
fi

# qp_probe build: NO VCA install step (the filter is already in the tree).

echo "=== Configure + build ==="
# shellcheck disable=SC2086
# --extra-libs = the aribb24 test-link closure (see the header note):
# libaribb24.a's only non-libc deps are png_* (libpng16.a) and sqrt/log2
# (libm). Two rules shape the list:
#  * add_extralibs PREPENDS — writing libz.a FIRST puts libpng16.a before
#    its zlib dep on the link line (single-pass ld; reversed order died on
#    crc32/inflate undefs, probe 12).
#  * m/dl/pthread/rt are NOT pinned to glibc .a's (see the pcs KEEP list):
#    glibc 2.39's static libm.a is broken in a hybrid link — its ifunc
#    resolvers (e_log2.o -> __log2_ifunc) reference the glibc INTERNAL
#    _dl_x86_cpu_features, which the dynamic libc.so.6 does not export
#    (nm -D: 0) and only static libc.a provides. The stub .so's
#    (libm.so.6 etc.) are the intended dynamic providers; their NEEDED
#    entries are glibc-family and the post-link allowlist below permits
#    libc/libm/libdl/librt/libpthread + libstdc++/libgcc_s + libcuda.
#    -lm is passed bare: ld prefers the .so over the .a in -l searches.
#
# WARNING: NO comment lines INSIDE the backslash continuations below. A
# `\` at end-of-line joins the next physical line into the command, so a
# comment there is swallowed into the command and truncates every flag
# after it (probe 11: the five --extra-libs, --ld=g++ and --prefix
# vanished from the argv — configure ran half-armed and died only at
# aribb24, the first check needing png/m providers).
# The three device disables below are FORCED by the SDL2 install above:
# its X11/ALSA/sndio dev headers would let configure auto-enable ffmpeg's
# OWN capture devices, making the ffmpeg binary itself NEED libX11/
# libasound/... — SEVEN components pull it: x11grab (caught, attempt
# #3); xv_outdev + xcbgrab_indev (caught, attempt #4 — configure
# probes each device independently, disabling x11grab does NOT switch
# the others off); vaapi_x11 + vdpau_x11 (caught, attempt #5 — the
# X11 backends of the autodetected VAAPI/VDPAU; libva-x11.pc drags
# pkg-config x11 → xcb → Xdmcp; the DRM paths stay). ROOT CAUSE (found
# attempt #7): the configure block `if enabled xlib; then check
# xlib_x11 ...` — xlib is AUTODETECT, so once SDL2's dev headers put
# X11 on the machine, xlib probes clean and its -lX11 -lxcb -lXdmcp
# enter the link NO MATTER which devices are disabled: --disable-xlib
# (the real option, line ~348) is the lever; the device disables above
# stay as explicit belt. .so's a headless
# server may not even have, and $ORIGIN/lib only rescues what
# stage_static bundles. ffplay needs none of them: it plays via SDL2.
#
# vaapi_x11/vdpau_x11 are NOT configure options (attempt #6 died on
# "Unknown option --disable-vaapi_x11") — they are autodetect
# components gated on pkg-config checks. The lever: hide libva's X11
# backend .pc from every search dir (from the shadow pcs tree first)
# so configure can only find libva-DRM. vdpau never appeared at all
# (no libvdpau in this image), so its gate is moot; the .so's SDL2
# dlopens at RUNTIME (ffplay) are untouched — this only prunes
# configure-time detection for ffmpeg/ffprobe/ffplay's own links.
for _pcd in ${PKG_CONFIG_PATH//:/ }; do rm -f "$_pcd/libva-x11.pc"; done
test -z "$(pkg-config --list-all 2>/dev/null | grep '^libva-x11')" \
    || { echo "FATAL: libva-x11.pc still visible to pkg-config"; exit 1; }
# x265 4.2 is built with -ffast-math: its static lib calls vectorized math
# symbols (_ZGVeN8v_*) that only libmvec provides. Pin libmvec STATICALLY
# (full-path .a, same pattern as libz/libpng above) so the link gate below
# sees no libmvec.so.1 NEEDED entry.
test -f /usr/lib/x86_64-linux-gnu/libmvec.a \
    || { echo "FATAL: /usr/lib/x86_64-linux-gnu/libmvec.a missing (libc6-dev)"; exit 1; }
./configure --disable-debug \
    --disable-doc \
    --enable-ffplay \
    --disable-xlib \
    --disable-indev=x11grab --disable-indev=xcbgrab \
    --disable-outdev=xv \
    --disable-indev=alsa --disable-outdev=alsa \
    --disable-indev=sndio --disable-outdev=sndio \
    --enable-static \
    --disable-shared \
    --pkg-config-flags=--static \
    --enable-cuda-nvcc \
    --nvccflags='-gencode arch=compute_75,code=compute_75 -O2' \
    --enable-cuvid \
    --enable-fontconfig \
    --enable-gpl \
    --enable-libaom \
    --enable-libaribb24 \
    --enable-libass \
    --enable-libbluray \
    --enable-libdav1d \
    --enable-libdavs2 \
    --enable-libfdk-aac \
    --enable-libfontconfig \
    --enable-libfreetype \
    --enable-libfribidi \
    --enable-libharfbuzz \
    --enable-libkvazaar \
    --enable-libmp3lame \
    --enable-libnpp \
    --enable-libopencore-amrnb \
    --enable-libopencore-amrwb \
    --enable-libopenjpeg \
    --enable-libopus \
    --enable-libsrt \
    --enable-librist \
    --enable-libsvtav1 \
    --enable-libsvtjpegxs \
    --enable-libtheora \
    --enable-libvidstab \
    --enable-libvmaf \
    --enable-libvorbis \
    --enable-libvpx \
    --enable-libvvenc \
    --enable-libwebp \
    --enable-libx264 \
    --enable-libx265 \
    --enable-libxevd \
    --enable-libxvid \
    --enable-libzimg \
    --enable-libzmq \
    --enable-libzvbi \
    --enable-nonfree \
    --enable-nvenc \
    --enable-openssl \
    --enable-small \
    --enable-version3 \
    --enable-whisper \
    --extra-cflags="-I${PREFIX}/include -I${PREFIX}/include/ffnvcodec -I/usr/local/cuda/include/ -I/usr/include/x86_64-linux-gnu" \
    --extra-ldflags="-L${PREFIX}/lib -L/usr/local/cuda/lib64 -L/usr/local/cuda/lib32/ -L/usr/lib/x86_64-linux-gnu" \
    --extra-libs=/usr/lib/x86_64-linux-gnu/libz.a \
    --extra-libs=/usr/lib/x86_64-linux-gnu/libpng16.a \
    --extra-libs=-lm \
    --extra-libs=/usr/lib/x86_64-linux-gnu/libmvec.a \
    --ld=g++ \
    --prefix="${PREFIX}"

# Guard against a truncated configure invocation (probe 11's bug class, see
# the WARNING above): the argv echo on line 1 of ffbuild/config.log must
# carry the flags that carry the static-link contract. A configure that
# SUCCEEDS half-armed is the dangerous case — it would build to the default
# prefix with the dynamic distro .so's.
grep -q -- '--extra-libs=/usr/lib/x86_64-linux-gnu/libpng16.a' ffbuild/config.log \
    || { echo "FATAL: --extra-libs missing from configure argv (truncated invocation)"; exit 1; }
grep -q -- "--prefix=${PREFIX}" ffbuild/config.log \
    || { echo "FATAL: --prefix missing from configure argv (truncated invocation)"; exit 1; }
grep -q -- '--extra-libs=/usr/lib/x86_64-linux-gnu/libmvec.a' ffbuild/config.log \
    || { echo "FATAL: --extra-libs libmvec pin missing from configure argv"; exit 1; }

# $ORIGIN/lib RUNPATH — appended to ffbuild/config.mak AFTER configure, NOT
# passed via --extra-ldflags: that value dies in the expansion chain.
# configure's append() EVALs its args (probe 9: the literal $ORIGIN in our
# argv was re-expanded as an unset shell variable and the rpath came out as
# -Wl,-rpath,/lib) and even a surviving $ would be eaten twice more, by
# make and by the recipe shell. The config.mak file must contain \$$ORIGIN:
# make turns $$ into $ (the recipe then carries \$ORIGIN) and the recipe
# shell turns \$ into a literal $ for ld.
echo 'LDFLAGS += -Wl,-rpath,\$$ORIGIN/lib' >> ffbuild/config.mak

# Configure-injected BARE -l tokens -> full-path .a (post-configure
# config.mak rewrite, probe 15's four NEEDED stragglers, 2026-11-27).
# FFmpeg's configure adds four bare -l tokens that no .pc controls:
#   stdatomic_extralibs: the "try with -latomic first" loop (configure
#       ~line 7055) succeeds WITH -latomic on noble, and the bare token
#       is then appended to EVERY component's EXTRALIBS (probe 15's
#       libatomic.so.1 — the .a lives only in the gcc private dir, not on
#       the -L search path, so the bare -l finds only the .so).
#   bzlib / lzma: autodetected (noble ships headers + .so's; configure
#       ~line 7242: check_lib adds bare -lbz2 / -llzma to the components
#       that use them — probe 15's libbz2.so.1.0 / liblzma.so.5).
#   xvid: no .pc at all; configure's check does a bare -lxvidcore link
#       test and adds the bare -l (probe 15's libxvidcore.so.4).
# These land in the per-target EXTRALIBS-<comp> lines, which ffbuild/
# common.mak:215 scans BEFORE the global EXTRALIBS (so a global
# --extra-libs pin would be too late in the one-pass archive scan), and
# GNU ld's -l search prefers lib<name>.so over lib<name>.a in the same
# dir. Rewrite the tokens IN PLACE in config.mak — the file make links
# from. The full-path .a is scanned at the token's own position, i.e.
# after the objects/archives that reference its symbols.
ATOMIC_A="$(find /usr/lib/gcc -name libatomic.a 2>/dev/null | head -1)"
BZ2_A=/usr/lib/x86_64-linux-gnu/libbz2.a
LZMA_A=/usr/lib/x86_64-linux-gnu/liblzma.a
XVID_A=/usr/lib/x86_64-linux-gnu/libxvidcore.a
# qp_probe tree delta (2026-12-09): this tree's configure detects lame with a
# BARE token (configure:7398 `require "libmp3lame >= 3.98.3" lame/lame.h
# lame_set_VBR_quality -lmp3lame`) — master uses pkg-config, which is why
# build16 never saw it. Bare -lmp3lame resolved to the distro .so (the gate
# caught NEEDED libmp3lame.so.0); libmp3lame.a ships in noble's libmp3lame-dev.
LAME_A=/usr/lib/x86_64-linux-gnu/libmp3lame.a
for f in "${ATOMIC_A}" "${BZ2_A}" "${LZMA_A}" "${XVID_A}" "${LAME_A}"; do
    test -n "${f}" && test -f "${f}" || { echo "FATAL: static archive missing: '${f}'"; exit 1; }
done
sed -i "s| -latomic | ${ATOMIC_A} |g; s| -latomic\$| ${ATOMIC_A}|" ffbuild/config.mak
sed -i "s| -lbz2 | ${BZ2_A} |g; s| -lbz2\$| ${BZ2_A}|" ffbuild/config.mak
sed -i "s| -llzma | ${LZMA_A} |g; s| -llzma\$| ${LZMA_A}|" ffbuild/config.mak
sed -i "s| -lxvidcore | ${XVID_A} |g; s| -lxvidcore\$| ${XVID_A}|" ffbuild/config.mak
sed -i "s| -lmp3lame | ${LAME_A} |g; s| -lmp3lame\$| ${LAME_A}|" ffbuild/config.mak
# Gate: the bare tokens must be gone from the lines that reach the link —
# a surviving token (or a NEW one configure adds in a master update)
# means a distro .so NEEDED at final link.
if grep -nE '(^|[ =])-(l?atomic|lbz2|llzma|lxvidcore|lmp3lame)( |$)' ffbuild/config.mak; then
    echo "FATAL: bare -latomic/-lbz2/-llzma/-lxvidcore/-lmp3lame survived the config.mak rewrite (new configure token? pin it above):"
    exit 1
fi

# Sanity BEFORE spending ~30 min in make: the rpath append landed, and
# -static must NOT be present in LDFLAGS (the driver is .so-only on Linux —
# ld refuses a .so as a symbol provider under -static). NB: scope each grep
# to the exact config.mak line it means — the FFMPEG_CONFIGURATION= echo
# line carries the raw configure argv (including --enable-static /
# --pkg-config-flags=--static) and would false-positive a whole-file grep
# (probe 9's rpath check did exactly that).
grep '^LDFLAGS' ffbuild/config.mak
grep "^LDFLAGS +=" ffbuild/config.mak | grep -qF -- '-Wl,-rpath,\$$ORIGIN/lib' || { echo "FATAL: \$ORIGIN rpath append missing from config.mak"; exit 1; }
if grep "^LDFLAGS='" ffbuild/config.mak | grep -q -- '-static'; then echo "FATAL: -static in LDFLAGS (driver is .so-only on Linux)"; exit 1; fi

# NOTE: separate commands, not an &&-chain: a failing LHS of && is exempt
# from set -e, which silently skipped steps when compilation failed.
make
make install
make tools/zmqsend
cp -av tools/zmqsend ${PREFIX}/bin/
make distclean
hash -r
cd tools
make qt-faststart
cp qt-faststart ${PREFIX}/bin/
cd ..

echo "=== static ffmpeg qp_probe build complete ==="
file ${PREFIX}/bin/ffmpeg
readelf -d ${PREFIX}/bin/ffmpeg | grep -E 'NEEDED|RUNPATH|RPATH' || true

# Final static-link gates, PER TOOL — ffmpeg/ffprobe strict, ffplay + its
# SDL2 family (the windowing/audio backends every desktop Linux ships;
# anything else is still a codec slip and stays FATAL). See below.
FFPLAY_EXTRA='libSDL2-2.0|libdecor-0|libX11|libXext|libXcursor|libXfixes|libXi|libXinerama|libXrandr|libXrender|libXss|libXv|libxcb|libXau|libXdmcp|libasound|libpulse|libpulse-simple|libpulse-mainloop-glib|libsndfile|libFLAC|libvorbis|libvorbisenc|libogg|libspeex|libasyncns|libdbus-1|libsystemd|libapparmor|libmount|libblkid|libselinux|libcap|libffi|libpcre2-8|libGL|libEGL|libGLESv2|libOpenGL|libglapi|libdrm|libgbm|libwayland-client|libwayland-cursor|libwayland-egl|libxkbcommon|libusb-1.0|libudev|libexpat|libsamplerate'
for TOOL in ffmpeg ffprobe ffplay; do
    BIN="${PREFIX}/bin/${TOOL}"
    test -x "${BIN}" || { echo "FATAL: ${BIN} not installed (tool not built?)"; exit 1; }
    readelf -d "${BIN}" | grep '(RUNPATH)' | grep -qF '$ORIGIN/lib' \
        || { echo "FATAL: \$ORIGIN/lib missing from RUNPATH of ${TOOL}"; exit 1; }
    ALLOW='^(libc|libm|libdl|librt|libpthread|libstdc\+\+|libgcc_s|libcuda|ld-linux-x86-64)\.so'
    [ "${TOOL}" = ffplay ] && ALLOW="${ALLOW}|^(${FFPLAY_EXTRA})\.so"
    BADNEEDED_TOOL="$(readelf -d "${BIN}" | grep '(NEEDED)' \
        | sed 's/.*Shared library: \[\(.*\)\].*/\1/' \
        | grep -vE "${ALLOW}" || true)"
    if [ -n "${BADNEEDED_TOOL}" ]; then
        echo "FATAL: unexpected dynamic NEEDED entries in ${TOOL} (must be static):"
        echo "${BADNEEDED_TOOL}"
        exit 1
    fi
    echo "=== ${TOOL}: static link gate OK ==="
done

# Original single-tool gate documentation (kept for the probe history):
# Final static-link gates (the checks that would have caught probe 9's
# false pass — PROBE EXIT 0 on a ~50-NEEDED hybrid binary):
# (a) RUNPATH must contain $ORIGIN/lib — the staged ./lib (compat
#     libcuda.so.1 + vmaf models) resolves relative to the binary.
readelf -d ${PREFIX}/bin/ffmpeg | grep '(RUNPATH)' | grep -qF '$ORIGIN/lib' \
    || { echo "FATAL: \$ORIGIN/lib missing from RUNPATH"; exit 1; }
# (b) static against EVERY third-party lib: the only allowed NEEDED
#     entries are the glibc-family runtimes (present on every Linux; the
#     glibc stubs — m/dl/rt/pthread — are dynamic BY DESIGN in the hybrid
#     model: static libm.a is broken against a dynamic libc, see the
#     header) + the C++ runtimes + the NVIDIA driver (.so-only on Linux,
#     staged in ./lib) + ld-linux-x86-64.so.2 — glibc's own dynamic
#     loader, present by definition on every x86-64 glibc system (the
#     exe's PT_INTERP points at it); probe 15 produced a NEEDED on it
#     whose source no micro-link could reproduce (no pc mentions it, no
#     transitive NEEDED carries it), but it is glibc family and harmless.
#     Anything else = an -l resolved to a distro .so
#     (see build_static_pcs.sh's header) — FATAL here, not at release time.
BADNEEDED="$(readelf -d ${PREFIX}/bin/ffmpeg | grep '(NEEDED)' \
    | sed 's/.*Shared library: \[\(.*\)\].*/\1/' \
    | grep -vE '^(libc|libm|libdl|librt|libpthread|libstdc\+\+|libgcc_s|libcuda|ld-linux-x86-64)\.so' || true)"
if [ -n "${BADNEEDED}" ]; then
    echo "FATAL: unexpected dynamic NEEDED entries (must be static):"
    echo "${BADNEEDED}"
    exit 1
fi
echo "=== static link gates OK (NEEDED = glibc family + C++ runtime + libcuda only) ==="
