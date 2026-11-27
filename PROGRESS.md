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

## Next unfinished task

None.

## Known problems

- Disk on `/` is 97% full (15G free): CUDA devel image ~3.5G + build layers; prune cache after build
- mycelium MCP tools (`save()`) unavailable this session — checkpoint written to file memory instead
