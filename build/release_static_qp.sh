#!/usr/bin/env bash
# Publish the staged STATIC QP_PROBE build (build/static-qp/) as a release.
# Derived from release_static.sh; deltas: STAGE=build/static-qp, tag prefix
# qp-static-vN, qp_probe release notes. Binary >100MB -> release-asset mode
# (needs GITHUB_TOKEN; gh auth token works: `GITHUB_TOKEN=$(gh auth token)`).
set -e

cd "$(dirname "$0")/.."

STAGE=build/static-qp
REPO=${REPO:-sm_75_120}
ORIGIN=$(git -C "$REPO" remote get-url origin)
TAG=${TAG:-}
BASE=ffmpeg-qp-static-x86_64-linux-gnu

[ -f "$STAGE/VERSION.txt" ] || { echo "FATAL: $STAGE/VERSION.txt missing — run ./build/build_static_qp.sh first" >&2; exit 1; }
[ -d "$REPO/.git" ] || { echo "FATAL: $REPO is not a git repo" >&2; exit 1; }

if [ -z "$TAG" ]; then
    N=$(git -C "$REPO" tag -l 'qp-static-v*' | sed 's/qp-static-v//' | sort -n | tail -1)
    N=${N:-0}
    TAG="qp-static-v$((N+1))"
fi
git -C "$REPO" rev-parse -q --verify "refs/tags/$TAG" >/dev/null && \
    { echo "FATAL: tag $TAG already exists — bump with TAG=qp-static-v$(( $(git -C "$REPO" tag -l 'qp-static-v*' | sed 's/qp-static-v//' | sort -n | tail -1) + 1 ))" >&2; exit 1; }

BIG=$(find "$STAGE" -type f -size +95M)
if [ -n "$BIG" ]; then
    echo "Files over 95MB (non-LFS git push impossible):"
    echo "$BIG"
    MODE=release
else
    MODE=git
fi
# Release-asset mode can be forced (the git mode needs a main branch in REPO;
# pertitle_encoding has none, and ~100MB binaries sit right on the threshold):
MODE=${MODE_OVERRIDE:-$MODE}
echo "Release mode: $MODE  (tag: $TAG, repo: $ORIGIN)"

NOTES="$(cat "$STAGE/VERSION.txt" 2>/dev/null | head -4 | sed 's/^/    /')"
NOTES="${NOTES}

    Static ffmpeg build with the qp_probe add-on (branch qpmap-qp-probe:
    libavfilter/vf_qp_probe.c per-GOP QP-offset actuator + cuts scene-cut
    mode, roi_side libsvtav1, mpegtsenc edits). RIST + SRT + CUDA libvmaf +
    full codec set + whisper. Fully self-contained; libcuda.so.1 is NOT
    bundled — the host NVIDIA driver's libcuda is dlopened at runtime
    (\$ORIGIN/lib rpath; CUDA 12.8 runtime is minor-version-compatible
    with 12.x/13.x drivers).

    Quick start:
        unzip ${BASE}.zip -d /opt && /opt/ffmpeg -i in.mp4 -vf qp_probe=... -c:v hevc_nvenc out.mp4
    See the build/static-qp stage README for details."

if [ "$MODE" = git ]; then
    git -C "$REPO" fetch -q origin
    git -C "$REPO" checkout -q -B static-release origin/main
    rm -rf "$REPO/qp-static-release"
    cp -a "$STAGE" "$REPO/qp-static-release"
    git -C "$REPO" add qp-static-release
    git -C "$REPO" commit -q -m "qp_probe static release: $TAG

$(git -C "$REPO" diff --cached --stat | tail -1)

Co-Authored-By: Claude Code <noreply@anthropic.com>"
    git -C "$REPO" tag -a "$TAG" -m "qp_probe static release $TAG"
    git -C "$REPO" push -q origin static-release "refs/tags/$TAG"
    git -C "$REPO" checkout -q main
    echo "Pushed branch static-release + tag $TAG to $ORIGIN"
    echo "Consumer: git clone $ORIGIN && git -C <clone> checkout static-release"
else
    [ -n "$GITHUB_TOKEN" ] || {
        echo "FATAL: staged file(s) >= 100MB — a pure git push is impossible." >&2
        echo "Re-run with GITHUB_TOKEN=\$(gh auth token)" >&2
        echo "(repo: $ORIGIN, permission: Contents: Read and write)." >&2
        exit 1
    }
    API=${ORIGIN#git@github.com:}; API=https://api.github.com/repos/${API%.git}
    cd "$STAGE"
    zip -rq9 "../../${BASE}.zip" .
    cd ../..
    SIZE=$(stat -c%s "${BASE}.zip")
    echo "Uploading ${BASE}.zip ($((SIZE/1048576)) MB) as release $TAG ..."
    RESP=$(curl -sS -f -X POST \
        -H "Authorization: Bearer $GITHUB_TOKEN" \
        -H "Accept: application/vnd.github+json" \
        -d "$(printf '{"tag_name":"%s","name":"qp_probe static release %s","body":%s,"draft":false,"prerelease":false}' \
            "$TAG" "$TAG" "$(printf '%s' "$NOTES" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))')")" \
        "$API/releases")
    UP_URL=$(printf '%s' "$RESP" | python3 -c 'import json,sys; print(json.load(sys.stdin)["upload_url"].split("{")[0])')
    REL_ID=$(printf '%s' "$RESP" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    trap 'rm -f "${BASE}.zip"' EXIT
    UPLOADED=
    for attempt in 1 2 3; do
        ASSET_URL=$(curl -sS -f -X POST \
            -H "Authorization: Bearer $GITHUB_TOKEN" \
            -H "Content-Type: application/zip" \
            --data-binary "@${BASE}.zip" \
            "${UP_URL}?name=${BASE}.zip")
        UP_SIZE=$(printf '%s' "$ASSET_URL" | python3 -c 'import json,sys; print(json.load(sys.stdin)["size"])')
        if [ "$UP_SIZE" = "$SIZE" ]; then UPLOADED=1; break; fi
        echo "upload attempt $attempt: $UP_SIZE bytes != local $SIZE — deleting and retrying" >&2
        ASSET_ID=$(printf '%s' "$ASSET_URL" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
        curl -sS -f -X DELETE -H "Authorization: Bearer $GITHUB_TOKEN" \
            -H "Accept: application/vnd.github+json" \
            "$API/releases/assets/$ASSET_ID" >/dev/null
    done
    [ -n "$UPLOADED" ] || { echo "FATAL: asset upload size mismatch after 3 attempts" >&2; exit 1; }
    BR_URL=$(printf '%s' "$ASSET_URL" | python3 -c 'import json,sys; print(json.load(sys.stdin)["browser_download_url"])')
    git -C "$REPO" fetch -q origin
    if git -C "$REPO" ls-remote --exit-code origin "refs/tags/$TAG" >/dev/null 2>&1; then
        echo "tag $TAG already on remote (auto-created with the release) — skipping tag push"
    else
        git -C "$REPO" tag -f -a "$TAG" -m "qp_probe static release $TAG"
        git -C "$REPO" push -q origin "refs/tags/$TAG"
    fi
    echo "Release $TAG created: $BR_URL (asset $SIZE bytes, upload verified)"
fi
echo "Done: $TAG"
