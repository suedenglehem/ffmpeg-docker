# examples

Test shells for the two ways to use this project:

- **release** — the staged static binary, `build/static/ffmpeg`
  (what the `ffmpeg-static-x86_64-linux-gnu.zip` GitHub release contains)
- **docker** — the `boris271142/ffmpeg-sm_75_120:latest` image

Each script takes the variant as its first argument:

```bash
./02-vmaf.sh release     # static binary
./02-vmaf.sh docker      # docker image
./run-all.sh             # everything, both variants
./run-all.sh release     # everything, static binary only
```

All scripts print `PASS`/`FAIL` per check and exit non-zero on any failure,
so they can be run in CI. GPU tests pin the RTX 3080 Ti by UUID
(override with `GPU_UUID=...`; the 3090s on this box run other tenants).

| script | what it proves |
|---|---|
| `01-vca.sh` | VCA: `vca` (CPU) and `vca_cuda` (GPU) produce **bit-exact** identical CSVs |
| `02-vmaf.sh` | `libvmaf_cuda`: identity VMAF ~100 (built-in model), a degraded encode scores lower, and the staged `share/libvmaf/model/` file works via `model=path=` (release only) |
| `03-nvenc.sh` | `h264_nvenc` / `hevc_nvenc` encode, `h264_cuvid` GPU-decodes the result, outputs verified |
| `04-cuda-filters.sh` | a real `_cuda` filter chain on the GPU: `hwupload_cuda → scale_cuda → transpose_cuda → pad_cuda` (output geometry proves each step ran) |
| `05-hdr.sh` | HDR10 source built with `hevc_nvenc` (p010le, BT.2020, PQ), tone-mapped to SDR with `zscale`/`tonemap`; color metadata verified end to end |

Notes:

- `av1_nvenc` is in the binary but needs an sm_89+ GPU (RTX 40/50) — not
  this box's 3080 Ti — so it is not exercised here.
- **Planned, not yet in this folder:** AV1 + SCTE-35 splice-marker
  passthrough (broadcast transcode) — a larger job to follow.
- `lib.sh` holds the shared helpers: variant dispatch (`ff`, `info`),
  test-source generation, pass/fail accounting. It is sourced, not run.
- Release + bare-metal GPU: `lib.sh` exports
  `LD_LIBRARY_PATH=/usr/lib/x86-64-linux-gnu` so the host driver (not the
  bundled CUDA 12.8 compat driver in `build/static/lib/`) is used —
  see `build/static/README.md`, "GPU driver selection". Inside a
  container that export is a no-op.
- Docker variant: files are exchanged through a temp dir mounted at `/w`;
  the image's ffmpeg is `/usr/local/bin/ffmpeg`.
