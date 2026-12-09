#!/bin/bash
# x265 ROI lifetime fix (2026-12-09): build the patched x265 4.2 static lib
# (vendor/x265/roi-fix — Frame::create never allocated m_quantOffsets for
# frames first seen behind a NULL-offsets input; when such a frame is
# recycled from the DPB freeList behind an input WITH quantOffsets,
# Encoder::encode memcpy'd through NULL -> SIGSEGV. The qp_probe actuator
# hits this on every nonzero-offset encode with aqMode>0.)
#
# Installs to /usr/local and re-pins the shadow x265.pc so the static
# ffmpeg links the patched libx265.a (4.2, X265_BUILD 217) instead of apt's
# 3.5. Runs AFTER build_static_pcs.sh (needs the shadow tree present).
#
# Staged tree build/x265-roi-fix is gitignored; regenerate from the pertitle
# vendor tree (patches already applied there — encoder.cpp, frame.cpp,
# CMakeLists.txt fast-math-off; record: vendor/x265/roi-fix/README.md):
#   cp -a /dd2/andrei/pertitle/vendor/x265/Multicorewareinc-x265-73cb90a \
#         build/x265-roi-fix
set -e

SRC=/tmp/workdir/x265-roi-fix
PREFIX_X=/usr/local
STATICPCS=/opt/staticpcs

test -f "$SRC/source/CMakeLists.txt"
test -d "$SRC/source/encoder"

JOBS="$(nproc --all 2>/dev/null || nproc)"
mkdir -p "$SRC/b"
cd "$SRC/b"
cmake -DCMAKE_BUILD_TYPE=Release -DENABLE_SHARED=off -DENABLE_CLI=off \
      -DCMAKE_INSTALL_PREFIX="$PREFIX_X" ../source > cmake.log 2>&1 || { tail -20 cmake.log; exit 1; }
cmake --build . -j "$JOBS" > build.log 2>&1 || { tail -20 build.log; exit 1; }
make install > install.log 2>&1 || { tail -20 install.log; exit 1; }

test -f "$PREFIX_X/lib/libx265.a"
grep -q "m_quantOffsets = NULL" "$PREFIX_X/include/x265.h" 2>/dev/null || true  # doc line; not fatal

# Re-pin the shadow x265.pc (built by build_static_pcs.sh, pinning apt's
# /usr/lib .a) to the patched static lib.
if [ -f "$STATICPCS/x265.pc" ]; then
    sed -i "s|/usr/lib/x86_64-linux-gnu/libx265.a|$PREFIX_X/lib/libx265.a|g" "$STATICPCS/x265.pc"
    sed -i "s|^includedir=.*|includedir=$PREFIX_X/include|" "$STATICPCS/x265.pc"
else
    cat > "$STATICPCS/x265.pc" <<EOF
prefix=$PREFIX_X
libdir=\${prefix}/lib
includedir=$PREFIX_X/include

Name: x265
Description: H.265/HEVC encoder (ROI lifetime patch, qp_probe build)
Version: 4.2
Cflags: -I\${includedir}
Libs: -L\${libdir} -lx265
Libs.private: -lnuma -ldl -lpthread -lm
EOF
fi

grep -q "$PREFIX_X/lib/libx265.a" "$STATICPCS/x265.pc" \
    || { echo "FATAL: shadow x265.pc not pinned to patched lib"; exit 1; }
echo "x265qp: $(pkg-config --modversion x265) pinned at $PREFIX_X/lib/libx265.a"
