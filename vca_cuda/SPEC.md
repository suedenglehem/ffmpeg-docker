# vca_cuda — bit-exact CUDA port of the VCA filter — arithmetic spec

Source of truth: `build/VCA-FFmpeg/libavfilter/{vf_vca.c,vca_dct.c,vca_dct.h,x86/*}`.
x264-derived fixed-point DCTs (`g_t4/8/16/32`), int16 intermediate values.

## Per-plane geometry (config_input)
- pxl_depth = 1 (8-bit) or 2 (10/12-bit, LE u16); bit_depth = 8/10/12; stride in pixels = linesize/pxl_depth
- w_blocks=ceil(w/B), h_blocks=ceil(h/B), w_pxls=w_blocks*B, n_blocks=w_blocks*h_blocks (B=blocksize 8/16/32, default 32)

## Per block (row-major block order, top row-block to bottom)
1. Copy B×B pxls from plane into int16 buffer; right/bottom edge: replicate last valid pxl (padding_r/B = B-(src_w-blockX) clamped; same bottom)
2. DCT (function of B + lowpass), all shifts arithmetic:
   - full dctN: two passes; shift1 = log2(B)-1+bit_depth-8, shift2 = log2(B)+5 (8/9/10/11); per line: `dst = (int16)((Σ g_tN·x + (1<<(shift-1))) >> shift)`
   - lowpass8: 2×2 sums `sum=(int16)(a+b+c+d)` wrapped, avg=sum>>2, dct4(avg, bd), embed 4×4 in top-left of 8×8 zeros, **dst[0]=(int16)(totalSum16 <<1)** (int16 wraps), E×2 (see 4)
   - lowpass16/32: same but avg 8×8/16×16 → dct8/dct16, totalSum is **int32**, dst[0]=(int16)(totalSum>>1) / (totalSum>>3), E×2
3. Energy: `for i in 0..B²-1: E += (uint32)((weights[i]*|out[i]|) >> 8)`; weights int16 arrays; uint32 exact
4. brightness: `L += (uint32)sqrt((double)out[0])` (double sqrt, trunc)
5. temporal (frames ≥2): `h += (double)abs((int)E[b]-(int)Eprev[b])`, energy stored→prev after frame
6. yuview extras: per-block brightness[] and energy_dif[] arrays (same values)

## Frame output (CSV, exact printf shapes)
- header once: `POC,E,h` + `,L` + `,EV,hV,EU,hE` + `,LV,LU` (note upstream's literal `hE`!)
- row: `%4lld` frame_count_out (space-padded), `,%d,%f` E[0],h[0]; `,%d` L[0]; chroma U then V (EV/hV then EU/hE per code), `,%d,%d` L1,L2
- E_total/(n_blocks*90.0), L_total/n_blocks (uint32 / → double? NO: `L /= n_blocks` is **integer** uint32 division → then printed %d), h_total/(n_blocks*18.0)

## Slice decomposition — h accumulation ORDER is part of bit-exactness
- nb_jobs = FFMIN(h_blocks, nb_threads); slice j rows: [h_blocks*j/nb_jobs, h_blocks*(j+1)/nb_jobs)*B
- h = Σ_j (slice h, blocks row-major within slice) — double adds in exactly this order, then h/=…
- E, L uint32 → order-irrelevant
- vca_cuda must replicate slice order + -threads given; test harness fixes -threads
- default options: blocksize=32, lowpass=true, simd=true, brightness=false, chroma=false, n=-1

## Oracle
Built CPU image `vca` filter CSV on corpus (random/gradient/odd-size/10bit). Verify C vs SIMD (simd=0 vs 1) identical; if they differ → target SIMD path (default) instead of C.

## vca_cuda design
- new filter `vca_cuda`, same options (simd meaningless), input AV_PIX_FMT_CUDA yuv420p(/p10), hwframes required
- kernel1: 1 thread per analysis block — replicates steps 1-5 per block (energy, bright, dif arrays); partial L/h per slice in exact order (slice kernel or per-slice sequential adds in same order)
- energy_prev buffer lives on GPU across frames; final reduction kernel sums slice partials j=0..nb_jobs-1 (double, same order)
- CSV + yuview emitted on host with identical printf formats
- nvcc via ffmpeg's existing .cu infra (--enable-cuda-nvcc), nvccflags unchanged
