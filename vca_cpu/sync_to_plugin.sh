#!/usr/bin/env bash
# Sync the bug-fixed CPU VCA files into the assembled plugin tree, so the
# docker build needs nothing but ../build/VCA-FFmpeg/.
# This directory is the source of truth for the CPU files (see README.md).
set -e
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="$DIR/../build/VCA-FFmpeg/libavfilter"

for f in vf_vca.c vca_dct.c vca_dct.h; do
    cp "$DIR/libavfilter/$f" "$PLUGIN/$f"
    echo "synced: $PLUGIN/$f"
done
for f in vf_vca.asm vf_vca_init.c Makefile; do
    cp "$DIR/libavfilter/x86/$f" "$PLUGIN/x86/$f"
    echo "synced: $PLUGIN/x86/$f"
done
