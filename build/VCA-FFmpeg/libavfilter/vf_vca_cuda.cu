/*
 * CUDA analysis kernels for the vca_cuda filter.
 *
 * Part of the VCA-FFmpeg CUDA plugin. The DCT/lowpass/energy arithmetic is
 * bit-identical to the CPU vca filter (see vca_cuda/SPEC.md and the standalone
 * fuzz harness in the plugin tree); this file only exposes fixed C-linkage
 * entry points for the host filter and the frame-level reduction kernels.
 *
 * This file is part of FFmpeg.
 *
 * FFmpeg is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * FFmpeg is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with FFmpeg; if not, write to the Free Software
 * Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA
 */

#include "vf_vca_cuda_kernel.cuh"

/*
 * analyze_plane_kernel<B, LP, PD> instantiated with fixed mangled-free names.
 * The host filter looks them up with cuModuleGetFunction() using
 * "vca_analyze_b<B>_lp<LP>_pd<PD>".
 * One thread per analysis block; launched with blockDim 256.
 */
#define ANALYZE_WRAPPER(B, LP, PD)                                            \
extern "C" __global__ void vca_analyze_b##B##_lp##LP##_pd##PD(                \
    const uint8_t* p8, int w_src, int h_src, int stride, unsigned bit_depth,  \
    int n_blocks, int w_blocks,                                               \
    uint32_t* energy, uint32_t* bright, int16_t* coef_dbg,                    \
    int16_t* s_blk, int16_t* s_tmp)                                          \
{                                                                             \
    analyze_plane_impl<B, LP, PD>(p8, w_src, h_src, stride, bit_depth,        \
                                  n_blocks, w_blocks, energy, bright,         \
                                  coef_dbg, s_blk, s_tmp);                    \
}

ANALYZE_WRAPPER(8,  0, 1)  ANALYZE_WRAPPER(8,  1, 1)
ANALYZE_WRAPPER(16, 0, 1)  ANALYZE_WRAPPER(16, 1, 1)
ANALYZE_WRAPPER(32, 0, 1)  ANALYZE_WRAPPER(32, 1, 1)
ANALYZE_WRAPPER(8,  0, 2)  ANALYZE_WRAPPER(8,  1, 2)
ANALYZE_WRAPPER(16, 0, 2)  ANALYZE_WRAPPER(16, 1, 2)
ANALYZE_WRAPPER(32, 0, 2)  ANALYZE_WRAPPER(32, 1, 2)

static __device__ __forceinline__ int iabs(int v)
{
    return v < 0 ? -v : v;
}

/*
 * Frame-level reduction, reproducing the CPU filter's per-slice accumulation
 * order bit-exactly:
 *
 *   - block 0: E_tot = sum(energy[b]), L_tot = sum(bright[b]) over all blocks.
 *     The CPU sums uint32 partial sums across slice threads; unsigned 32-bit
 *     addition is associative and commutative modulo 2^32, so a tree reduction
 *     gives bit-identical totals.
 *   - block j (j < nb_jobs): h_part[j] = sum over the j-th horizontal slice of
 *     abs((int)energy[b] - (int)energy_prev[b]), accumulated in exactly the
 *     row-major order the CPU's calc_vca_*_slice() macro uses, with slice
 *     bounds (h_blocks*j/nb_jobs, h_blocks*(j+1)/nb_jobs) exactly like
 *     ff_filter_execute(). The host then adds the h_part[j] ascending, matching
 *     the CPU's h += partial_sums[j]->h loop.
 *
 * L_tot is only accumulated when compute_L (CPU: brightness option enabled).
 * Eprev is ignored when isnf == 0 (first frame; CPU uses the isnf0 macro).
 * Launch: gridDim = nb_jobs >= 1, blockDim = 256.
 */
extern "C" __global__ void vca_reduce(const uint32_t* energy,
                                      const uint32_t* bright,
                                      const uint32_t* energy_prev,
                                      int isnf, int compute_L,
                                      int h_blocks, int w_blocks, int n_blocks,
                                      int nb_jobs,
                                      uint32_t* E_tot, uint32_t* L_tot,
                                      double* h_part)
{
    __shared__ uint32_t sh[2][256];

    if (blockIdx.x == 0) {
        uint32_t se = 0, sl = 0;
        for (int i = threadIdx.x; i < n_blocks; i += blockDim.x) {
            se += energy[i];
            if (compute_L)
                sl += bright[i];
        }
        sh[0][threadIdx.x] = se;
        sh[1][threadIdx.x] = sl;
        __syncthreads();
        for (int off = blockDim.x / 2; off > 31; off >>= 1) {
            if (threadIdx.x < off) {
                sh[0][threadIdx.x] += sh[0][threadIdx.x + off];
                sh[1][threadIdx.x] += sh[1][threadIdx.x + off];
            }
            __syncthreads();
        }
        /* Warp pass over the 32 partial sums: register shuffle reduction.
         * A shared-memory fold here would need __syncwarp() between
         * iterations (cross-lane shared writes are not visible without it);
         * shuffles sidestep that entirely. */
        if (threadIdx.x < 32) {
            uint32_t v0 = sh[0][threadIdx.x];
            uint32_t v1 = sh[1][threadIdx.x];
            #pragma unroll
            for (int off = 16; off > 0; off >>= 1) {
                v0 += __shfl_down_sync(0xffffffffu, v0, off);
                v1 += __shfl_down_sync(0xffffffffu, v1, off);
            }
            if (threadIdx.x == 0) {
                *E_tot = v0;
                *L_tot = v1;
            }
        }
    }

    if (threadIdx.x != 0)
        return;
    if (blockIdx.x >= nb_jobs)
        return;

    if (!isnf) {
        h_part[blockIdx.x] = 0.0;
        return;
    }

    int br0 = (h_blocks * blockIdx.x)       / nb_jobs;
    int br1 = (h_blocks * (blockIdx.x + 1)) / nb_jobs;
    int block_i = br0 * w_blocks;
    double acc = 0.0;
    for (int row = br0; row < br1; row++) {
        for (int col = 0; col < w_blocks; col++) {
            acc += (double)iabs((int)energy[block_i] - (int)energy_prev[block_i]);
            block_i++;
        }
    }
    h_part[blockIdx.x] = acc;
}
