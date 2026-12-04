#!/usr/bin/env bash
# Extra codec libraries (2026-12-04, user ask): davs2 (AVS2), xevd (MPEG-5
# EVC), zvbi (DVB teletext), fdk-aac 3.0.0 + fdk-xhe-aac (xHE-AAC encoder),
# SVT-JPEG-XS (JPEG XS), vvenc (H.266/VVC) — built STATIC + PIC into ${PREFIX}
# so both pipelines get identical libs from identical digests:
#   - build/static.Dockerfile  (static bundle; closure pinned by
#                                build_static_pcs.sh's shadow tree)
#   - build/Dockerfile         (the :latest image; static .a's into
#                                ${PREFIX} = no new runtime .so deps)
#
# FFmpeg-master detection facts this satisfies (configure 2c28a8c9, 2026-12):
#   libdavs2      davs2 >= 1.6.0        davs2.h              davs2_decoder_open
#   libxevd       xevd >= 0.4.1         xevd.h               xevd_decode
#   libzvbi       zvbi-0.2 (hdr >=0.2.28) libzvbi.h          vbi_decoder_new
#   libfdk-aac    fdk-aac               fdk-aac/libfdk-...   (plain AAC path)
#   libfdk-xhe-aac fdk-xhe-aac          fdk-xhe-aac/xHEAACEnc.h IIS_xHEAACEnc_Open
#   libsvtjpegxs  SvtJpegxs >= 0.10.0   SvtJpegxsEnc.h       svt_jpeg_xs_encoder_init
#   libvvenc      libvvenc >= 1.6.1     vvenc/vvenc.h        vvenc_get_version
# Every lib below installs its own .pc (verified upstream 2026-12-04) — no
# hand-written pkg-config files needed.
#
# fdk-aac REPLACES the distro package (noble libfdk-aac-dev = 2.0.2: predates
# the separate fdk-xhe-aac encoder library, which only exists >= 3.0.0, and
# its .pc/headers would shadow or be shadowed by this build). Both Dockerfiles
# now leave libfdk-aac-dev out of apt; the defensive rm below covers leftovers
# from an older cache layer.
set -e

cd /tmp/workdir
export PREFIX="${PREFIX:-/opt/ffmpeg}"
J="$(nproc --all)"

# chdir-ENOENT insurance (same kernel bug as the librist layer, see
# build_static_libs_rist2.sh): fresh buildkit containers can fail to cd into
# a freshly extracted dir.
cdsafe() {
    local i
    for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
        cd "$1" && return 0
        sleep 1
    done
    echo "FATAL: cannot cd into $1 after 12 retries" >&2
    ls -la >&2
    return 1
}

get() { # url file sha256
    curl -fsSL -o "$2" "$1"
    echo "$3  $2" | sha256sum -c -
}

# ------------------------------------------------------------------ fdk-aac
echo "=== [extra] fdk-aac 3.0.0 + fdk-xhe-aac (static, replaces apt 2.0.2) ==="
# defensive: kill distro leftovers so an old cache layer can't shadow
rm -f /usr/lib/x86_64-linux-gnu/libfdk-aac.so* \
      /usr/lib/x86_64-linux-gnu/pkgconfig/fdk-aac.pc
rm -rf /usr/include/fdk-aac /usr/include/fdk-xhe-aac
get https://github.com/mstorsjo/fdk-aac/archive/refs/tags/v3.0.0.tar.gz fdk-aac-3.0.0.tar.gz 8538ea8f0f9915e460c106a13e1866a9e13c7ee48c1b67d0b2cf7b4e8159bd1a
tar xzf fdk-aac-3.0.0.tar.gz
cdsafe fdk-aac-3.0.0
[ -f configure ] || autoreconf -fiv
./configure --prefix="${PREFIX}" --enable-static --disable-shared --with-pic
make -j"${J}"
make install
cd /tmp/workdir
test -f "${PREFIX}/lib/libfdk-aac.a"
test -f "${PREFIX}/lib/libfdk-xhe-aac.a"
test -f "${PREFIX}/lib/pkgconfig/fdk-aac.pc"
test -f "${PREFIX}/lib/pkgconfig/fdk-xhe-aac.pc"
test -f "${PREFIX}/include/fdk-xhe-aac/xHEAACEnc.h"
echo "=== [extra] fdk-aac $(pkg-config --modversion fdk-aac) + fdk-xhe-aac $(pkg-config --modversion fdk-xhe-aac) done ==="
rm -rf fdk-aac-3.0.0*

# ------------------------------------------------------------------- davs2
echo "=== [extra] davs2 1.7 (AVS2 decoder, static+PIC) ==="
get https://github.com/pkuvcl/davs2/archive/refs/tags/1.7.tar.gz davs2-1.7.tar.gz b697d0b376a1c7f7eda3a4cc6d29707c8154c4774358303653f0a9727f923cc8
tar xzf davs2-1.7.tar.gz
cdsafe davs2-1.7
# NB: davs2's Makefile, config.guess/sub all live in build/linux, and its
# configure resolves ../../source + ${BUILDPATH} relative to the CWD — so
# it MUST be run from build/linux (a root-level invocation dies with
# phantom "config.guess/version.sh/Makefile missing", build 2026-12-04).
cd build/linux
bash ./configure --prefix="${PREFIX}" --enable-pic --disable-cli   # bash, not sh: needs [[ ]]
make -j"${J}"
make install-lib-static
cd /tmp/workdir
test -f "${PREFIX}/lib/libdavs2.a"
test -f "${PREFIX}/lib/pkgconfig/davs2.pc"
test -f "${PREFIX}/include/davs2.h"
echo "=== [extra] davs2 $(pkg-config --modversion davs2) done ==="
rm -rf davs2-1.7*

# -------------------------------------------------------------------- xevd
echo "=== [extra] xevd 0.8.0 (MPEG-5 EVC decoder, static+PIC) ==="
get https://github.com/mpeg5/xevd/archive/refs/tags/v0.8.0.tar.gz xevd-0.8.0.tar.gz 258d626fbb6c7ea1677b4fb0ffed3eaca2ec312810d6a76f67359fdc16068472
tar xzf xevd-0.8.0.tar.gz
cdsafe xevd-0.8.0
cmake -B build -S . -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF
cmake --build build -j"${J}"
cmake --install build
# xevd's CMake ignores BUILD_SHARED_LIBS=OFF: it installs .so files anyway
# AND parks the static archive in ${PREFIX}/lib/xevd/ (probe 2026-12-04,
# host + container identical). Normalize: .a into lib/ (assert below, and
# the shadow-pc/.a lookups find it), drop the .so's (forces static -lxevd
# on both pipelines, keeps the static bundle's NEEDED gate clean), drop the
# demo app, strip the pc's now-stale -L${libdir}/xevd pointer.
test -f "${PREFIX}/lib/xevd/libxevd.a"
mv -f "${PREFIX}/lib/xevd/libxevd.a" "${PREFIX}/lib/"
rmdir "${PREFIX}/lib/xevd" 2>/dev/null || true
rm -f "${PREFIX}/lib/libxevd.so"* "${PREFIX}/bin/xevd_app"
sed -i 's|-L${libdir}/xevd *||' "${PREFIX}/lib/pkgconfig/xevd.pc"
cd /tmp/workdir
test -f "${PREFIX}/lib/libxevd.a"
test -f "${PREFIX}/lib/pkgconfig/xevd.pc"
echo "=== [extra] xevd $(pkg-config --modversion xevd) done ==="
rm -rf xevd-0.8.0*

# -------------------------------------------------------------------- zvbi
echo "=== [extra] zvbi 0.2.46 (VBI/DVB teletext, static) ==="
# autopoint: its own package on noble (the host had it, the container didn't
# — build #4); gettext: the AM_ICONV/AM_GNU_GETTEXT m4s autoreconf needs.
apt-get install -yq --no-install-recommends gettext autopoint
get https://github.com/zapping-vbi/zvbi/archive/refs/tags/v0.2.46.tar.gz zvbi-0.2.46.tar.gz 817a26118e2654155ee761cd39414885986a4315fdb6617af5314090ddfffd10
tar xzf zvbi-0.2.46.tar.gz
cdsafe zvbi-0.2.46
autoreconf -fiv   # NOT autogen.sh: it gtkdocize's, which we neither have nor need
# PIC is mandatory: the :latest image links these archives into
# libavcodec.so, and zvbi's default non-PIC objects die there with
# "R_X86_64_PC32 against stderr ... recompile with -fPIC" (docker build
# 2026-12-04). Belt: --with-pic (libtool) + explicit -fPIC in CFLAGS.
CFLAGS="-O2 -fPIC" ./configure --prefix="${PREFIX}" \
    --enable-static --disable-shared --with-pic \
    --disable-nls --disable-rpath --disable-dependency-tracking \
    --disable-tests --disable-examples --disable-proxy \
    --disable-v4l --disable-dvb --disable-bktr
make -j"${J}"
make install
cd /tmp/workdir
test -f "${PREFIX}/lib/libzvbi.a"
test -f "${PREFIX}/lib/pkgconfig/zvbi-0.2.pc"
test -f "${PREFIX}/include/libzvbi.h"
echo "=== [extra] zvbi $(pkg-config --modversion zvbi-0.2) done ==="
rm -rf zvbi-0.2.46*

# -------------------------------------------------------------- SVT-JPEG-XS
echo "=== [extra] SVT-JPEG-XS 0.10.0 (JPEG XS enc+dec, static+PIC) ==="
get https://github.com/OpenVisualCloud/SVT-JPEG-XS/archive/refs/tags/v0.10.0.tar.gz svtjpegxs-0.10.0.tar.gz ae04de9afe2c086a15da85ff7473ec1db127c380081c11c8860f958e8454f0ff
tar xzf svtjpegxs-0.10.0.tar.gz
cdsafe SVT-JPEG-XS-0.10.0
cmake -B build -S . -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF -DBUILD_APPS=OFF
cmake --build build -j"${J}"
cmake --install build
cd /tmp/workdir
test -f "${PREFIX}/lib/libSvtJpegxs.a"
test -f "${PREFIX}/lib/pkgconfig/SvtJpegxs.pc"
echo "=== [extra] SvtJpegxs $(pkg-config --modversion SvtJpegxs) done ==="
rm -rf svtjpegxs-0.10.0* SVT-JPEG-XS-0.10.0

# -------------------------------------------------------------------- vvenc
echo "=== [extra] vvenc 1.14.0 (H.266/VVC encoder, static; PIC forced upstream) ==="
get https://github.com/fraunhoferhhi/vvenc/archive/refs/tags/v1.14.0.tar.gz vvenc-1.14.0.tar.gz dd43d061d59dbc0d9b9ae5b99cb40672877dd811646228938f065798939ee174
tar xzf vvenc-1.14.0.tar.gz
cdsafe vvenc-1.14.0
cmake -B build -S . -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DVVENC_LIBRARY_ONLY=ON \
    -DVVENC_ENABLE_LINK_TIME_OPT=OFF \
    -DVVENC_ENABLE_WERROR=OFF
cmake --build build -j"${J}"
cmake --install build
cd /tmp/workdir
test -f "${PREFIX}/lib/libvvenc.a"
test -f "${PREFIX}/lib/pkgconfig/libvvenc.pc"
test -f "${PREFIX}/include/vvenc/vvenc.h"
echo "=== [extra] libvvenc $(pkg-config --modversion libvvenc) done ==="
rm -rf vvenc-1.14.0*

# ------------------------------------------------------- pc normalization
# SvtJpegxs.pc ships prefix=${pcfiledir}/../../ — a relocatable pc. The
# static pipeline COPIES pcs into the /opt/staticpcs shadow tree
# (build_static_pcs.sh), which re-roots ${pcfiledir} and silently breaks
# every -I/-L derived from it (FFmpeg configure: "SvtJpegxs >= 0.10.0 not
# found using pkg-config", build #5 2026-12-04). Normalize any such pc to
# the absolute install prefix so it survives a copy; covers the other five
# (already absolute) as a no-op and future CMake upgrades.
for pc in "${PREFIX}"/lib*/pkgconfig/*.pc; do
    [ -f "${pc}" ] || continue
    grep -q 'pcfiledir' "${pc}" || continue
    sed -i "s|^\(prefix=\).*|\1${PREFIX}|" "${pc}"
    echo "=== [extra] normalized pcfiledir prefix: ${pc##*/} ==="
done
pkg-config --exists 'SvtJpegxs >= 0.10.0'   # post-normalization sanity (set -e)
echo "=== [extra] all codec extras built ==="
