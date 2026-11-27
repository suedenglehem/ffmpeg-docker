// fuzz.cu — per-block bit-exactness fuzzer: CUDA analyze kernel vs the
// verbatim upstream C reference (ref_vca_dct.c).
// Compares per analysis block: energy, brightness and the FULL coefficient
// array. Covers all blocksize x lowpass x pxl_depth combos, padded and
// unpadded edges, bit depths 8/10/12.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <vector>

#include <cuda_runtime.h>

#include "vca_kernel.cuh"           // tables go to __constant__ memory

extern "C" {
void ff_vca_dct8_c(const int16_t* block, int16_t* dst, int bit_depth);
void ff_vca_dct16_c(const int16_t* block, int16_t* dst, int bit_depth);
void ff_vca_dct32_c(const int16_t* block, int16_t* dst, int bit_depth);
void ff_vca_lowpass_dct8_c(const int16_t* src, int16_t* dst, int bit_depth);
void ff_vca_lowpass_dct16_c(const int16_t* src, int16_t* dst, int bit_depth);
void ff_vca_lowpass_dct32_c(const int16_t* src, int16_t* dst, int bit_depth);
uint32_t ff_calc_weighted_coeff(unsigned blocksize, int16_t* coeff_buffer, int enable_lowpass);
void ff_copy_vals_buffer(unsigned pxl_depth, unsigned offset, unsigned blocksize,
                         uint8_t* src, unsigned stride, int16_t* buffer,
                         unsigned padding_r, unsigned padding_b);
}

static uint64_t g_rng = 0x9E3779B97F4A7C15ull;
static uint32_t rnd()
{
    g_rng ^= g_rng << 13; g_rng ^= g_rng >> 7; g_rng ^= g_rng << 17;
    return (uint32_t)(g_rng >> 32);
}

#define CK cuda_call(__func__, __LINE__)
static void cuda_call(const char* f, int l)
{
    cudaError_t e = cudaGetLastError();
    if (e != cudaSuccess) { fprintf(stderr, "CUDA %s:%d: %s\n", f, l, cudaGetErrorString(e)); exit(2); }
}

struct Cfg { int B, LP, PD; };

static int g_fail = 0, g_pass = 0, g_blocks = 0;

template <int B, int LP, int PD>
static void run_case(int w_src, int h_src, unsigned bit_depth, const uint8_t* plane)
{
    const int stride_px = ((w_src * PD + 63) / 64) * 64 / PD;   // aligned "pixel" stride like a real frame
    const int w_blocks = (w_src + B - 1) / B;
    const int h_blocks = (h_src + B - 1) / B;
    const int n_blocks = w_blocks * h_blocks;

    std::vector<uint32_t> rE(n_blocks), rL(n_blocks), dE(n_blocks), dL(n_blocks);
    std::vector<int16_t> rC((size_t)n_blocks * B * B), dC((size_t)n_blocks * B * B);

    // ---- host reference: exactly the slice-macro call sequence ----
    const int pd = PD;
    for (int by = 0; by < h_blocks; by++)
    {
        unsigned blockY = (unsigned)(by * B);
        unsigned padding_b = (blockY + B > (unsigned)h_src) ? (blockY + B - h_src) : 0;
        for (int bx = 0; bx < w_blocks; bx++)
        {
            unsigned blockX = (unsigned)(bx * B);
            unsigned padding_r = (blockX + B > (unsigned)w_src) ? (blockX + B - w_src) : 0;
            unsigned offset = (blockX + blockY * stride_px) * pd;   /* BUG#3: row part in pixel units */
            int16_t blk[B * B], out[B * B];
            // NB: stride_px passed exactly as vf_vca.c passes it (linesize/pxl_depth)
            ff_copy_vals_buffer(pd, offset, B, (uint8_t*)plane, stride_px, blk, padding_r, padding_b);
            if (LP) {
                if (B == 8)  ff_vca_lowpass_dct8_c(blk, out, bit_depth);
                if (B == 16) ff_vca_lowpass_dct16_c(blk, out, bit_depth);
                if (B == 32) ff_vca_lowpass_dct32_c(blk, out, bit_depth);
            } else {
                if (B == 8)  ff_vca_dct8_c(blk, out, bit_depth);
                if (B == 16) ff_vca_dct16_c(blk, out, bit_depth);
                if (B == 32) ff_vca_dct32_c(blk, out, bit_depth);
            }
            int i = by * w_blocks + bx;
            rE[i] = ff_calc_weighted_coeff(B, out, LP);
            rL[i] = (uint32_t)sqrt((double)out[0]);
            memcpy(&rC[(size_t)i * B * B], out, sizeof(int16_t) * B * B);
        }
    }

    // ---- device ----
    const size_t plane_bytes = (size_t)stride_px * h_src * PD;
    uint8_t* d_plane; uint32_t *dE_p, *dL_p; int16_t *dC_p, *s_blk, *s_tmp;
    cudaMalloc(&d_plane, plane_bytes); CK;
    cudaMalloc(&dE_p, sizeof(uint32_t) * n_blocks); CK;
    cudaMalloc(&dL_p, sizeof(uint32_t) * n_blocks); CK;
    cudaMalloc(&dC_p, sizeof(int16_t) * (size_t)n_blocks * B * B); CK;
    cudaMalloc(&s_blk, sizeof(int16_t) * (size_t)n_blocks * B * B); CK;
    cudaMalloc(&s_tmp, sizeof(int16_t) * (size_t)n_blocks * B * B); CK;
    cudaMemcpy(d_plane, plane, plane_bytes, cudaMemcpyHostToDevice); CK;

    analyze_plane_kernel<B, LP, PD><<<(n_blocks + 255) / 256, 256>>>(
        d_plane, w_src, h_src, stride_px, bit_depth, n_blocks, w_blocks, dE_p, dL_p, dC_p, s_blk, s_tmp);
    {
        cudaError_t le = cudaGetLastError();
        if (le != cudaSuccess)
            fprintf(stderr, "launch failed: case B=%d LP=%d PD=%d %dx%d bd=%u nb=%d grid=%d err=%s\n",
                    B, LP, PD, w_src, h_src, bit_depth, n_blocks, (n_blocks + 63) / 64,
                    cudaGetErrorString(le));
    }
    CK;
    cudaMemcpy(dE.data(), dE_p, sizeof(uint32_t) * n_blocks, cudaMemcpyDeviceToHost); CK;
    cudaMemcpy(dL.data(), dL_p, sizeof(uint32_t) * n_blocks, cudaMemcpyDeviceToHost); CK;
    cudaMemcpy(dC.data(), dC_p, sizeof(int16_t) * (size_t)n_blocks * B * B, cudaMemcpyDeviceToHost); CK;
    cudaFree(d_plane); cudaFree(dE_p); cudaFree(dL_p); cudaFree(dC_p);
    cudaFree(s_blk); cudaFree(s_tmp);

    // ---- compare ----
    for (int i = 0; i < n_blocks && g_fail < 20; i++)
    {
        g_blocks++;
        bool ok = dE[i] == rE[i] && dL[i] == rL[i] &&
                  !memcmp(&dC[(size_t)i*B*B], &rC[(size_t)i*B*B], sizeof(int16_t)*B*B);
        if (!ok) {
            g_fail++;
            fprintf(stderr, "FAIL B=%d LP=%d PD=%d bd=%u %dx%d block %d (bx=%d by=%d)\n",
                    B, LP, PD, bit_depth, w_src, h_src, i, i % w_blocks, i / w_blocks);
            if (dE[i] != rE[i]) fprintf(stderr, "  energy dev=%u ref=%u\n", dE[i], rE[i]);
            if (dL[i] != rL[i]) fprintf(stderr, "  bright dev=%u ref=%u\n", dL[i], rL[i]);
            for (int k = 0; k < B * B; k++)
                if (dC[(size_t)i*B*B+k] != rC[(size_t)i*B*B+k]) {
                    fprintf(stderr, "  coef[%d] dev=%d ref=%d (first at k=%d)\n",
                            k, dC[(size_t)i*B*B+k], rC[(size_t)i*B*B+k], k);
                    break;
                }
        }
    }
    if (g_fail == 0) g_pass++;
}

static void dispatch(int B, int LP, int PD, int w, int h, unsigned bd, const uint8_t* plane)
{
#define CASE(B_, LP_, PD_) if (B==B_ && LP==LP_ && PD==PD_) { run_case<B_, LP_, PD_>(w, h, bd, plane); return; }
    CASE(8, 0, 1) CASE(8, 1, 1) CASE(16, 0, 1) CASE(16, 1, 1) CASE(32, 0, 1) CASE(32, 1, 1)
    CASE(8, 0, 2) CASE(8, 1, 2) CASE(16, 0, 2) CASE(16, 1, 2) CASE(32, 0, 2) CASE(32, 1, 2)
    fprintf(stderr, "bad cfg\n"); exit(2);
}

int main()
{
    setvbuf(stdout, nullptr, _IOLBF, 0);   // keep stdout/stderr interleaved
    // Pick the GPU with the most free memory (host is shared with other jobs).
    int ndev = 0, best = 0; size_t best_free = 0;
    cudaGetDeviceCount(&ndev);
    for (int i = 0; i < ndev; i++) {
        size_t f = 0, t = 0;
        if (cudaSetDevice(i) == cudaSuccess && cudaMemGetInfo(&f, &t) == cudaSuccess && f > best_free)
            best_free = f, best = i;
    }
    cudaSetDevice(best);
    printf("using GPU %d (%zu MB free)\n", best, best_free >> 20);

    const int depths1[] = {8, 10, 12};
    struct { int B; int sizes[4][2]; } szs[] = {
        { 8, {{8,8},{100,68},{37,29},{13,11}} },
        {16, {{16,16},{100,68},{97,71},{17,17}} },
        {32, {{32,32},{1918,1078},{100,68},{65,63}} },
    };
    int cases = 0;
    for (int ci = 0; ci < 3; ci++) {
        int B = szs[ci].B;
        for (int si = 0; si < 4; si++) {
            int w = szs[ci].sizes[si][0], h = szs[ci].sizes[si][1];
            for (int PD = 1; PD <= 2; PD++) {
                size_t plane_bytes = (size_t)((( (w*PD + 63)/64 )*64/PD)) * h * PD + 4096;
                std::vector<uint8_t> plane(plane_bytes);
                for (int iter = 0; iter < 8 && g_fail < 20; iter++) {
                    for (size_t k = 0; k < plane.size(); k++) plane[k] = (uint8_t)rnd();
                    unsigned bd = (PD == 1) ? 8 : depths1[iter % 3];
                    dispatch(B, 0, PD, w, h, bd, plane.data());
                    dispatch(B, 1, PD, w, h, bd, plane.data());
                    cases += 2;
                }
            }
        }
    }
    printf("%d/%d cases passed, %d blocks compared, %d FAIL%s\n",
           g_pass, cases, g_blocks, g_fail, g_fail ? " !!!" : "");
    return g_fail ? 1 : 0;
}
