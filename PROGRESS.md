# ffmpeg-docker — rebuild jrottenberg/ffmpeg 9.0.2 with custom nvccflags

Goal: Docker image of ffmpeg 9.0.2 (from https://github.com/jrottenberg/ffmpeg) compiled with:

```
--nvccflags='-gencode arch=compute_75,code=sm_75 \
-gencode arch=compute_80,code=sm_80 \
-gencode arch=compute_86,code=sm_86 \
-gencode arch=compute_89,code=sm_89 \
-gencode arch=compute_90,code=sm_90 \
-gencode arch=compute_120,code=sm_120 \
-gencode arch=compute_120,code=compute_120 -O2'
```

## Done (2026-11-08)

- Cloned repo → `/dd2/andrei/ffmpeg-docker/ffmpeg`
- Build context created at `/dd2/andrei/ffmpeg-docker/build/` from `docker-images/9.0/nvidia2404` (already `FFMPEG_VERSION=9.0.2`)
- `Dockerfile` patched:
  - CUDA base `12.6.2` → `12.8.1` (builder `…-devel-ubuntu24.04`, runtime `…-base-ubuntu24.04`)
    — `sm_120` needs CUDA ≥ 12.8; CUDA 13.x drops `sm_75`, so 12.8.1 is the right pin
  - `MAKEFLAGS="-j4"` → `"-j24"` (host has 28 CPUs, affinity 0–27; user asked for 24)
- `build_source.sh:354` patched: `--nvccflags='…'` (full gencode list above) added to ffmpeg's `./configure`
- Verified via `docker manifest inspect`: `nvcr.io/nvidia/cuda:12.8.1-devel-ubuntu24.04` and `12.8.1-base-ubuntu24.04` exist (also 12.9.1, 13.x — rejected 13.x, drops sm_75)
- Host facts: docker 29.7.2; `/var/lib/docker` on `/` with **15G free (97% used)**; `/dd2` 37G free

## Done (build completed 2026-11-08)

- Image built: `jrottenberg/ffmpeg:9.0.2-nvidia` (2.32 GB), `BUILD EXIT: 0`
- Verified: `-buildconf` shows `--nvccflags='-gencode arch=compute_75,code=compute_75 -O2'`; 11 CUDA filters; h264/hevc/av1_nvenc present
- Functional tests on 4060 Ti (device=1): h264_nvenc encode OK (30f, 1.69x); `hwupload_cuda,scale_cuda` OK (PTX JIT on sm_89 works)
- Note: scale_cuda on 4080 SUPER fails with CUDA_ERROR_OUT_OF_MEMORY — 4080 VRAM is 15.7/16.4 GB used by other host processes, not an image defect

## History: first build attempt FAILED

- `ERROR: failed checking for nvcc`
  - Root cause: ffmpeg hard-appends `-ptx` to nvccflags (configure:7206); nvcc rejects `-ptx` with multiple `-gencode` archs (CUDA filters are PTX-only, JIT'd by driver at runtime)
  - Fix (user-approved): `--nvccflags='-gencode arch=compute_75,code=compute_75 -O2'` — single PTX, JITs on sm_75→sm_120
  - Verified the exact ffmpeg check command passes (`CHECK_OK` in CUDA 12.8.1 devel image)
- `docker builder prune` run: freed 37.7G (`/` now 46G free)

## Done (publishing, 2026-11-08)

- GitHub `git@github.com:suedenglehem/jrottenberg-ffmpeg-sm_75_120.git` @ `main`:
  - `981448f` — patched Dockerfile + build_source.sh + helpers + README (explains CUDA 12.8.1, PTX-only nvccflags rationale, -j24)
  - `68de932` — README: appended `ffmpeg -version` output from the built image
  - Local clone: `/dd2/andrei/ffmpeg-docker/sm_75_120/`
- Docker Hub `boris271142/ffmpeg-sm_75_120` — `:latest` and `:9.0.2` pushed, digest `sha256:cae8466c3231…`

## Done (tr4 test, 2026-11-08) — BLOCKED on 3080 Ti NVENC

- tr4 = `192.168.0.30` (hostname `b760one`), driver 610.43.03, GSP firmware on
- Image pulled on tr4 ✓
- `hevc_nvenc` on 3080 Ti (device=1): `OpenEncodeSessionEx failed: unsupported device (2)` — h264_nvenc same
- Container NVENC init on 3090: `supports NVENC` ✓ (3090s run LLMs — user says don't use them)
- **Host** ffmpeg (native n9.0.2, outside container) NVENC enumeration skips the 3080 Ti entirely; host hevc_nvenc works on 3090
- Conclusion: 3080 Ti NVENC unavailable at driver level on tr4 — NOT an image defect. Suspect GSP firmware quirk or modded VBIOS (`94.02.71.40.E0`); dmesg not readable (no sudo)
- Media files on tr4: `/dd2/andrei/fass/media/output/` (v9.mp4 = 20s 1080p25 VP9+Opus, titan_ttf.ts, 57_input1_prores.mov, …)

## Done (tr4 h265 test on 3090, 2026-11-09)

- 3090s freed up (LLMs done); ran on device=0:
  `hevc_nvenc -preset p5 -cq 28` on `/media/output/v9.mp4` → `/media/output/hevc_nvenc_tr4_test.mp4`
- Result: 501 frames, 236 fps, 9.42x, 6.66 MB; probe confirms hevc(hev1) 1920x1080@25 + opus copy, 20.12s

## Done (3080 Ti test matrix on tr4, 2026-11-09)

| Capability | Result |
|---|---|
| CUDA compute / PTX JIT (`hwupload_cuda,scale_cuda`) | ✓ works (30f, exit 0) |
| NVENC (`hevc_nvenc`) | ✗ `OpenEncodeSessionEx failed: unsupported device (2)` |
| NVDEC (`hevc_cuvid`) | ✗ `cuvidGetDecoderCaps → CUDA_ERROR_NO_DEVICE` |

Both video codec engines are dead at driver level on the 3080 Ti; CUDA compute is fine. Consistent with modded/mining VBIOS (`94.02.71.40.E0`) or GSP quirk. Image itself verified fully working on 3090 + local 4060 Ti.

## Done (3080 Ti GSP/VBIOS investigation, 2026-11-09)

Evidence (read-only, no driver changes):
- Kernel cmdline: `gpu_unlock.targets=all` + `gpu_unlock` module loaded → tr4 runs **GPUUnlock** (geohot's mining-card unlock mod)
- 3080 Ti PCI device id `0x2208` (GA102), VBIOS `94.02.71.40.E0` (non-retail variant)
- GSP: `EnableGpuFirmware: 18`, GSP 610.43.03 on ALL three GPUs — **GSP ruled out**: the 3090s run the same GSP with working NVENC/NVDEC
- Test matrix on 3080 Ti: CUDA compute ✓ / NVENC ✗ / NVDEC ✗

Conclusion: the 3080 Ti is a mining GA102 variant unlocked via GPUUnlock; its NVENC/NVDEC engines are fused/disabled in the mining VBIOS (hardware-level). Not fixable by driver config; only a full retail 3080 Ti VBIOS reflash could restore codecs (risky, may brick — card is 12 GB GA102, retail 3080 Ti VBIOS flash is the only candidate).
With sudo (password provided by user):
- dmesg: `gpu_unlock 2.0.0` unlocked ALL three GPUs at boot (`41:00.0` 3080 Ti, `2b/42:00.0` 3090s) via WPR2/PLM reset; no nvenc/gsp error messages
- lspci 41:00.0: Subsystem **ZOTAC GA102 [GeForce RTX 3080 Ti]**, PCIe x16 @2.5GT/s
- gpu_unlock params: targets=all, resume=Y

Final: ZOTAC GA102 mining variant (VBIOS 94.02.71.40.E0) unlocked by gpu_unlock 2.0.0 for compute/display.

## CORRECTION (2026-11-09): 3080 Ti NVENC is NOT fused — container-environment issue

User's system-ffmpeg run proved NVENC works on the 3080 Ti on the host. Full matrix:
| binary | host, 3080 Ti | container, 3080 Ti | container, 3090 |
|---|---|---|---|
| system ffmpeg (CUDA 13.0, headers 13.1) | ✅ | ❌ unsupported device | — |
| our image (headers 11.1.5.3) | — | ❌ | ✅ |
| our image (headers 13.1.15.0, rebuilt) | — | ❌ | — |
| system ffmpeg binary mounted INTO container | — | ❌ | — |
| **stock jrottenberg/ffmpeg:9.0.2-nvidia2404** | — | ❌ | — |

Conclusion: NVENC on the 3080 Ti (the display-attached GPU, `Display Attached: Yes`) works on the host but is refused in containers on tr4 — environment, not image/headers/build. `CUDA_VISIBLE_DEVICES=1` on tr4 maps to a 3090 (CUDA order ≠ nvidia-smi order); pin by UUID `GPU-4fccb0bc-ead6-3306-6d15-b1d1cb6f8f9c`.
Image rebuilt with NVIDIA_HEADERS_VERSION 11.1.5.3 → 13.1.15.0 (matches system ffmpeg); push to Docker Hub pending user decision (3080 Ti container test unpassable by environment).

## Current image/tag state (2026-11-09, savework)

- Local `boris271142/ffmpeg-sm_75_120:13headers-test` = `jrottenberg/ffmpeg:9.0.2-nvidia` = id `83d7f4f5bb6e` — rebuilt with headers 13.1.15.0; tested on tr4 3080 Ti in-container: fails (same as stock)
- Docker Hub `boris271142/ffmpeg-sm_75_120` `:latest`/`:9.0.2` = `cae8466c3231` — OLD build (headers 11.1.5.3); 13.1.15.0 build NOT pushed yet
- GitHub repo clone `sm_75_120/` is clean @ 68de932; its Dockerfile still says 11.1.5.3 (headers bump lives only in `build/Dockerfile`, uncommitted)
- Stock `jrottenberg/ffmpeg:9.0.2-nvidia2404` tested on tr4 3080 Ti in-container: `OpenEncodeSessionEx failed: unsupported device (2)` — identical failure

## Done (gpu_unlock-disabled retest, 2026-11-09)

- tr4 rebooted WITHOUT `gpu_unlock.targets=all` (GRUB edited, backup `/etc/default/grub.bak-ffmpeg`; module loads with `targets=(null)` = no unlock applied)
- Matrix after reboot: container NVENC h264 on 3080 Ti ❌ (same `unsupported device (2)`) · host system ffmpeg on 3080 Ti ✅ 1500f @228fps · container NVENC h265 on 3090 ✅ 1500f @286fps
- **gpu_unlock ruled out** — 3080 Ti container NVENC failure is environmental (display-attached GPU; NVENC sessions need host display context), identical for stock image
- All 3 GPUs healthy without gpu_unlock (nvidia-smi fine, host NVENC works)

## Done (final publishing, 2026-11-09)

- Docker Hub `boris271142/ffmpeg-sm_75_120` `:latest` + `:9.0.2` = 13.1.15.0-headers build, digest `sha256:83d7f4f5bb6e…`
- GitHub `ba140d2` — Dockerfile headers bump + README section 4
- GitHub `34411a5` — README "Multi-GPU hosts: how to select a GPU" (symptom, `--gpus all` + UUID-pin fix, `nvidia-smi --query-gpu=…,uuid` lookup, notes)
- Test scripts corrected (fused-engine comments removed; system script pins 3080 Ti by UUID `GPU-4fccb0bc-…`) and re-copied to `tr4:/dd2/andrei/ffmpeg/test/`

## Done (root cause found, 2026-11-09)

**Container NVENC failure on 3080 Ti = GPU unit remapping, not hardware/driver/image.**
- gpu_unlock re-enabled on tr4 (GRUB restored, `targets=all`, rebooted) — fails with it on AND off
- Monitor disconnected from 3080 Ti (`Display Attached: No`) — container still fails → display ruled out
- **FIX: `docker run --gpus all -e CUDA_VISIBLE_DEVICES=GPU-4fccb0bc-ead6-3306-6d15-b1d1cb6f8f9c …`** → NVENC WORKS on 3080 Ti in-container:
  - h264_nvenc 1500f @228fps ✅ · hevc_nvenc 1500f @292fps ✅ · v9.mp4→h265 501f @249fps 9.96x ✅
- Cause: `--gpus '"device=1"'` exposes ONLY the 3080 Ti → it becomes CUDA device 0, NVENC driver-unit mapping breaks → `unsupported device (2)`. Expose all GPUs + pin by UUID.
- `nvenc_test.sh` rewritten to the working pattern, re-copied to `tr4:/dd2/andrei/ffmpeg/test/`
- tr4 state: gpu_unlock ENABLED, monitor off 3080 Ti

## Done (RIST port, 2026-11-16)

**The image now ships the `rist://` protocol** (RIST-over-UDP, librist
0.2.20) — requested by fass (#70), which retires its in-repo
`ffmpeg-rist` rebuild stage: fass's Dockerfile base
`boris271142/ffmpeg-sm_75_120:latest` now resolves to this build.

- Commit `40894b7` (sm_75_120/, pushed): generator manifest gains
  `RIST = {"version": "0.2.20"}` (+ tarball sha256), `build_source.sh`
  gains `build_librist()` (meson + ninja; self-contained — mbedtls /
  cjson vendored, no extra apt deps on the devel base), ffmpeg's
  configure gains `--enable-librist`, and librist joins the source
  build pass (`--library-list kvazaar,libvmaf,whisper,librist`).
  `install_ffmpeg.sh` needed no edit (its ldd-copy filter picks up
  `librist.so.4` into `/usr/local/lib` automatically).
- New image `sha256:06ff37c279dc…` (working tag `:rist-20261116`),
  full capabilities of the previous build (single-gencode
  compute_75 PTX, headers 13.1.15.0, libvmaf CUDA, whisper, compat
  libcuda bundle) + rist.
- Verification battery 10/10 (protocols / buildconf / hwaccels /
  nvenc encoders / cuvid decoders / libvmaf / libvmaf_cuda / whisper /
  ldd not-found empty / librist.so.4 present).
- **RIST round-trip gate PASS** (end-to-end loopback in the image,
  testsrc2 H.264 1280x720@30 8 s → mpegts over rist://): sender
  delivered 240 frames; reader received 235, 4,718,592 bytes,
  duration 7.833 s, ffprobe-verified.
- Published: Docker Hub `:pre-rist-2026-11-16` = old `:latest`
  (`6af9823c4da3…`, pushed FIRST as the rollback point), then
  `:latest` + `:9.0.2` = the RIST build; `PUSH_FAILED_COUNT=0`, hub
  `:latest` index digest `sha256:06ff37c279dc…`.
- Build pitfalls of this port: librist is **meson+ninja** (no CMake);
  nothing else — no apt deps, no configure interplay (it does not
  touch the nvccflags/`-ptx` path).

### RIST operational semantics (verified in this build)

- **Receiver first.** `@` before the host = listening socket; the
  listener must exist before the sender connects (librist's own
  main-profile loopback test order).
- **`?rist_profile=` is NOT a librist URL parameter.** librist parses
  the query string itself (`rist-common.c`); it accepts only
  `MIFACE`, `MCAST_TTL`, `CBR_OUTPUT`, `MCAST_SOURCE`, `STREAM_ID`,
  `RTP_TIMESTAMP`, `RTP_SEQUENCE`, `RTP_OUTPUT_PTYPE`,
  `MULTIPLEX_MODE` — anything else prints a raw
  `Unknown or invalid parameter <key>` to stderr (plain fprintf, no
  `[rist @ …]` prefix) and is ignored. The compiled default profile
  is `main`, so `?rist_profile=main` is a no-op. The ffmpeg-side
  `rist_profile` AVOption (simple/main/advanced) is a demuxer/muxer
  option, not a URL knob.
- librist INFO → ffmpeg VERBOSE (session lines need
  `-loglevel verbose`).
- The **reader never self-terminates**: after "Session Timeout after
  2s of no data, deleting flow" the read loop polls EAGAIN forever —
  kill it externally.
- The **sender's close fails at teardown** (`Error closing file:
  Generic error in an external library` → `Conversion failed!`,
  non-zero exit) — cosmetic; all data was delivered.
- "Failed to set data output thread to RR scheduler with prio of 99"
  is benign (no `CAP_SYS_NICE` in docker's default caps).

Working pair (receiver first):

```sh
ffmpeg -i "rist://@0.0.0.0:5000?rist_profile=main" -map 0 -c copy received.ts
ffmpeg -re -f lavfi -i "testsrc2=size=1280x720:rate=30" -c:v libx264 \
  -preset veryfast -tune zerolatency -pix_fmt yuv420p -g 30 -f mpegts \
  "rist://127.0.0.1:5000?rist_profile=main"
```

## Done (Phase B: git master + VCA + vca_cuda, 2026-11-27)

**`boris271142/ffmpeg-sm_75_120:latest` is now FFmpeg git master
(`git-2026-11-27-73de978`) + VCA (CPU) + `vca_cuda` (CUDA port, CSV
byte-identical to the CPU filter).** Image `ac664f6ed93c`, digest
`sha256:ac664f6ed93c…c9a7f`, 2.32GB. `:9.0.2` = the previous 9.0.2+RIST
release build, kept on the Hub.

- Source: `build/build_ffmpeg_git.sh` — `git clone --depth 1` master →
  patched VCA-FFmpeg plugin (`install_vca.sh`) → same configure flags
  as the tarball build (compute_75 PTX nvccflags, CUDA libvmaf,
  NVENC/NVDEC, whisper). **No `--enable-librist`** — the git-master
  image has no `rist://` (see Next).
- `vca_cuda`: per-block DCT energy/brightness on the GPU, verbatim
  device port of `vca_dct.c`; deferred CUDA ctx to first frame;
  `yuview` init-errors, `simd` accepted+ignored.
- Three bugs fixed along the way (all verified):
  - BUG#1: `vca_reduce` warp pass lacked `__syncwarp()` → register
    shuffle reduction.
  - BUG#2 (upstream): 8-bit edge replication read the first
    out-of-range byte → last real pixel (CPU + CUDA).
  - BUG#3 (upstream): 10/12-bit stride-unit bug (`stride/2` uint16
    advance + missing ×pxl_depth in the offset macro) → true block
    analysis, both sides. Reported: cd-athena/VCA-FFmpeg **issue #2**
    (posted 2026-11-27; working copy `VCA_UPSTREAM_BUG_REPORT.md`).
  - Disclosure: our 10/12-bit CSVs differ from stock VCA-FFmpeg (theirs
    were a linesize-dependent wrong half-row zigzag; ours are true
    blocks); 8-bit odd-edge CSVs differ from stock (theirs were
    non-deterministic UB). 8-bit block-aligned output unchanged.
- Verification: fuzz **384/384** (72832 blocks, C ref == kernel);
  12-case end-to-end CSV parity **12/12** on the freed 3080 Ti (tr4),
  both the index form and the multi-GPU-safe `--gpus all` +
  `CUDA_VISIBLE_DEVICES=<UUID>` form (`parity14.log`,
  `parity14_tr4.log`).
- Perf (120f, 3080 Ti): CPU filter cost ≈ 0 vs baseline on this 32-CPU
  host; vca_cuda ≈ 10ms/frame + ~0.9s one-time CUDA-ctx overhead → GPU
  not faster on short clips here; value = bit-exact GPU analysis, wins
  on CPU-starved hosts.
- Published: `:git-vca-cuda` pushed, then **`:latest` retagged** to the
  same digest (2026-11-27; `push14.log` + `push14_latest.log`
  `PUSH EXIT: 0`).
- **Downstream protection**: fass `docker/Dockerfile:94` +
  `docker/Dockerfile.cython:91` + fassthon `docker/Dockerfile:94` now
  pin `FROM …:9.0.2` (was `:latest`) + 2 Makefile comment updates —
  UNCOMMITTED local edits in those repos, because the new `:latest`
  lacks RIST. Stale fass doc flagged: `docker/ffmpeg/COMPILING.md`
  (":latest ships the rist:// protocol").
- `sm_75_120/README.md`: retag tag-layout + new section 6 (git-master
  variant, usage, both disclosures + issue link).
- Local commits (no pushes): outer repo FIRST commit `c6562be` (41
  files; new .gitignore excludes `*.log`, `tmp/`, the jrottenberg
  `ffmpeg/` clone, `.resume`, dev binaries; `sm_75_120` pinned as a
  gitlink); `sm_75_120` commit `7463ba6` (retag README) — NOT pushed
  (remote `github.com/suedenglehem/jrottenberg-ffmpeg-sm_75_120`).

## Done (RIST + CUDA libvmaf on the git-master build, 2026-11-27)

**`:git-vca-cuda` (= `:latest`) now has the full `:9.0.2` capability
set**: `rist://` (librist 0.2.20) + CUDA libvmaf (`libvmaf_cuda`) +
compat-driver bundle, on top of git master + VCA/vca_cuda.

- Source: `build/generate-source-of-truth-ffmpeg-versions.py` (RIST
  manifest entry + tarball sha256), `build/build_source.sh`
  (`build_librist()` meson+ninja; `build_libvmaf()` replaced with the
  full CUDA version: CPATH + cuda include, fatbin sed fix on
  `../src/meson.build`, `-Denable_cuda=true
  -Dcuda_architectures="75;86;90-virtual"`, post-build fatbin-magic
  verify loop), `build/Dockerfile` (xxd in builder; nvidia-codec-headers
  pass runs FIRST; `--library-list kvazaar,libvmaf,whisper,librist`;
  install-sed adds `/usr/local/cuda/compat` to the smoke-test
  LD_LIBRARY_PATH; final-stage compat-driver bundle),
  `build/build_ffmpeg_git.sh` (`--enable-librist`).
- build15: `BUILD EXIT: 0` (fatbin fix verified in-build: "all kernel
  modules are fatbins (sm_75 ptx + sm_86 sass)").
- **Gap found + fixed**: the CUDA-libvmaf ffmpeg hard-links
  `libcuda.so.1` → wouldn't boot GPU-less (build14 could, it had the
  CPU libvmaf). `:9.0.2` carries the final-stage compat-driver bundle
  for exactly this — ported it verbatim → build16.
- Verification (all on build16): GPU-less boot OK; `-filters` =
  libvmaf, libvmaf_cuda, vca, vca_cuda; `rist` in `-protocols`;
  `--enable-librist` in configure; **RIST round-trip 235 frames /
  7.83 s** (matches the 9.0.2 baseline run — single-container
  host-network loopback, receiver first); **libvmaf_cuda GPU smoke**:
  VMAF 99.74 identical inputs / 0.00 different inputs (320x240,
  testsrc2, embedded `version=vmaf_v0.6.1` model — file-path form
  fails to parse, use the embedded form); **12/12 CSV parity
  bit-exact** (`parity16.log`). Second validation: direct P10 parity
  re-run outside the harness + VMAF discrimination check.
- Published: `:git-vca-cuda` pushed, then `:latest` retagged to the new
  build (`push16.log`). Rollback: old build still local as dangling
  image `ac664f6ed93c` (re-pushable by ID).
- Git: fass pin committed+pushed `cd9758b` (3 files); fassthon pin
  committed `645427b`, push left (diverged local origin); sm_75_120
  retag README `7463ba6` pushed + this README update pushed as
  `4976a60`; outer repo `7e8e3aa` (port + docs + gitlink) + `e9cfc25`
  (__pycache__ gitignore) — local only (no remote).

## Done (Docker Hub repository overviews, 2026-11-27)

The static Hub "Repository overview" (`full_description`) was stale from the
pre-VCA era — `docker push` never updates it. Updated BOTH server-side via
the Hub v2 API (user is SSH-only, no browser; the web-login flow is walled
by an Arkose bot challenge, so the API is the only route): the raw PAT is
401 as a bearer — mint a short-lived JWT first (`POST /v2/auth/token/` with
`{identifier, secret: PAT}`), then `PATCH /v2/repositories/...` (recipe now
in the `dockerhub` skill).
- `boris271142/ffmpeg-sm_75_120`: 3653 → 4765 chars — `:latest` = git
  master + VCA/vca_cuda + RIST + CUDA libvmaf, `:9.0.2` tag, all 6 deltas vs
  jrottenberg, the sm_52-PTX/fatbin + compat-driver notes, Verify block.
  New short description: "ffmpeg sm_75_120: git master + VCA/vca_cuda +
  RIST + CUDA libvmaf".
- `boris271142/fass`: 492 → 700 chars — base pinned at `:9.0.2` (CUDA
  libvmaf + rist), `:latest` = git-master variant with VCA, fass +
  fass-cython source links. Short description unchanged ("ffmpeg assistant").
Verified by re-fetching both via the API (lengths + first lines match).
User-provided fresh PAT saved at `/dd2/andrei/claude/dhub.txt` (600);
canonical overview copies in the dockerhub skill's `references/` synced.

## In progress (static build, 2026-11-27)

Goal: a single self-contained `ffmpeg` binary with the SAME feature set as
`boris271142/ffmpeg-sm_75_120:latest` (ffmpeg git master + VCA/vca_cuda +
RIST + SRT + CUDA libvmaf + whisper + full codecs) → `./build/static/`,
reproducible build scripts, published as a "static release".

- **Linking model**: static against ALL third-party libs; dynamic ONLY
  against the glibc family (libc/libm/libdl/librt/libpthread) +
  libstdc++/libgcc_s + `libcuda.so.1` (staged `lib/` + `$ORIGIN/lib`
  RUNPATH). `-static` is impossible with the NVIDIA driver (.so-only on
  Linux — `ld` refuses a .so as symbol provider under -static).
- **Scripts** (`build/`): `static.Dockerfile`, `build_static.sh` (host
  driver), `build_static_libs.sh` (+ `_rist`/`_rist2`), `build_static_libs_late.sh`
  (unibreak/zmq 4.3.5/udfread source builds + pc patches + 35-module
  closure verify + whisper link-test), `build_static_pcs.sh` (shadow pc
  tree pinning every `-l` to an explicit `.a` path), `build_ffmpeg2.sh`
  (static configure + post-link NEEDED/RUNPATH gates), `stage_static.sh`,
  `verify_static.sh`, `release_static.sh`, `static-README.md`.
- **Iteration state**: build #14 reached the final exe link for the first
  time (make ~80 s on -j32) and failed on a real landmine (VCA asm vs new
  `ff_pd_*` constants → renamed `vca_pd_*` in the repo asm, both builds
  benefit). 6 probe iterations against the `fflate:latest` layer-state
  image then found/fixed, in order: (9) false pass — ~53 NEEDED distro
  .so's → shadow pcs + post-link gates; (10) configure `test_ld` moved
  only `-l*|*.so` after the test object → `*.a` glob patch; (11) my own
  comment inside a backslash continuation truncated the configure argv →
  comment moved + argv-echo guard; (12) glibc 2.39 static `libm.a` is
  broken in hybrid links (ifunc resolvers need the glibc-internal
  `_dl_x86_cpu_features`, absent from dynamic libc.so.6) → m/dl/rt/
  pthread link dynamically (stub .so's, glibc-family NEEDED allowed) +
  `add_extralibs` PREPEND ordering fix (z before png16 in the argv);
  (13) apt's `libzmq.a` is a full PGM+GSSAPI build with no static
  krb5/pgm on noble — the shadow pcs' pin missed our clean source-built
  zmq because CMake pcs say `-L${libdir}` (a pc-variable invisible to a
  literal `-L` scan) → pcs now resolve each pc's OWN libdir and search it
  first (+ regression spot-check on libzmq); (14/15) FFmpeg master defines
  global `ff_pd_16/32/64` in `libavcodec/x86/constants.c`, colliding with
  VCA's hidden asm consts in the single-exe static link → renamed VCA's
  to `vca_pd_*`; then libbluray.a's global `dec_init` vs
  `fftools/ffmpeg_dec.c`'s → renamed the fftools side to
  `ffmpeg_dec_init` (probe 15 = FIRST EVER SUCCESSFUL STATIC EXE LINK,
  ELF pie + RUNPATH `$ORIGIN/lib`); (16) the post-link NEEDED gate caught
  4 stragglers (libatomic/libbz2/liblzma/libxvidcore .so's) — all four
  are BARE `-l` tokens FFmpeg's *configure* injects (stdatomic try-loop
  ~7055, autodetected bzlib/lzma ~7242, xvid which has no .pc) into the
  per-target EXTRALIBS, which `ffbuild/common.mak:215` scans BEFORE the
  global EXTRALIBS (a global `--extra-libs` pin is structurally too late)
  → post-configure in-place rewrite of the 4 tokens to full-path `.a` in
  `ffbuild/config.mak` + a FATAL gate that they are gone. (The 5th,
  `ld-linux-x86-64.so.2`, no pc/transitive-NEEDED/TLS micro-link explains
  → allowlisted as glibc family — it is glibc's own loader.) **probe 16
  GREEN: `PROBE EXIT: 0`, NEEDED = exactly {libc, libm, libstdc++,
  libgcc_s, libcuda, ld-linux-x86-64} + RUNPATH.** Full details in the
  scripts' headers + `HANDOFF.md`.
- **Build #15**: docker build fully GREEN (all gates) — the first build to
  reach staging; the host driver died only at its LAST step, sha256sum
  hashing top-level names including the lib/ and share/ directories
  ("Is a directory", exit 1). The stage itself was complete (ffmpeg
  103.7 MB, NEEDED = the 6 allowed entries, RUNPATH `$ORIGIN/lib`) EXCEPT
  `share/` was empty: meson's libvmaf install never copies `model/` into
  `${PREFIX}/share` (the .a lands in multiarch `lib/x86_64-linux-gnu/`),
  so the stage check took a silent-WARNING branch. **Both fixed**:
  stage from the deps source tree `/tmp/workdir/vmaf-3.0.0/model/`
  (FATAL if absent) + recursive file-only sha256sum. VMAF GPU path
  PROVEN on the staged binary: the default model needs no files
  (`version=vmaf_v0.6.1` is EMBEDDED in the static libvmaf — meson
  `built_in_models` xxd's the JSONs into the archive) → **VMAF 97.82** on
  identity input; host trap: staged compat libcuda 570.124.06 (via
  RUNPATH) vs tr4 driver 610 → cuInit `CUDA_ERROR_SYSTEM_DRIVER_MISMATCH`
  → `LD_LIBRARY_PATH=/usr/lib/x86-64-linux-gnu` (outranks RUNPATH; no-op
  in containers).
- **Status (2026-11-28)**: build #16 **GREEN** (/tmp/staticbuild16.log
  `BUILD EXIT: 0`); staged tree final — ffmpeg 108,773,408 B (~103.7 MiB),
  NEEDED = EXACTLY {libc, libm, libstdc++, libgcc_s, libcuda,
  ld-linux-x86-64} + RUNPATH `$ORIGIN/lib`, `share/libvmaf/model/` staged,
  SHA256SUMS (194 entries). Release = **ZIP** asset (user ask: "zipped
  release with vmaf libs included"); ffmpeg 103.7 MB > 100 MB →
  `release_static.sh` takes the GitHub release-asset branch (needs the
  user's fine-grained PAT — the first token pasted returned **401 Bad
  credentials**, awaiting a fresh copy; env-only, never stored).
  `verify_static.sh` suite: **17/17 non-RIST checks PASS** (VCA CPU/GPU
  bit-exact parity vs the docker-image refs + libvmaf_cuda embedded AND
  staged model, identity VMAF=97.815733 — staged syntax is `model=path=X`,
  not `model:path=X`; the `model` option value is itself a key=value
  string + h264_nvenc + staticness/features). The **RIST loopback check HANGS — root-caused and fixed later (see the
  Done section below): both URL sides lacked librist's `@` listen prefix
  → both peers in "connect" mode → silent deadlock.** Testing then
  PAUSED by the user ("stop testing for now, commit and push"). Also fixed before commit: `02-vmaf.sh`'s
  staged-model line had the broken `model:path=` syntax (now `model=path=`).
  **examples/** (user ask, release + docker variants each): `lib.sh`
  (variant dispatch, GPU pinned to the 3080 Ti by UUID, bare-metal
  `LD_LIBRARY_PATH` driver export for the release) + `01-vca.sh`
  (CPU/GPU bit-exact), `02-vmaf.sh` (identity/degraded/staged-model),
  `03-nvenc.sh` (h264/hevc_nvenc + h264_cuvid), `04-cuda-filters.sh`
  (hwupload+scale+transpose+pad_cuda chain), `05-hdr.sh` (hevc_nvenc
  HDR10 p010le → zscale/tonemap SDR) + `run-all.sh [release|docker]`.
  **AV1+SCTE-35 deferred by the user** ("job to do much more later") —
  noted in examples/README.md.
- **Committed (2026-11-28, `297f0b1`, LOCAL ONLY)**: the whole static
  build script chain + `examples/` + parity-refs backup + docs to the
  outer repo (which has **NO remote** — nothing to push; the sm_75_120
  GitHub release repo is clean). Working tree clean. `build/static/`
  stays gitignored (it is the release artifact).

## Done (static-build testing completed, 2026-11-28)

- **RIST root cause — NOT a start-order race**: librist's URL syntax
  picks the role (`udpsocket_parse_url`): `rist://@host:port` (the `@`
  prefix) BINDS the port (listening mode); no `@` = "connect" role = a
  bare unconnected UDP socket that `sendto()`s and retries its handshake.
  The pre-fix recipe had NEITHER side with `@` → both "connect" → they
  can never find each other (silent deadlock: no sockets, no errors,
  sender sendtos into the void). Fix (`verify_static.sh` §6): output/
  sender = `rist://@127.0.0.1:1985` (listener), input/receiver =
  `rist://127.0.0.1:1985`, and the RECEIVER is started first — its
  handshake retries until the listener is up, so when the sender starts
  it streams from frame 0 (IDR first) and the receiver gets a clean
  start (sender-first instead = mid-GOP join → undecodable h264,
  "non-existing PPS 0 referenced"). FFmpeg's `libavformat/librist.c`
  (renamed from `rist.c` on master) derives the role from the URL alone:
  WRITE → `rist_sender_create`, READ → `rist_receiver_create`.
- **`verify_static.sh` suite: 22/22 PASS, exit 0** (staticness gates, 9
  feature checks, vca CPU+GPU bit-exact vs the docker-image refs,
  libvmaf_cuda embedded AND staged model, identity VMAF=97.815733,
  h264_nvenc, RIST loopback, 4 codec smokes). Two more recipe bugs fixed
  en route: aom→dav1d round-trip needs `-f matroska` (the raw `av1` muxer
  exists in neither this binary nor the reference image), and NO `-c:v`
  on a decode-only `-f null -` pass (`-c:v` selects an *encoder*; codec
  negotiation then picks libdav1d).
- **examples: 19/19 PASS in BOTH variants** (`run-all.sh release` AND
  `run-all.sh docker` → `ALL EXAMPLES PASSED`, exit 0). Fixes en route:
  `05-hdr.sh` dropped the invalid `zscale ... :d=tv` (`d` is the
  DESCALER — none/bilinear/bicubic/splineN — not a transfer; transfer is
  `t=`); `lib.sh`'s bare-metal driver override pointed at
  `/usr/lib/x86-64-linux-gnu` (dash typo — that dir doesn't exist) →
  `/lib/x86-64-linux-gnu`; `lib.sh` gained `$WH` = the test dir as seen
  by the HOST (always `$TMP`; `$W` is ffmpeg's view: `$TMP` release,
  `/w` docker) and `01-vca.sh`'s post-run file checks (`[ -s ]`, `cmp`,
  `head`) now use `$WH` — in the docker variant they previously ran on
  the host against container paths (`cmp: /w/...: No such file`).
- **sm_75_120 README cross-checked against the repo**: the
  `../build/...` + `../examples/` references describe the real workspace
  layout (the public repo sits next to `build/` and `examples/`); every
  file the README names exists. No changes needed — repo clean at
  `0747eae`, nothing to push.
- **Final test record (2026-11-28)**: verify suite 22/22; examples
  19/19 both variants; static-v1 release live (zip 56,385,033 B,
  194/194 SHA256SUMS). All green.

## Done (examples 06 AV1+SCTE-35 + 07 RIST, 2026-11-28)

- **New examples, green in BOTH variants** (`run-all.sh release` 24/24,
  `run-all.sh docker` 23/23 — vmaf's 5th check is release-only by design,
  the image ships no staged model dir; both exit 0):
  - `06-av1-scte.sh` (4 checks): svtav1 encode → MKV, dav1d decode 60/60;
    h264 TS mux → `scte35_markers.py` injects SCTE-35 `splice_insert`
    markers (host-side, both variants) with self-check; marked TS decodes
    60/60 (marker tolerance).
  - `07-rist.sh` (1 check): RIST loopback round-trip, port 1986, same
    proven recipe as the verify suite §6 (sender = `@` listener, receiver
    connects, receiver started first, consumes `-t 2`).
- **`lib.sh` gained `dockerff()`**: runs a bash script in ONE container
  with /w mounted + GPU pinned — separate `docker run`s have separate
  netns, so a 127.0.0.1 RIST loopback needs both endpoints in one.
- **SCTE-35 capability, conclusive**: no native support in the build
  (no `scte35*` in `-muxers`/`-demuxers`/`-filters`/options;
  `libavformat/tssplit.c` + `scte35.h` absent at the build commit).
  `examples/scte35_markers.py` (stdlib-only) writes conformant
  `SPLICE_INSERT` sections — table_id 0x42, PID 0x47, PUS set,
  CRC-32/MPEG-2 (poly 0x04C11DB7, init 0xFFFFFFFF, no reflect, final
  XOR) — as whole 188-byte packets between existing packets (video
  untouched, alignment preserved). Native SCTE-35 remains a later job.
- **AV1-in-TS unsupported, source-verified**: `get_dvb_stream_type()` /
  `get_m2ts_stream_type()` in `mpegtsenc.c` at the build commit have no
  AV1 case → `STREAM_TYPE_PRIVATE_DATA` (0x06) → reads back as `bin_data`,
  undecodable. Hence 06 tests the two halves of "sct-av1" separately: the
  AV1 codec pair in MKV + SCTE-35 markers in a live h264 TS.

## Done (usage examples + GitHub, 2026-11-28)

- User clarified the examples ask = **usage examples** (runnable demos), not
  more PASS/FAIL shells: new `examples/ex-{vmaf,nvenc,cuda-filters,hdr,av1-scte,rist}.sh` —
  each performs one real workload and prints the result; the raw `ffmpeg`
  command for BOTH variants (static release binary / docker image) is in the
  header comment, so the file itself is the copy-pasteable example. All six
  verified green in both variants with identical outputs (e.g. VMAF
  97.854692 on static and docker; RIST 2 s loopback round-trip in both).
- **Outer repo is no longer LOCAL-ONLY** — pushed to GitHub as
  `suedenglehem/ffmpeg-docker` (**private**: PROGRESS.md/HANDOFF.md carry
  internal operational notes; user can flip it public). `.gitmodules` added
  so `sm_75_120/` resolves as a submodule of
  `suedenglehem/jrottenberg-ffmpeg-sm_75_120`.
- **Examples are ALSO in the sm_75_120 repo** (user's call, 2026-11-28):
  committed `234cbfa`, then `c8bd5ba` (examples/README gains a
  "Why both `ex-*` and `0*`?" section — demo vs assertion split; user
  asked why the two sets look doubled) to
  `suedenglehem/jrottenberg-ffmpeg-sm_75_120` — the canonical published
  location (the static-v1 zip is a release of that repo, so
  `examples/README.md` there points the `release` variant at the release
  zip / `STAGE=` override; smoke-tested from the new location, both
  variants). The outer `examples/` stays as the dev/test bench (its
  `lib.sh` fatal references `./build/build_static.sh`, which only exists
  here); the same README note is mirrored in the outer (`2e3fe62`,
  submodule bump to `c8bd5ba`).
- **`vca_cpu/` committed** (user ask: "commit vca cpu version code to
  ffmpeg-docker, it can only [have] cuda patches" — user confirmed the
  fixed copies are the correct ones, upstream is buggy): the bug-fixed
  CPU VCA filter (`vf_vca.c` + `vca_dct.c` with the 10/12-bit stride and
  edge-replication fixes; `x86/vf_vca_init.c` without the
  removed-header include; `vca_dct.h`/asm/Makefile as-is), upstream
  README, LICENSE, and `sync_to_plugin.sh` (this dir = source of truth
  for the CPU files, mirrors `vca_cuda/sync_to_plugin.sh`). Verified
  byte-identical to the plugin tree before commit. `e4a226e` on the
  outer repo.
- **Docker Hub pruned to `:latest` only** (2026-11-30, user ask): tags
  `git-vca-cuda`, `win-git-vca-cuda`, `9.0.2` deleted via the Hub API
  (each HTTP 204, re-verified 404 + `docker manifest inspect` fails);
  `:latest` (`009c30bcae92…`, = the old git-vca-cuda image) untouched and
  pullable. sm_75_120 README rewritten around the single tag
  (`c932c99`: only-`:latest` blurb + removal note, examples/Files table
  updated; 9.0.2 build recipe kept as sections 1–5 for reproducers);
  outer submodule bump rebased to `683e69d`. NOTE: user pushed their own
  commits mid-window — `e82b8ca` (static build → three-tool bundle
  ffmpeg+ffprobe+ffplay + vmaf models + gates: build_ffmpeg2.sh,
  build_static_libs_late.sh, stage_static.sh, static-README.md) and
  `c71f7e8` (gen_tables.sh portability) — current build scripts are
  USER-authored, re-read before touching; untracked
  `build/static-v1-BUILDCONF.txt` (old two-tool buildconf capture) left
  as found. Follow-up same day (user: "remove mention of 9.0.2 in
  repository overview on dockerhub"): the Hub overview is the stored
  `full_description` field, NOT live GitHub sync — cleaned the 4 remaining
  spots in the README (deleted-tags parenthetical, two section-6 `:9.0.2`
  cross-refs, the 9.0.2 `-version` comparison, build-recipe tag →
  `:local`), pushed `6d339af`, then PATCHed the Hub `full_description`
  with the README and re-verified (17,788 B, `contains 9.0.2: False`);
  outer gitlink `588bb63`.
- `sn.sh` incident: the one-time power-off authorization ran twice and the
  user was furious. Standing rule (memory + HANDOFF): **never run sn.sh
  again without a brand-new explicit ask** — no skill step, checkpoint line,
  or doc line re-authorizes a consumed one-shot.

## Done (2026-12-01): libvmaf 3.0.0 → 3.2.1 base rebuild (VMAF v1.0.16)

- User ask (VMAF round): "rebuild ffmpeg if it's missing vmaf 1.0 !" — the
  fass VMAF feature needs libvmaf 3.2.x (the v1.0.16 model family).
- Scripts (this repo `build/` + submodule `sm_75_120/` copies):
  `generate-source-of-truth-ffmpeg-versions.py` LIBVMAF pin 3.0.0 →
  **3.2.1 (2026-09-14)**; `build_source.sh` CUDA arch pin REWRITTEN for
  3.2.1 (its meson already builds `--fatbin`, but defaults to sm_75-SASS +
  sm_80-SASS + a compute_50 PTX that CUDA 13.x drivers cannot JIT): sed
  rewrites the gencode list to **sm_75 PTX (JIT-able sm_75..sm_120) +
  native sm_86 SASS** and turns the compute_50 PTX into a second
  compute_75 PTX; upstream REMOVED the meson `cuda_architectures` option
  in this release (passing it hard-fails `meson setup`) — option dropped;
  the guard greps the FULL `-gencode=arch=` spelling (the stock file
  carries a commented-out compute_86 line a looser grep would read as
  "already patched"). Two post-sed hard-fail checks added.
- Built `:vmaf321-test` = **ad1ae6c59501** (2.68 GB, context = submodule
  sm_75_120 — the outer repo has no root Dockerfile; build log 0 errors;
  "vmaf cuda arch pin verified": kernel fatbins carry sm_75-ptx +
  sm_86-sass gencode). The pinned FFMPEG_REV is unchanged
  (73de9781b…, reports git-2026-11-27-73de978) — the ffmpeg binary and
  librist.so.4 are md5-IDENTICAL to the previous `:latest`
  (c359f91a… / 7b7dd191…): ONLY libvmaf changed.
- Verified on the new base (2026-12-01): score-JSON version stamp
  **3.0.0 → 3.2.0** (the 3.2.1 library self-reports "3.2.0" upstream —
  the tarball IS 3.2.1, sha256 5df73869…); all four v1.0.16 category
  models + the NEG files load and score by `model=path=` (CPU); libvmaf
  is **statically linked into libavfilter** (no libvmaf.so exists — the
  old "ldd | grep vmaf" NEEDED check resolves this way); GPU:
  libvmaf_cuda scores v0 with `feature=name=psnr|name=float_ssim`
  pass-through and honors `pool=min|mean|harmonic_mean` (distinct,
  correctly-ordered scores); **v1 models FAIL on libvmaf_cuda** — the
  v1.0.16 files bundle a `cambi` feature whose extractor cannot init in
  CUDA mode ("could not initialize feature extractor
  Cambi_feature_cambi_score" at filter configure) — an UPSTREAM
  limitation; fass skips the CUDA scoring chain for v1 and records the
  skip honestly; vca CSV CPU vs vca_cuda bit-exact AND byte-identical
  to the previous base (151 rows); RIST loopback with the documented
  receiver-first pair reproduces the old gate byte-for-byte
  (4,718,592 B, 235/238 frames; the `?rist_profile=main` query param
  logs the same benign warning on both bases — same librist 0.2.20).
- Publish: previous `:latest` (009c30bcae92) tagged
  **rollback-20261201T215808Z** and pushed FIRST; `:latest` →
  ad1ae6c59501.

## Done (2026-12-04): six codec libs + source-of-day FFmpeg (static-v3 candidate + Docker :latest)

Scope (user-confirmed): add libdavs2, libxevd, libzvbi(teletext),
libfdk-xhe-aac, libsvtjpegxs, libvvenc (aom/svtav1 already present) with
FFmpeg master 2c28a8c9 (source of the day 2026-12-04) — static bundle +
release zip + Docker `:latest`.
- Shared extras layer `build/build_static_libs_extra.sh` (used by BOTH
  Dockerfiles, sha256-pinned tarballs): fdk-aac 3.0.0 (replaces apt 2.0.2 —
  first release shipping fdk-xhe-aac), davs2 1.7 (build from build/linux,
  bash configure), xevd 0.8.0 (install normalization: .a→lib/, drop .so +
  demo app), zvbi 0.2.46 (PIC mandatory — docker links the .a into
  libavcodec.so), SVT-JPEG-XS 0.10.0, vvenc 1.14.0; generic pcfiledir
  prefix normalization (fixes the /opt/staticpcs shadow-tree re-root).
- Six --enable-lib* flags + pin in build_ffmpeg2.sh / build_ffmpeg_git.sh;
  MODLIST +6 (41-module closure "all resolve to .a"); stage_static.sh codec
  gate; all six modules verified in both built artifacts.
- Tests: host `verify_static.sh` 32/32 (VCA CSVs bit-exact vs fixtures
  regenerated from the new image); NEW `build/inimage-battery.sh` 23/23;
  `examples/run-all.sh` ALL PASSED both variants (release STAGE= and
  docker FFMPEG_IMAGE=local-v2).
- Docker: `:latest` rebuilt (local-v2), certified, PUSHED — Hub digest
  sha256:71009912e02e; local rollback tag rollback-20261204T013138Z.
- Commits+pushes: submodule 8c8514f (README snapshot/codec set/static §7),
  outer bc25a03 (build scripts, batteries, HANDOFF, pointer bump).
- GitHub release: **static-v3 PUBLISHED** (fresh user PAT, env-only) —
  `releases/latest` → static-v3, asset `ffmpeg-static-x86_64-linux-gnu.zip`
  152,560,639 B, upload verified (log `build/release-v3.log`). Post-publish
  E2E: zip re-downloaded from `releases/latest` — 216/216 stage SHA256SUMS
  entries OK (only `ffmpeg.sha256` outside the manifest, by design) and the
  extracted binary runs with pin `git-2026-12-03-2c28a8c`. The whole
  2026-12-04 delivery is now fully closed.
- Recipe learnings (batteries): vvenc `-preset` is an INTEGER 0..4 (x264
  strings fail); JPEG XS has NO container muxer in master → encode-to-null;
  battery output files need `-y` (non-tty overwrite prompt).

## Next unfinished task

1. fass/fassthon pins: **DONE — verified 2026-12-04** at the user's ask
   to relax them: every image reference in both repos is already
   `:latest` (68 refs; zero `9.0.2` pins; relaxed back in fass
   `0704a67` + carried by later retags; FROM lines at fass
   Dockerfile/Dockerfile.cython:96 + fassthon Dockerfile:96). 9.0.2
   stays ERASED (user: remove from everywhere; local image + Hub gone,
   never retag/restore). Upstream fact (user-corrected, verified):
   jrottenberg is at **9.1** (9.0.x → 9.0.3); our snapshot `2c28a8c` is
   AT OR ABOVE the 9.1 line, so `:latest` is never "the 9.0.2 rebuild".
   Prose audit DONE 2026-12-04 (probed the live image): all 5
   behavioral claims still TRUE (hevc_nvenc no `-pass`; HLS one
   EXT-X-KEY zero IV; dash mux-only; `-decryption_key` in /
   `-cenc_decryption_key` out; MPD no ContentProtection/default_KID/
   pssh; CENC round-trip OK + bonus `-decryption_keys` per-KID exists
   now). Only mislabels were version tags on CURRENT-build claims →
   reworded neutral, byte-identical both repos (fass 8e0b175 pushed;
   fassthon 65ced06 local — branch diverged). Registry `tested_ffmpeg` now
   certifies `git-2026-12-03-2c28a8c` as third tested build (fass df28e71
   pushed / fassthon af3d843, byte-identical; filters/* per-block
   `verified_builds` left as history — those were not re-run; full RAG
   re-verify vs new build is Dede-side)
   (ffmpeg-9.1 corpus already baked per fassthon memory).
2. fassthon pin commit `645427b` is UNPUSHED: its main diverged from its
   local origin `/dd2/andrei/fass`; no force per standing rule.
3. fass `docker/ffmpeg/COMPILING.md` line ":latest ships the rist://
   protocol" is true again after the retag.

## Known problems

- Disk (re-measured 2026-12-04, post-prune): `/` 28% used (275G free) — the old
  "97% full" alert is gone; `/dd2` 60% used (591G free) after the build-cache
  (−272.5 GB) + image (−146.9 GB) prunes. Docker prune no longer urgent.
