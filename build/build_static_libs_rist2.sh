#!/usr/bin/env bash
# librist 0.2.20 static build — build #8's version, with the workaround ladder
# (see static.Dockerfile; this runs in its own layer, in /tmp/workdir).
#
# Host bug (kernel 7.0.0-30-generic, tr4, observed 2026-11-27): immediately
# after `tar` extracts librist-v0.2.20/ into the populated /tmp/workdir,
# chdir into that fresh directory returns ENOENT even though readdir shows
# the entry present. 5/5 buildkit attempts failed this way — both at the end
# of the long all-deps layer (4x) and in a completely fresh buildkit
# container (build #7). The same tar+cd works in a minimal build where
# /tmp/workdir is EMPTY, and on the host (recovers by itself after ~30 s).
# Working model: overlayfs copy-up of the large populated parent leaves a
# stale/negative dentry for the freshly created (dir, name).
#
# Workaround ladder (first success wins):
#   1. extract into a FRESH empty parent dir (/tmp/ristwork), not /tmp/workdir
#   2. up to 90 s of absolute-path cd retries (host recovered at ~30 s)
#   3. rename the dir to a NEW name (rist-src) — a fresh (dir, name) slot
#   4. re-extract into another fresh parent (/tmp/rist2) and cd there
#
# Prereqs from the previous layer: PREFIX set, meson+ninja+curl installed.
set -e

cd /tmp/workdir
export PREFIX="${PREFIX:-/opt/ffmpeg}"

TARBALL=librist-v0.2.20.tar.bz2
curl -fsSL -o "${TARBALL}" \
    https://code.videolan.org/rist/librist/-/archive/v0.2.20/librist-v0.2.20.tar.bz2
echo "20a5cdce88ccaeab11cd8860c82c565472f21572705d9a476265c5148bf4aeb1  ${TARBALL}" | sha256sum -c -

# --- rung 1+2: fresh parent, up to 90 s of absolute cd retries -----------
mkdir -p /tmp/ristwork
tar xjf "${TARBALL}" -C /tmp/ristwork
RIST=""
for i in $(seq 1 90); do
    if (cd /tmp/ristwork/librist-v0.2.20) 2>/dev/null; then
        RIST=/tmp/ristwork/librist-v0.2.20
        break
    fi
    sleep 1
done

# --- rung 3: rename to a fresh (dir, name) slot --------------------------
if [ -z "${RIST}" ]; then
    echo "=== librist: cd failed after 90 s; diagnostics ===" >&2
    ls -la /tmp/ristwork/ >&2 || true
    stat /tmp/ristwork/librist-v0.2.20 2>&1 | head -4 >&2 || true
    (cd /tmp/ristwork/librist-v0.2.20) 2>&1 || true
    ls -la /tmp/ristwork/librist-v0.2.20/ 2>&1 | head -5 >&2 || true
    echo "=== librist: renaming librist-v0.2.20 -> rist-src (fresh dentry slot) ===" >&2
    mv /tmp/ristwork/librist-v0.2.20 /tmp/ristwork/rist-src || echo "mv failed too" >&2
    for i in $(seq 1 90); do
        if (cd /tmp/ristwork/rist-src) 2>/dev/null; then
            RIST=/tmp/ristwork/rist-src
            break
        fi
        sleep 1
    done
fi

# --- rung 4: re-extract into yet another fresh parent ---------------------
if [ -z "${RIST}" ]; then
    echo "=== librist: rename+cd failed too; re-extracting into /tmp/rist2 ===" >&2
    mkdir -p /tmp/rist2
    tar xjf "${TARBALL}" -C /tmp/rist2
    for i in $(seq 1 90); do
        if (cd /tmp/rist2/librist-v0.2.20) 2>/dev/null; then
            RIST=/tmp/rist2/librist-v0.2.20
            break
        fi
        sleep 1
    done
fi

if [ -z "${RIST}" ]; then
    echo "FATAL: cannot cd into the extracted librist dir via any rung" >&2
    exit 1
fi
echo "=== librist: cd OK at ${RIST} ==="

# --- the actual build ---
cd "${RIST}"
meson setup build -Dprefix="${PREFIX}" -Dtest=false --default-library=static
ninja -C build -j"$(nproc --all)"
ninja -C build install

echo "=== librist 0.2.20 (static, own layer) done ==="
ls -la "${PREFIX}/lib/" | grep -i rist
