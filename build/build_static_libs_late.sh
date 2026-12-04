#!/usr/bin/env bash
# Static-link closure fixups — own Dockerfile layer (after
# build_static_libs.sh + build_static_libs_rist2.sh, before the ffmpeg build).
#
# Why this layer exists: build #9 passed aribb24 and died at
#   ERROR: libass >= 0.11.0 not found using pkg-config
# because libass's `pkg-config --static` closure needs -lunibreak and noble
# ships libunibreak as .so ONLY. A full audit of every module's --static
# closure (2026-11-27) found further landmines, all fixed here; build
# #10's first verify pass (2026-11-27) then caught two more: libbluray's
# closure carries -llzma (via libxml2.pc's Libs.private), and libbluray.a
# genuinely references udf_dir_open / udf_file_open (13 nm-verified
# undefineds) with no .a for libudfread on noble. All fixed here:
#
#   [1] libunibreak 5.1 (noble 5.1-2build1 via apt-get source) — libass's
#       --static closure requires it, no .a on noble. autotools/libtool
#       (AM_PROG_LIBTOOL, lib_LTLIBRARIES): --disable-shared --enable-static.
#       Proven in a dry run 2026-11-27.
#   [2] libzmq 4.3.5 (official zeromq release tarball, pinned sha256) —
#       noble's apt libzmq.a has Requires.private krb5-gssapi/openpgm/norm,
#       noble ships NO krb5 static archives, and the gssapi mechanism
#       symbols are genuinely referenced from apt's zmq.a (cannot be
#       stripped from the .pc). The vanilla 4.3.5 CMake build has no GSSAPI
#       detection path at all (gssapi_*.hpp sources are #ifdef-gated and
#       the build never defines the macro) -> ZERO gssapi refs. WITH_OPENPGM
#       / WITH_NORM stay off (ffmpeg's zmq protocol only speaks tcp/ipc);
#       CURVE+libsodium on for parity with apt's build (libsodium.a ships).
#       Proven dry run 2026-11-27: static closure =
#       -lzmq -lstdc++ -lrt -lbsd -lmd -lsodium -pthread, all .a present.
#   [3] libudfread 1.1.2 (noble 1.1.2-1build1 via apt-get source; the
#       libudfread-dev package ships NO .a) — libbluray.a references
#       udf_dir_open et al., so -ludfread must resolve to a real archive.
#       Proven in a dry run 2026-11-27.
#   [4] .pc patches — three .pc files point their --static closure at libs
#       with no .a on noble:
#       libvmaf.pc  -lcuda (no libcuda.a; vmaf.a genuinely references the
#                   driver API: cuDeviceGetCount, cuCtxSynchronize, ...)
#                   -> full path /usr/local/cuda/compat/libcuda.so.1.
#                   An explicit .so path links as a NEEDED entry even
#                   under -static (same design as the staged lib/ bundle).
#       srt.pc,
#       haisrt.pc   Libs.private carries -lgcc_s -lgcc (no libgcc_s.a on
#                   noble) -> -lstdc++ -lm -lc (the g++ driver — ffmpeg
#                   links with --ld=g++ — supplies the C/C++ runtimes).
#       x265.pc     same -lgcc_s/-lgcc -> -lstdc++ -lm -lrt -ldl -lnuma
#   [5] verify: every -l and every explicit path in the `pkg-config
#       --libs --static` closure of every module ffmpeg's configure probes
#       must resolve to a .a (or an existing file); modules ffmpeg probes
#       without pkg-config (xvidcore) fall back to a direct .a check.
#       FATAL otherwise — before spending ~30 min on an ffmpeg make that
#       would only die at the final link.
#
# Layer-cache note: this script is a LATE COPY in static.Dockerfile (after
# the 15-min deps layer), so iterating on it never invalidates the deps
# cache; the first COPY group stays byte-identical to build #7's.
set -e

cd /tmp/workdir
export PREFIX="${PREFIX:-/opt/ffmpeg}"

# [0] apt-get source needs deb-src; the CUDA base image ships without it
#     (noble DEB822 format: append to each stanza's Types: line).
#     CRITICAL: preserve the existing value — `s/^(Types:).*$/\1 deb-src/`
#     clobbers "deb" into "deb-src" (the capture is only "Types:"), which
#     makes apt update fetch Sources only and garbage-collect the binary
#     index, so any later `apt-get install` says "Unable to locate package"
#     (build #11). The /deb-src/! guard makes the append idempotent.
# 2026-11-29: Canonical's own archive (archive/security.ubuntu.com) is
# unreachable from this network — apt inside the build dies with
# "Connection failed" and even the cached-lists fallback cannot fetch
# the .debs (build #12 attempt, layer 14). Point apt at a reachable
# full mirror (source indices verified: dists/noble/main/source/*)
# BEFORE the first update; apt-get source below uses these URIs too,
# and every later layer inherits this file (so build_ffmpeg2.sh's apt
# lands on the mirror as well).
sed -ri "s#URIs: http://(archive|security)\.ubuntu\.com/ubuntu#URIs: http://mirrors.mit.edu/ubuntu#g" /etc/apt/sources.list.d/*.sources
sed -ri "/^Types:/ { /deb-src/! s/$/ deb-src/ }" /etc/apt/sources.list.d/*.sources
apt-get update -qq
# liblzma.a — libxml2.pc's --static closure carries -lz -llzma, which lands
# in libbluray's closure via Requires.private. Installed here (not in the
# deps layer) so the cached deps layer stays untouched.
apt-get install -yq --no-install-recommends liblzma-dev
test -f /usr/lib/x86_64-linux-gnu/liblzma.a

# [1] libunibreak 5.1 (noble's 5.1-2build1, source from the distro archive)
mkdir -p /tmp/ubsrc && cd /tmp/ubsrc
apt-get source libunibreak
cd libunibreak-5.1
./autogen.sh
./configure --prefix="${PREFIX}" --disable-shared --enable-static
make -j"$(nproc --all)"
make install
cd /tmp
test -f "${PREFIX}/lib/libunibreak.a"
test -f "${PREFIX}/lib/pkgconfig/libunibreak.pc"
echo "=== libunibreak $(pkg-config --modversion libunibreak) (static) done ==="

# [2] libzmq 4.3.5 (official zeromq release; GSSAPI/PGM/NORM off)
ZMQ_TGZ=/tmp/zeromq-4.3.5.tar.gz
curl -fsSL -o "${ZMQ_TGZ}" \
    https://github.com/zeromq/libzmq/releases/download/v4.3.5/zeromq-4.3.5.tar.gz
echo "6653ef5910f17954861fe72332e68b03ca6e4d9c7160eb3a8de5a5a913bfab43  ${ZMQ_TGZ}" | sha256sum -c -
mkdir -p /tmp/zmqsrc && tar xzf "${ZMQ_TGZ}" -C /tmp/zmqsrc
cd /tmp/zmqsrc/zeromq-4.3.5
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="${PREFIX}" \
    -DBUILD_SHARED=OFF \
    -DWITH_DOCS=OFF -DWITH_PERF_TOOL=OFF \
    -DWITH_OPENPGM=OFF -DWITH_NORM=OFF \
    -DENABLE_CURVE=ON -DWITH_LIBSODIUM=ON
cmake --build build -j"$(nproc --all)"
cmake --install build
cd /tmp
test -f "${PREFIX}/lib/libzmq.a"
test -f "${PREFIX}/lib/pkgconfig/libzmq.pc"
# the whole point of rebuilding zmq: no gssapi/krb5 refs may remain
if nm -A -u "${PREFIX}/lib/libzmq.a" 2>/dev/null | grep -qiE "gss|krb5"; then
    echo "FATAL: libzmq.a still references gssapi/krb5 symbols" >&2
    nm -A -u "${PREFIX}/lib/libzmq.a" | grep -iE "gss|krb5" | head >&2
    exit 1
fi
echo "=== libzmq $(pkg-config --modversion libzmq) (static, no gssapi) done ==="
rm -rf /tmp/zmqsrc /tmp/ubsrc "${ZMQ_TGZ}"

# [3] libudfread 1.1.2 (noble's 1.1.2-1build1 via apt-get source; the
#     libudfread-dev package ships no .a)
mkdir -p /tmp/udfsrc && cd /tmp/udfsrc
apt-get source libudfread
cd libudfread-1.1.2
./bootstrap
./configure --prefix="${PREFIX}" --disable-shared --enable-static
make -j"$(nproc --all)"
make install
cd /tmp
test -f "${PREFIX}/lib/libudfread.a"
test -f "${PREFIX}/lib/pkgconfig/libudfread.pc"
echo "=== libudfread $(pkg-config --modversion libudfread) (static) done ==="
rm -rf /tmp/udfsrc

# [4] .pc patches
VPC="$(find "${PREFIX}" -name libvmaf.pc | head -1)"
test -n "${VPC}"
sed -i 's| -lcuda | /usr/local/cuda/compat/libcuda.so.1 |' "${VPC}"
grep -q "compat/libcuda.so.1" "${VPC}"
# --no-as-needed, FIRST in Libs: (idempotent). ffmpeg's configure appends
# -Wl,--as-needed to LDFLAGS (check_ldflags), and its test_ld() link line is
# "LDFLAGS <flags> <object> <libs>" where <flags> = every pc Libs token that
# is NOT a bare -l*/*.so glob — so the full-path driver .so.1 (ends in .1,
# not .so) lands BEFORE the object. Under --as-needed ld drops a .so that
# resolves no undefined symbol at its command-line position: at that point
# the object hasn't been read, so the driver is discarded and libvmaf.a's
# cu* refs die -> configure reports the misleading "libvmaf >= 2.0.0 not
# found using pkg-config" (builds #12/#13). Placing -Wl,--no-as-needed at
# the head of Libs puts it after configure's --as-needed but before the
# driver path on that exact link line, re-enabling plain NEEDED semantics
# for the rest of the line. (binutils ld has --no-as-needed; verified on
# noble.) libvmaf is the only dep whose static closure contains a .so
# (swept all 35 module closures 2026-11-27).
sed -i '/^Libs:/ { /-Wl,--no-as-needed/! s|^Libs: |Libs: -Wl,--no-as-needed | }' "${VPC}"
grep -q -- '-Wl,--no-as-needed' "${VPC}"
# whisper.pc: the CMake-generated Libs are "-lggml -lggml-base -lwhisper" —
# wrong order for static linking: ld scans archives in one left-to-right
# pass and never re-scans, so the ggml_* refs whisper.cpp.o introduces
# last can never be resolved (configure's whisper check dies with 98
# undefined ggml_* refs). libggml.a's backend registry also needs
# ggml_backend_cpu_reg (libggml-cpu.a), and ggml-cpu is built with
# OpenMP -> -lgomp (static libgomp.a ships with libgcc-13-dev in the
# gcc private dir, already on the g++ driver's default search path;
# -L makes it explicit). All 98 undefined ggml symbols verified covered
# by the three archives in that order (nm sweep 2026-11-27).
WPC="$(find "${PREFIX}" /usr/lib /usr/local/lib -name whisper.pc 2>/dev/null | head -1)"
test -n "${WPC}"
GOMPDIR="$(dirname "$(find /usr/lib/gcc -name libgomp.a 2>/dev/null | head -1)")"
test -n "${GOMPDIR}"
sed -i "s|^Libs:.*|Libs: -L\${libdir} -L${GOMPDIR} -lwhisper -lggml -lggml-base -lggml-cpu -lgomp|" "${WPC}"
grep -q -- '-lwhisper -lggml -lggml-base -lggml-cpu -lgomp' "${WPC}"
for P in $(find /usr/lib /usr/local/lib -name srt.pc -o -name haisrt.pc 2>/dev/null); do
    sed -i 's|^Libs.private:.*|Libs.private: -lstdc++ -lm -lc|' "${P}"
done
X265PC="$(find /usr/lib /usr/local/lib -name x265.pc 2>/dev/null | head -1)"
test -n "${X265PC}"
sed -i 's|^Libs.private:.*|Libs.private: -lstdc++ -lm -lrt -ldl -lnuma|' "${X265PC}"
grep -q 'Libs.private: -lstdc++ -lm -lrt -ldl -lnuma' "${X265PC}"
echo "=== .pc patches done (libvmaf/whisper/srt/haisrt/x265) ==="

# [5] static closure verification: every module ffmpeg's configure probes
LIBDIRS="${PREFIX}/lib:${PREFIX}/lib/x86_64-linux-gnu:${PREFIX}/lib64:/usr/lib/x86_64-linux-gnu:/usr/local/cuda/lib64:/usr/lib/gcc/x86_64-linux-gnu/13:/usr/lib:/usr/local/lib"
FAIL=0
# check_pkg_config's 2nd arg is the pc module, not ffmpeg's variable name —
# so "lame" not "mp3lame", "libopenjp2" not "openjpeg", "libwebp" not
# "webp". "mod:lib" = the archive file name differs from the module name
# (lame -> libmp3lame.a). Modules with no .pc at all (xvidcore: configure
# does a bare -lxvidcore link test) fall back to a direct .a check.
MODLIST="aom libass libbluray aribb24 dav1d davs2 fdk-aac fontconfig \
         freetype2 fribidi harfbuzz kvazaar librist libunibreak \
         libudfread libvmaf libvvenc libzmq libopenjp2 libwebp lame:mp3lame \
         opus srt SvtAv1Enc SvtJpegxs theora theoraenc theoradec vidstab \
         vorbis vorbisenc vorbisfile vpx whisper x264 x265 xevd xvidcore \
         zimg zvbi-0.2 fdk-xhe-aac"
for ENTRY in ${MODLIST}; do
    MOD="${ENTRY%%:*}"
    LIB="${ENTRY#*:}"
    LIBS="$(pkg-config --libs --static "${MOD}" 2>/dev/null)" || LIBS=""
    if [ -z "${LIBS}" ]; then
        FOUND=0
        OLDIFS="${IFS}"; IFS=':'
        for D in ${LIBDIRS}; do
            [ -f "${D}/lib${LIB}.a" ] && { FOUND=1; break; }
        done
        IFS="${OLDIFS}"
        if [ "${FOUND}" = 1 ]; then
            echo "direct .a (no pc): ${MOD}"
        else
            echo "MISSING: no pc for ${MOD} and no lib${LIB}.a"
            FAIL=1
        fi
        continue
    fi
    for L in ${LIBS}; do
        case "${L}" in
            -l*)
                NAME="${L#-l}"
                FOUND=0
                OLDIFS="${IFS}"; IFS=':'
                for D in ${LIBDIRS}; do
                    [ -f "${D}/lib${NAME}.a" ] && { FOUND=1; break; }
                done
                IFS="${OLDIFS}"
                [ "${FOUND}" = 1 ] || { echo "NO .a: ${L} (module ${MOD})"; FAIL=1; }
                ;;
            -*)  ;;  # -pthread -lm -Wl,... -L... — flags, nothing to check
            /*)  [ -f "${L}" ] || { echo "NO FILE: ${L} (module ${MOD})"; FAIL=1; }
                ;;
        esac
    done
done
if [ "${FAIL}" != 0 ]; then
    echo "FATAL: static-link closure gaps (see above)" >&2
    exit 1
fi
echo "=== static closure verified: all $(echo ${MODLIST} | wc -w) modules resolve to .a files ==="

# [6] whisper static-closure LINK test: token resolution (above) proves the
# archives EXIST, not that the archive ORDER resolves (ld scans archives in
# one left-to-right pass). This links a real whisper_init_from_file call
# through the patched pc, the same way ffmpeg's configure check does — a
# regression in whisper.pc's Libs order now fails here in ~2 min instead of
# in the 30-min ffmpeg build.
cat > /tmp/whisper_link_test.c <<'EOF'
#include <whisper.h>
int main(void){ whisper_context *c = whisper_init_from_file("m.bin"); return c ? 0 : 1; }
EOF
if g++ -I"${PREFIX}/include" /tmp/whisper_link_test.c \
        $(pkg-config --cflags whisper) $(pkg-config --libs --static whisper) \
        -o /tmp/whisper_link_test.bin; then
    echo "=== whisper static closure link test: OK ==="
else
    echo "FATAL: whisper static closure does not link (archive order?)" >&2
    exit 1
fi
