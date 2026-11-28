#!/usr/bin/env bash
# Publish the staged static build (build/static/) as a "static release" of
# the sm_75_120 repo.
#
# Mechanism is chosen by file size (GitHub's non-LFS per-file limit is 100MB):
#
#   * every staged file < 100MB:
#       PURE GIT (no token needed). Staging is copied to static-release/ on a
#       `static-release` branch of the repo, committed, tagged `static-vN`,
#       pushed over SSH. Consumers:
#           git clone <repo> && git -C <repo> checkout static-release
#       or fetch just the tag.
#
#   * any staged file >= 100MB:
#       GITHUB RELEASE ASSET. Needs a token in $GITHUB_TOKEN (fine-grained
#       PAT, contents:write on the repo). The token is read from the
#       environment at run time only — never written to any file. A zip
#       archive of the whole stage is uploaded as a release asset on tag
#       static-vN.
#
# Usage:
#   ./build/release_static.sh                 # auto-pick by size
#   GITHUB_TOKEN=ghp_... ./build/release_static.sh
#
# The release is idempotent per tag: re-running with the same tag number
# fails cleanly if the tag exists; bump with --tag static-v2.

set -e

cd "$(dirname "$0")/.."

STAGE=build/static
REPO=${REPO:-sm_75_120}
ORIGIN=$(git -C "$REPO" remote get-url origin)
TAG=${TAG:-}
BASE=ffmpeg-static-x86_64-linux-gnu

[ -f "$STAGE/VERSION.txt" ] || { echo "FATAL: $STAGE/VERSION.txt missing — run ./build/build_static.sh first" >&2; exit 1; }
[ -d "$REPO/.git" ] || { echo "FATAL: $REPO is not a git repo" >&2; exit 1; }

# --- next tag number -------------------------------------------------------
if [ -z "$TAG" ]; then
    N=$(git -C "$REPO" tag -l 'static-v*' | sed 's/static-v//' | sort -n | tail -1)
    N=${N:-0}
    TAG="static-v$((N+1))"
fi
git -C "$REPO" rev-parse -q --verify "refs/tags/$TAG" >/dev/null && \
    { echo "FATAL: tag $TAG already exists — re-run with TAG=static-v$(( $(git -C "$REPO" tag -l 'static-v*' | sed 's/static-v//' | sort -n | tail -1) + 1 ))" >&2; exit 1; }

# --- size check ------------------------------------------------------------
BIG=$(find "$STAGE" -type f -size +100M)
if [ -n "$BIG" ]; then
    echo "Files over 100MB (non-LFS git push impossible):"
    echo "$BIG"
    MODE=release
else
    MODE=git
fi
echo "Release mode: $MODE  (tag: $TAG, repo: $ORIGIN)"

# --- release notes ----------------------------------------------------------
NOTES="$(cat "$STAGE/VERSION.txt" 2>/dev/null | head -4 | sed 's/^/    /')"
NOTES="${NOTES}

    Static ffmpeg build (git master + VCA/vca_cuda + RIST + SRT + CUDA
    libvmaf + full codec set). Fully self-contained: NVIDIA driver libs are
    dlopened at runtime; libcuda.so.1 is bundled in lib/ (\$ORIGIN rpath).

    Quick start:
        unzip ${BASE}.zip -d /opt && /opt/ffmpeg -i in.mp4 -vf vca=file=vca.csv -f null -
    See static-release/README.md (in the repo) or the build/static stage for details."

if [ "$MODE" = git ]; then
    # --- pure git: copy stage to a dedicated branch -------------------------
    git -C "$REPO" fetch -q origin
    git -C "$REPO" checkout -q -B static-release origin/main
    rm -rf "$REPO/static-release"
    cp -a "$STAGE" "$REPO/static-release"
    git -C "$REPO" add static-release
    git -C "$REPO" commit -q -m "static release: $TAG

$(git -C "$REPO" diff --cached --stat | tail -1)

Co-Authored-By: Claude Code <noreply@anthropic.com>"
    git -C "$REPO" tag -a "$TAG" -m "static release $TAG"
    git -C "$REPO" push -q origin static-release "refs/tags/$TAG"
    git -C "$REPO" checkout -q main
    echo "Pushed branch static-release + tag $TAG to $ORIGIN"
    echo "Consumer: git clone $ORIGIN && git -C <clone> checkout static-release"
else
    # --- release asset: needs a token ---------------------------------------
    [ -n "$GITHUB_TOKEN" ] || {
        echo "FATAL: staged file(s) >= 100MB — a pure git push is impossible." >&2
        echo "Re-run with a fine-grained GitHub PAT in \$GITHUB_TOKEN" >&2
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
        -d "$(printf '{"tag_name":"%s","name":"static release %s","body":%s,"draft":false,"prerelease":false}' \
            "$TAG" "$TAG" "$(printf '%s' "$NOTES" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))')")" \
        "$API/releases")
    UP_URL=$(printf '%s' "$RESP" | python3 -c 'import json,sys; print(json.load(sys.stdin)["upload_url"].split("{")[0])')
    REL_ID=$(printf '%s' "$RESP" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    trap 'rm -f "${BASE}.zip"' EXIT
    # Upload with size verification: truncated uploads (network blips) were
    # accepted by GitHub as corrupt assets (HTTP 200). Retry up to 3 times.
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
    # tag must exist in git for the release to be tied to a commit; the
    # release API auto-creates it, so only push when the remote lacks it
    git -C "$REPO" fetch -q origin
    if git -C "$REPO" ls-remote --exit-code origin "refs/tags/$TAG" >/dev/null 2>&1; then
        echo "tag $TAG already on remote (auto-created with the release) — skipping tag push"
    else
        git -C "$REPO" tag -f -a "$TAG" -m "static release $TAG"
        git -C "$REPO" push -q origin "refs/tags/$TAG"
    fi
    echo "Release $TAG created: $BR_URL (asset $SIZE bytes, upload verified)"
fi
echo "Done: $TAG"
