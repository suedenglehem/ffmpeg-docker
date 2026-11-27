#!/usr/bin/env bash
# Regenerate the DCT weight tables from the upstream CPU source and vendor
# them (plus the device kernel header) into the VCA-FFmpeg plugin tree so the
# docker build needs nothing but the plugin directory.
set -e
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEV="$DIR/dev"
PLUGIN="$DIR/../build/VCA-FFmpeg/libavfilter"

"$DEV/gen_tables.sh"

cp "$DEV/vca_tables.h" "$PLUGIN/vf_vca_cuda_tables.h"
sed 's/#include "vca_tables.h"/#include "vf_vca_cuda_tables.h"/' \
    "$DEV/vca_kernel.cuh" > "$PLUGIN/vf_vca_cuda_kernel.cuh"

echo "synced: $PLUGIN/vf_vca_cuda_tables.h ($(wc -l < "$PLUGIN/vf_vca_cuda_tables.h") lines)"
echo "synced: $PLUGIN/vf_vca_cuda_kernel.cuh ($(wc -l < "$PLUGIN/vf_vca_cuda_kernel.cuh") lines)"
grep -q 'vf_vca_cuda_tables.h' "$PLUGIN/vf_vca_cuda_kernel.cuh" || { echo "include rewrite failed"; exit 1; }
