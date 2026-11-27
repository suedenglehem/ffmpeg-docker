# Upstream bug report for cd-athena/VCA-FFmpeg — POSTED 2026-11-27

> **Posted as https://github.com/cd-athena/VCA-FFmpeg/issues/2** (2026-11-27,
> both bugs in one issue). Found while porting the filter to CUDA for a docker
> build; both bugs verified against master (2026-11-27) — still present.
> Note: these are VCA plugin bugs, NOT FFmpeg bugs — upstream FFmpeg is clean.
> This file is the working copy; the posted body is the text below.

---

## Issue 1 — 10/12-bit path analyzes wrong blocks (stride unit confusion)

**Where:** `libavfilter/vf_vca.c` (block offset) + `libavfilter/vca_dct.c`
(`copy_vals_wo_padding` / `copy_vals_w_padding`, 16-bit branches).

`vf_vca.c` passes `stride = in->linesize[plane] / plane->pxl_depth` — i.e. in
**pixels** — but the 16-bit code path treats it as **bytes**:

- `vf_vca.c`: `int offset = blockX * plane->pxl_depth + (blockY * stride);`
  → the row part `blockY * stride` is in pixels, i.e. only half the byte
  offset for 10/12-bit content.
- `vca_dct.c` (16-bit branch): `srcptr += stride / 2;` where `srcptr` is
  `uint16_t*` → advances `stride` **bytes** = **half a row**.

The 8-bit branch is coincidentally correct (pixel == byte there), which is why
this never showed up for 8-bit.

**Effect:** every 32×32 block of 10/12-bit content is read with a half-row
zigzag pitch, so the DCT operates on scrambled data — and the result depends
on the frame's `linesize`, which is an implementation detail. Minimal
reproducer:

```
# same pixels, two different line sizes → two different CSVs
ffmpeg -f lavfi -i testsrc=size=320x180:rate=24:duration=0.5,format=yuv420p10le \
       -vf vca=blocksize=32:brightness=1:file=a.csv -f null -        # sw linesize 640
# identical content uploaded to a CUDA surface (linesize 1024)            # E=80, L=77
```

For a 320×180 yuv420p10le luma plane (testsrc, 60 frames, blocksize=32,
lowpass=1, brightness=1) the luma plane reports **E=72, L=35** with a 640-byte
linesize and **E=80, L=77** with a 1024-byte linesize — byte-identical pixels.

**Suggested fix** (treat `stride` as pixels everywhere, which it already is):

```c
// vf_vca.c
int offset = (blockX + blockY * stride) * plane->pxl_depth;
// vca_dct.c, 16-bit branches
srcptr += stride;
```

## Issue 2 — 8-bit edge replication reads out-of-bounds memory

**Where:** `libavfilter/vca_dct.c`, `copy_vals_w_padding`, 8-bit branch.

After the copy loop, `x == blocksize - padding_r`, then:

```c
const int16_t last = (int16_t)(src[x]);   // x is the FIRST OUT-OF-RANGE column
```

`src[x]` is one past the last real pixel of the row — frame padding or heap
garbage. The 16-bit branch below already does this correctly
(`srcptr[nr_vals_copy - 1]`).

**Effect:** for 8-bit content whose width is not a multiple of the block size
(e.g. 100×68 with blocksize=32), the right-edge replication of the last block
column depends on uninitialized memory → non-deterministic, machine-dependent
`E` values (we observed different E for the same file across two builds of the
same source).

**Suggested fix:**

```c
const int16_t last = (int16_t)(src[x - 1]);
```

---

*Both fixes are small and preserve 8-bit output bit-for-bit (except for the
OOB-read case, which was undefined behavior). We run them in production and
they make 10/12-bit results independent of frame linesize — happy to share a
verification harness if useful.*
