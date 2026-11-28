#!/usr/bin/env bash
# librist 0.2.20 static build — in its OWN docker layer (see static.Dockerfile).
#
# Why separate: in the long all-deps layer, `cd` into the freshly extracted
# librist-v0.2.20/ deterministically failed with ENOENT (4/4 builds,
# 2026-11-27) while ls/stat showed the dir present — a stale-dentry state
# that only appears after ~4.5 min of -j32 parallel compiles in the same
# buildkit container; a minimal fresh buildkit layer doing the identical
# tar+cd works fine. New RUN layer = fresh container = no poisoning.
#
# Prereqs from the previous layer: PREFIX set, meson+ninja+curl installed.
set -e

cd /tmp/workdir
export PREFIX="${PREFIX:-/opt/ffmpeg}"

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

echo "=== librist 0.2.20 (static, own layer) ==="
curl -fsSL -o librist-v0.2.20.tar.bz2 \
    https://code.videolan.org/rist/librist/-/archive/v0.2.20/librist-v0.2.20.tar.bz2
echo "20a5cdce88ccaeab11cd8860c82c565472f21572705d9a476265c5148bf4aeb1  librist-v0.2.20.tar.bz2" | sha256sum -c -
tar xjf librist-v0.2.20.tar.bz2
cdsafe librist-0.2.20
meson setup build -Dprefix="${PREFIX}" -Dtest=false --default-library=static
ninja -C build -j"$(nproc --all)"
ninja -C build install
cd /tmp/workdir

ls -la "${PREFIX}/lib/" | grep -i rist
