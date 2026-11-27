// vca_kernel.cuh — CUDA device port of vca_dct.c, bit-exact.
// Every arithmetic statement mirrors upstream verbatim:
//  - int16_t wraparound via (int16_t) casts (two's complement, same as gcc)
//  - arithmetic >> on int; (1 << (shift-1)) rounding add
//  - lowpass8 totalSum is int16 (wraps); lowpass16/32 totalSum is int32
//  - energy: (uint32)((uint16 weights[i] * abs(int16 coef[i])) >> 8), *2 if B>=16 && lowpass
//  - brightness: (uint32)sqrt((double)out[0])
#ifndef VCA_KERNEL_CUH
#define VCA_KERNEL_CUH

#include <stdint.h>
#include <math.h>

#ifndef VCA_TBL_QUAL
#define VCA_TBL_QUAL __constant__
#endif
#include "vf_vca_cuda_tables.h"   // generated; qualified VCA_TBL_QUAL (__constant__)

static __device__ __forceinline__ int safe_abs_i16(int16_t v)
{
    return (v < 0) ? -(int)v : (int)v;   // upstream: _Generic → abs(int)
}

// ---------------------------------------------------------------------------
// partial butterflies — verbatim ports of vca_dct.c:185..367
// ---------------------------------------------------------------------------
static __device__ __forceinline__ void d_partial_butterfly4(const int16_t* src, int16_t* dst, int shift, int line)
{
    int j;
    int E[2], O[2];
    int add = 1 << (shift - 1);

    for (j = 0; j < line; j++)
    {
        E[0] = src[0] + src[3];
        O[0] = src[0] - src[3];
        E[1] = src[1] + src[2];
        O[1] = src[1] - src[2];

        dst[0] = (int16_t)((g_t4[0][0] * E[0] + g_t4[0][1] * E[1] + add) >> shift);
        dst[2 * line] = (int16_t)((g_t4[2][0] * E[0] + g_t4[2][1] * E[1] + add) >> shift);
        dst[line] = (int16_t)((g_t4[1][0] * O[0] + g_t4[1][1] * O[1] + add) >> shift);
        dst[3 * line] = (int16_t)((g_t4[3][0] * O[0] + g_t4[3][1] * O[1] + add) >> shift);

        src += 4;
        dst++;
    }
}

static __device__ __forceinline__ void d_partial_butterfly8(const int16_t* src, int16_t* dst, int shift, int line)
{
    int j, k;
    int E[4], O[4];
    int EE[2], EO[2];
    int add = 1 << (shift - 1);

    for (j = 0; j < line; j++)
    {
        for (k = 0; k < 4; k++)
        {
            E[k] = src[k] + src[7 - k];
            O[k] = src[k] - src[7 - k];
        }

        EE[0] = E[0] + E[3];
        EO[0] = E[0] - E[3];
        EE[1] = E[1] + E[2];
        EO[1] = E[1] - E[2];

        dst[0] = (int16_t)((g_t8[0][0] * EE[0] + g_t8[0][1] * EE[1] + add) >> shift);
        dst[4 * line] = (int16_t)((g_t8[4][0] * EE[0] + g_t8[4][1] * EE[1] + add) >> shift);
        dst[2 * line] = (int16_t)((g_t8[2][0] * EO[0] + g_t8[2][1] * EO[1] + add) >> shift);
        dst[6 * line] = (int16_t)((g_t8[6][0] * EO[0] + g_t8[6][1] * EO[1] + add) >> shift);

        dst[line] = (int16_t)((g_t8[1][0] * O[0] + g_t8[1][1] * O[1] + g_t8[1][2] * O[2] + g_t8[1][3] * O[3] + add) >> shift);
        dst[3 * line] = (int16_t)((g_t8[3][0] * O[0] + g_t8[3][1] * O[1] + g_t8[3][2] * O[2] + g_t8[3][3] * O[3] + add) >> shift);
        dst[5 * line] = (int16_t)((g_t8[5][0] * O[0] + g_t8[5][1] * O[1] + g_t8[5][2] * O[2] + g_t8[5][3] * O[3] + add) >> shift);
        dst[7 * line] = (int16_t)((g_t8[7][0] * O[0] + g_t8[7][1] * O[1] + g_t8[7][2] * O[2] + g_t8[7][3] * O[3] + add) >> shift);

        src += 8;
        dst++;
    }
}

static __device__ __forceinline__ void d_partial_butterfly16(const int16_t* src, int16_t* dst, int shift, int line)
{
    int j, k;
    int E[8], O[8];
    int EE[4], EO[4];
    int EEE[2], EEO[2];
    int add = 1 << (shift - 1);

    for (j = 0; j < line; j++)
    {
        for (k = 0; k < 8; k++)
        {
            E[k] = src[k] + src[15 - k];
            O[k] = src[k] - src[15 - k];
        }

        for (k = 0; k < 4; k++)
        {
            EE[k] = E[k] + E[7 - k];
            EO[k] = E[k] - E[7 - k];
        }

        EEE[0] = EE[0] + EE[3];
        EEO[0] = EE[0] - EE[3];
        EEE[1] = EE[1] + EE[2];
        EEO[1] = EE[1] - EE[2];

        dst[0] = (int16_t)((g_t16[0][0] * EEE[0] + g_t16[0][1] * EEE[1] + add) >> shift);
        dst[8 * line] = (int16_t)((g_t16[8][0] * EEE[0] + g_t16[8][1] * EEE[1] + add) >> shift);
        dst[4 * line] = (int16_t)((g_t16[4][0] * EEO[0] + g_t16[4][1] * EEO[1] + add) >> shift);
        dst[12 * line] = (int16_t)((g_t16[12][0] * EEO[0] + g_t16[12][1] * EEO[1] + add) >> shift);

        for (k = 2; k < 16; k += 4)
        {
            dst[k * line] = (int16_t)((g_t16[k][0] * EO[0] + g_t16[k][1] * EO[1] + g_t16[k][2] * EO[2] +
                                       g_t16[k][3] * EO[3] + add) >> shift);
        }

        for (k = 1; k < 16; k += 2)
        {
            dst[k * line] =  (int16_t)((g_t16[k][0] * O[0] + g_t16[k][1] * O[1] + g_t16[k][2] * O[2] + g_t16[k][3] * O[3] +
                                        g_t16[k][4] * O[4] + g_t16[k][5] * O[5] + g_t16[k][6] * O[6] + g_t16[k][7] * O[7] +
                                        add) >> shift);
        }

        src += 16;
        dst++;
    }
}

static __device__ __forceinline__ void d_partial_butterfly32(const int16_t* src, int16_t* dst, int shift, int line)
{
    int j, k;
    int E[16], O[16];
    int EE[8], EO[8];
    int EEE[4], EEO[4];
    int EEEE[2], EEEO[2];
    int add = 1 << (shift - 1);

    for (j = 0; j < line; j++)
    {
        for (k = 0; k < 16; k++)
        {
            E[k] = src[k] + src[31 - k];
            O[k] = src[k] - src[31 - k];
        }

        for (k = 0; k < 8; k++)
        {
            EE[k] = E[k] + E[15 - k];
            EO[k] = E[k] - E[15 - k];
        }

        for (k = 0; k < 4; k++)
        {
            EEE[k] = EE[k] + EE[7 - k];
            EEO[k] = EE[k] - EE[7 - k];
        }

        EEEE[0] = EEE[0] + EEE[3];
        EEEO[0] = EEE[0] - EEE[3];
        EEEE[1] = EEE[1] + EEE[2];
        EEEO[1] = EEE[1] - EEE[2];

        dst[0] = (int16_t)((g_t32[0][0] * EEEE[0] + g_t32[0][1] * EEEE[1] + add) >> shift);
        dst[16 * line] = (int16_t)((g_t32[16][0] * EEEE[0] + g_t32[16][1] * EEEE[1] + add) >> shift);
        dst[8 * line] = (int16_t)((g_t32[8][0] * EEEO[0] + g_t32[8][1] * EEEO[1] + add) >> shift);
        dst[24 * line] = (int16_t)((g_t32[24][0] * EEEO[0] + g_t32[24][1] * EEEO[1] + add) >> shift);
        for (k = 4; k < 32; k += 8)
        {
            dst[k * line] = (int16_t)((g_t32[k][0] * EEO[0] + g_t32[k][1] * EEO[1] + g_t32[k][2] * EEO[2] +
                                       g_t32[k][3] * EEO[3] + add) >> shift);
        }

        for (k = 2; k < 32; k += 4)
        {
            dst[k * line] = (int16_t)((g_t32[k][0] * EO[0] + g_t32[k][1] * EO[1] + g_t32[k][2] * EO[2] +
                                       g_t32[k][3] * EO[3] + g_t32[k][4] * EO[4] + g_t32[k][5] * EO[5] +
                                       g_t32[k][6] * EO[6] + g_t32[k][7] * EO[7] + add) >> shift);
        }

        for (k = 1; k < 32; k += 2)
        {
            dst[k * line] = (int16_t)((g_t32[k][0] * O[0] + g_t32[k][1] * O[1] + g_t32[k][2] * O[2] + g_t32[k][3] * O[3] +
                                       g_t32[k][4] * O[4] + g_t32[k][5] * O[5] + g_t32[k][6] * O[6] + g_t32[k][7] * O[7] +
                                       g_t32[k][8] * O[8] + g_t32[k][9] * O[9] + g_t32[k][10] * O[10] + g_t32[k][11] *
                                       O[11] + g_t32[k][12] * O[12] + g_t32[k][13] * O[13] + g_t32[k][14] * O[14] +
                                       g_t32[k][15] * O[15] + add) >> shift);
        }

        src += 32;
        dst++;
    }
}

// ---------------------------------------------------------------------------
// full DCTs — verbatim ports of ff_vca_dct{4,8,16,32}_c
// TEMP NOTE: upstream's local `coef` arrays are caller-provided `tmp` pointers
// (global scratch per block). Values are identical; this keeps per-thread stack
// ~zero so the driver won't reserve hundreds of MB of local heap per SM.
// tmp capacity: 2*N for dctN.
// ---------------------------------------------------------------------------
static __device__ __forceinline__ void d_dct4_c(const int16_t* block, int16_t* dst, int16_t* tmp, int bit_depth)
{
    const int shift_1st = 1 + bit_depth - 8;
    const int shift_2nd = 8;
    int16_t* coef = tmp;
    d_partial_butterfly4(block, coef, shift_1st, 4);
    d_partial_butterfly4(coef, dst, shift_2nd, 4);
}

static __device__ __forceinline__ void d_dct8_c(const int16_t* block, int16_t* dst, int16_t* tmp, int bit_depth)
{
    const int shift_1st = 2 + bit_depth - 8;
    const int shift_2nd = 9;
    int16_t* coef = tmp;
    d_partial_butterfly8(block, coef, shift_1st, 8);
    d_partial_butterfly8(coef, dst, shift_2nd, 8);
}

static __device__ __forceinline__ void d_dct16_c(const int16_t* block, int16_t* dst, int16_t* tmp, int bit_depth)
{
    const int shift_1st = 3 + bit_depth - 8;
    const int shift_2nd = 10;
    int16_t* coef = tmp;
    d_partial_butterfly16(block, coef, shift_1st, 16);
    d_partial_butterfly16(coef, dst, shift_2nd, 16);
}

static __device__ __forceinline__ void d_dct32_c(const int16_t* block, int16_t* dst, int16_t* tmp, int bit_depth)
{
    const int shift_1st = 4 + bit_depth - 8;
    const int shift_2nd = 11;
    int16_t* coef = tmp;
    d_partial_butterfly32(block, coef, shift_1st, 32);
    d_partial_butterfly32(coef, dst, shift_2nd, 32);
}

// ---------------------------------------------------------------------------
// lowpass — verbatim ports of ff_vca_lowpass_dct{8,16,32}_c (src stride = B)
// ---------------------------------------------------------------------------
static __device__ __forceinline__ void d_lowpass_dct8_c(const int16_t* src, int16_t* dst, int16_t* tmp, int bit_depth)
{
    int16_t* avg_block = tmp;          // 4*4
    int16_t* coef = tmp + 4 * 4;       // 4*4  (tmp capacity: B*B)

    int16_t totalSum = 0;   // NOTE: int16 (wraps) — matches upstream lowpass8
    int16_t sum = 0;
    for (int i = 0; i < 4; i++)
        for (int j = 0; j < 4; j++)
        {
            sum = src[2*i*8 + 2*j] + src[2*i*8 + 2*j + 1]
                    + src[(2*i+1)*8 + 2*j] + src[(2*i+1)*8 + 2*j + 1];
            avg_block[i*4 + j] = sum >> 2;
            totalSum += sum;
        }

    d_dct4_c(avg_block, coef, coef + 16, bit_depth);   // dct4 writes coef, tmp=coef+16 (fits B*B capacity)

    for (int i = 0; i < 64; i++) dst[i] = 0;
    for (int i = 0; i < 4; i++)
        for (int j = 0; j < 4; j++)
            dst[i * 8 + j] = coef[i * 4 + j];

    dst[0] = (int16_t)(totalSum << 1);
}

static __device__ __forceinline__ void d_lowpass_dct16_c(const int16_t* src, int16_t* dst, int16_t* tmp, int bit_depth)
{
    int16_t* avg_block = tmp;          // 8*8
    int16_t* coef = tmp + 8 * 8;       // 8*8  (dct8 temp uses tmp[128..255])

    int32_t totalSum = 0;
    int16_t sum = 0;
    for (int i = 0; i < 8; i++)
        for (int j = 0; j < 8; j++)
        {
            sum = src[2*i*16 + 2*j] + src[2*i*16 + 2*j + 1]
                    + src[(2*i+1)*16 + 2*j] + src[(2*i+1)*16 + 2*j + 1];
            avg_block[i*8 + j] = sum >> 2;
            totalSum += sum;
        }

    d_dct8_c(avg_block, coef, coef + 64, bit_depth);

    for (int i = 0; i < 256; i++) dst[i] = 0;
    for (int i = 0; i < 8; i++)
        for (int j = 0; j < 8; j++)
            dst[i * 16 + j] = coef[i * 8 + j];

    dst[0] = (int16_t)(totalSum >> 1);
}

static __device__ __forceinline__ void d_lowpass_dct32_c(const int16_t* src, int16_t* dst, int16_t* tmp, int bit_depth)
{
    int16_t* avg_block = tmp;          // 16*16
    int16_t* coef = tmp + 16 * 16;     // 16*16  (dct16 temp uses tmp[512..1023])

    int32_t totalSum = 0;
    int16_t sum = 0;
    for (int i = 0; i < 16; i++)
        for (int j = 0; j < 16; j++)
        {
            sum = src[2*i*32 + 2*j] + src[2*i*32 + 2*j + 1]
                    + src[(2*i+1)*32 + 2*j] + src[(2*i+1)*32 + 2*j + 1];
            avg_block[i*16 + j] = sum >> 2;
            totalSum += sum;
        }

    d_dct16_c(avg_block, coef, coef + 256, bit_depth);

    for (int i = 0; i < 1024; i++) dst[i] = 0;
    for (int i = 0; i < 16; i++)
        for (int j = 0; j < 16; j++)
            dst[i * 32 + j] = coef[i * 16 + j];

    dst[0] = (int16_t)(totalSum >> 3);
}

// ---------------------------------------------------------------------------
// block-plane helpers
// ---------------------------------------------------------------------------
// Specializations (not `if constexpr`) for pre-C++17 nvcc compat.
template <int B> struct WeightsSel;
template <> struct WeightsSel<8>  { static __device__ __forceinline__ const uint16_t* get() { return (const uint16_t*)weights_dct8; } };
template <> struct WeightsSel<16> { static __device__ __forceinline__ const uint16_t* get() { return (const uint16_t*)weights_dct16; } };
template <> struct WeightsSel<32> { static __device__ __forceinline__ const uint16_t* get() { return (const uint16_t*)weights_dct32; } };

template <int B>
static __device__ __forceinline__ const uint16_t* weights_for() { return WeightsSel<B>::get(); }

template <int B, bool LP>
static __device__ __forceinline__ uint32_t d_calc_weighted_coeff(const int16_t* coeff_buffer)
{
    const uint16_t* weights_matrix = weights_for<B>();
    uint32_t weighted_sum = 0;
    for (unsigned i = 0; i < B * B; i++)
    {
        uint32_t weighted_coeff = (uint32_t)((weights_matrix[i] * safe_abs_i16(coeff_buffer[i])) >> 8);
        weighted_sum += weighted_coeff;
    }
    if (LP && B >= 16)   // constant condition: folded at compile time
        weighted_sum *= 2;
    return weighted_sum;
}

// mirrors copy_vals_wo_padding / copy_vals_w_padding (vca_dct.c:528..599)
// Addressing: stride is in PIXELS (caller passes linesize/pxl_depth); a row
// is stride*PD bytes, and the block byte offset is (blockX+blockY*stride)*PD.
// (Upstream 10/12-bit had a half-row stride bug — BUG#3 — fixed on both the
// C and CUDA sides; the PD==1 8-bit path is byte-identical to before.)
template <int B, int PD>
static __device__ __forceinline__ void load_block(const uint8_t* p8,
                                                  int blockX, int blockY, int stride,
                                                  int16_t* buffer, int padding_r, int padding_b)
{
    const size_t base = ((size_t)blockX + (size_t)stride * blockY) * PD;

    if (padding_r == 0 && padding_b == 0)
    {
        for (int y = 0; y < B; y++)
        {
            const size_t row = base + (size_t)stride * PD * y;
            for (int x = 0; x < B; x++)
            {
                if (PD == 1)
                    buffer[y * B + x] = (int16_t)p8[row + x];
                else
                    buffer[y * B + x] = (int16_t)(uint16_t)(p8[row + 2 * x] | ((uint16_t)p8[row + 2 * x + 1] << 8));
            }
        }
        return;
    }

    int y = 0;
    int last_line_start = 0;
    for (; y < B - padding_b; y++)
    {
        last_line_start = y * B;
        const size_t row = base + (size_t)stride * PD * y;
        const int nr_vals_copy = B - padding_r;
        int x = 0;
        if (PD == 1)
        {
            for (; x < nr_vals_copy; x++)
                buffer[y * B + x] = (int16_t)(p8[row + x]);
            /* Replicate the LAST REAL pixel (x-1). Upstream 8-bit C reads
             * p8[row+x] — the first out-of-range byte — which depends on
             * frame padding; the CPU path is patched the same way. The
             * 16-bit branch below already uses nr_vals_copy - 1. */
            const int16_t last = (int16_t)(p8[row + x - 1]);
            for (; x < B; x++)
                buffer[y * B + x] = last;
        }
        else
        {
            for (; x < nr_vals_copy; x++)
                buffer[y * B + x] = (int16_t)(uint16_t)(p8[row + 2 * x] | ((uint16_t)p8[row + 2 * x + 1] << 8));
            const int16_t last = (int16_t)(uint16_t)(p8[row + 2 * (nr_vals_copy - 1)] |
                                                     ((uint16_t)p8[row + 2 * (nr_vals_copy - 1) + 1] << 8));
            for (; x < B; x++)
                buffer[y * B + x] = last;
        }
    }
    for (; y < B; y++)
        for (int x = 0; x < B; x++)
            buffer[y * B + x] = buffer[last_line_start + x];
}

// Explicit specializations instead of `if constexpr`: ffmpeg's COMPILE_NVCC
// passes no -std flag, and the 17-only form warns under plain nvcc.
template <int B, bool LP> struct DctSel { static __device__ void run(const int16_t*, int16_t*, int16_t*, int); };

template <> struct DctSel<8,  false> { static __device__ __forceinline__ void run(const int16_t* b, int16_t* d, int16_t* t, int bd) { d_dct8_c(b, d, t, bd); } };
template <> struct DctSel<16, false> { static __device__ __forceinline__ void run(const int16_t* b, int16_t* d, int16_t* t, int bd) { d_dct16_c(b, d, t, bd); } };
template <> struct DctSel<32, false> { static __device__ __forceinline__ void run(const int16_t* b, int16_t* d, int16_t* t, int bd) { d_dct32_c(b, d, t, bd); } };
template <> struct DctSel<8,  true>  { static __device__ __forceinline__ void run(const int16_t* b, int16_t* d, int16_t* t, int bd) { d_lowpass_dct8_c(b, d, t, bd); } };
template <> struct DctSel<16, true>  { static __device__ __forceinline__ void run(const int16_t* b, int16_t* d, int16_t* t, int bd) { d_lowpass_dct16_c(b, d, t, bd); } };
template <> struct DctSel<32, true>  { static __device__ __forceinline__ void run(const int16_t* b, int16_t* d, int16_t* t, int bd) { d_lowpass_dct32_c(b, d, t, bd); } };

template <int B, bool LP>
static __device__ __forceinline__ void d_perform_dct(const int16_t* block, int16_t* dst, int16_t* tmp, int bit_depth)
{
    DctSel<B, LP>::run(block, dst, tmp, bit_depth);
}

// One thread per analysis block of one plane.
// All per-block working sets live in GLOBAL scratch (s_blk, s_tmp: n_blocks*B*B
// int16 each); coef_dbg receives the per-block DCT coefficients. Values are
// bit-identical to upstream C; no per-thread arrays => negligible local heap.
template <int B, int LP, int PD>
static __device__ __forceinline__ void
analyze_plane_impl(const uint8_t* p8,
                   int w_src, int h_src, int stride, unsigned bit_depth,
                   int n_blocks, int w_blocks,
                   uint32_t* energy, uint32_t* bright, int16_t* coef_dbg,
                   int16_t* s_blk, int16_t* s_tmp)
{
    int bid = blockIdx.x * blockDim.x + threadIdx.x;
    if (bid >= n_blocks)
        return;
    int bx = bid % w_blocks;
    int by = bid / w_blocks;
    int blockX = bx * B;
    int blockY = by * B;
    int padding_b = (blockY + B > h_src) ? (blockY + B - h_src) : 0;
    int padding_r = (blockX + B > w_src) ? (blockX + B - w_src) : 0;

    int16_t* blk = s_blk + (size_t)bid * B * B;
    int16_t* out = coef_dbg + (size_t)bid * B * B;
    int16_t* tmp = s_tmp + (size_t)bid * B * B;
    load_block<B, PD>(p8, blockX, blockY, stride, blk, padding_r, padding_b);

    d_perform_dct<B, LP == 1>(blk, out, tmp, (int)bit_depth);

    energy[bid] = d_calc_weighted_coeff<B, LP == 1>(out);
    // Upstream: (uint32_t)sqrt((double)out[0]). Negative DC (possible with
    // arbitrary 16-bit input) -> sqrt NaN -> x86 cvttsd2si = INT64_MIN -> (uint32)0.
    // f64->s64->u32 reproduces that on CUDA too (cvt.rzi.s64.f64 NaN -> INT64_MIN).
    bright[bid] = (uint32_t)(long long)sqrt((double)out[0]);
}

template <int B, int LP, int PD>
__global__ void
analyze_plane_kernel(const uint8_t* p8,
                     int w_src, int h_src, int stride, unsigned bit_depth,
                     int n_blocks, int w_blocks,
                     uint32_t* energy, uint32_t* bright, int16_t* coef_dbg,
                     int16_t* s_blk, int16_t* s_tmp)
{
    analyze_plane_impl<B, LP, PD>(p8, w_src, h_src, stride, bit_depth,
                                  n_blocks, w_blocks, energy, bright, coef_dbg,
                                  s_blk, s_tmp);
}

#endif // VCA_KERNEL_CUH
