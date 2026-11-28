# vca_cpu — VCA CPU filter (bug-fixed version)

The CPU version of the [VCA](https://github.com/cd-athena/VCA) video
complexity filter ([upstream plugin](https://github.com/cd-athena/VCA-FFmpeg)),
with the 10/12-bit bugs fixed. This is the reference implementation:
`vca_cuda` (see `../vca_cuda/`) must be **bit-exact** against it and is
fuzz-verified that way.

**The upstream is buggy** — these copies carry fixes upstream does not have:

| file | status |
|---|---|
| `libavfilter/vf_vca.c` | **fixed** — 10/12-bit block offset: `stride` is in pixels, upstream used it in bytes |
| `libavfilter/vca_dct.c` | **fixed** — 16-bit row advance (same stride-unit bug) + 8-bit edge replication used an out-of-range read (non-deterministic on padding/heap contents) |
| `libavfilter/vca_dct.h`, `libavfilter/x86/vf_vca.asm`, `libavfilter/x86/Makefile` | upstream as-is |
| `libavfilter/x86/vf_vca_init.c` | **fixed** — dropped `#include "libavcodec/x86/constants.h"` (unused; the header no longer exists on FFmpeg git master) |

Full report, posted as
[cd-athena/VCA-FFmpeg issue #2](https://github.com/cd-athena/VCA-FFmpeg/issues/2)
(2026-11-27): [`../VCA_UPSTREAM_BUG_REPORT.md`](../VCA_UPSTREAM_BUG_REPORT.md).

`UPSTREAM-README.md` is the untouched upstream README (filter options,
usage, citation — ACM MM '26).

## How it is built

`./sync_to_plugin.sh` copies these files into
`../build/VCA-FFmpeg/libavfilter/` — the assembled plugin tree that also
carries the `vf_vca_cuda*` files synced from `../vca_cuda/`. The build
scripts (`build/build_ffmpeg_git.sh`, `build/build_static_ffmpeg.sh`, …)
then install the plugin into the FFmpeg source via
`build/VCA-FFmpeg/install_vca.sh`.

**This directory is the source of truth for the CPU files** — fix a file
here, then re-run `./sync_to_plugin.sh` before building.
