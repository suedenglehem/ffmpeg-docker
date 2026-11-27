/*
 * Calculate frame scores using Video Complexity Analyzer (VCA) on CUDA.
 *
 * Bit-exact companion of the CPU "vca" filter: the CSV written through the
 * file option (or the log) is byte-identical for the same input frames, given
 * the same blocksize/lowpass/brightness/chroma/n options. The per-block DCT,
 * lowpass, energy and brightness arithmetic is a verbatim device port of
 * vca_dct.c (validated block-by-block against the C reference); the frame
 * reduction reproduces the CPU filter's slice-partitioned accumulation order.
 *
 * Requires CUDA hardware frames (insert hwupload_cuda before this filter).
 * Accepted options are identical to "vca"; "simd" is ignored (always CUDA)
 * and "yuview" is not supported.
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

#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#include "libavutil/avassert.h"
#include "libavutil/common.h"
#include "libavutil/cuda_check.h"
#include "libavutil/hwcontext.h"
#include "libavutil/hwcontext_cuda.h"
#include "libavutil/hwcontext_cuda_internal.h"
#include "libavutil/imgutils.h"
#include "libavutil/mem.h"
#include "libavutil/opt.h"
#include "libavutil/pixdesc.h"

#include "libavformat/avio.h"

#include "avfilter.h"
#include "filters.h"
#include "video.h"
#include "cuda/load_helper.h"

#define CHECK_CU(x) FF_CUDA_CHECK_DL(ctx, s->hwctx->internal->cuda_dl, x)

extern const unsigned char ff_vf_vca_cuda_ptx_data[];
extern const unsigned int  ff_vf_vca_cuda_ptx_len;

/* Same normalization constants as vf_vca.c. */
static const double E_norm_factor = 90;
static const double h_norm_factor = 18;

typedef struct PlaneInfo {
    int pxl_depth;
    int bit_depth;

    int w_pxls_src;
    int h_pxls_src;

    int n_blocks;

    int w_blocks;
    int h_blocks;

    int w_pxls;
    int h_pxls;

    /* device */
    CUdeviceptr energy;       /* uint32[n_blocks]  */
    CUdeviceptr energy_prev;  /* uint32[n_blocks]  */
    CUdeviceptr bright;       /* uint32[n_blocks]  */
    CUdeviceptr s_blk;        /* int16 [n_blocks * B * B] */
    CUdeviceptr s_tmp;        /* int16 [n_blocks * B * B] */
    CUdeviceptr s_coef;       /* int16 [n_blocks * B * B] */
    CUdeviceptr tot;          /* uint32[2] = {E_tot, L_tot} */
    CUdeviceptr h_part;       /* double[h_blocks] (per-slice h partials) */

    /* host scratch */
    double *h_part_h;         /* double[h_blocks] */
    uint32_t tot_h[2];
} PlaneInfo;

typedef struct VCACudaContext {
    const AVClass *class;
    AVIOContext *avio_context;
    void (*print)(AVFilterContext *ctx, int lvl, const char *msg, ...);

    /* options (identical names/defaults to the CPU vca filter) */
    unsigned blocksize;
    int n_frames;
    int enable_lowpass;
    int enable_simd;
    int enable_brightness;
    int enable_chroma;
    char *file_str;
    int yuview;

    int n_frames_processed;
    int planes;
    PlaneInfo *plane[3];

    AVCUDADeviceContext *hwctx;
    CUmodule cu_module;
    CUfunction fn_analyze[3][2][2];  /* [blocksize idx][lowpass][pxl_depth-1] */
    CUfunction fn_reduce;
    int module_loaded;
    int configured;
} VCACudaContext;

#define OFFSET(x) offsetof(VCACudaContext, x)
#define FLAGS AV_OPT_FLAG_FILTERING_PARAM|AV_OPT_FLAG_VIDEO_PARAM

static const AVOption vca_cuda_options[] = {
    // Analysis config
    { "blocksize", "Set size of block", OFFSET(blocksize), AV_OPT_TYPE_INT, {.i64=32}, 8, 32, FLAGS },
    { "n", "Set the frames batch size, -1 to process all", OFFSET(n_frames), AV_OPT_TYPE_INT, {.i64=-1}, -1, INT_MAX, FLAGS },
    // Performance
    { "lowpass", "Enable low-pass DCT", OFFSET(enable_lowpass), AV_OPT_TYPE_BOOL, { .i64=1 }, 0, 1, FLAGS },
    { "simd", "Enable hardware acceralation with SIMD (ignored on CUDA)", OFFSET(enable_simd), AV_OPT_TYPE_BOOL, { .i64=1 }, 0, 1, FLAGS },
    { "brightness", "Enable brightness infomation", OFFSET(enable_brightness), AV_OPT_TYPE_BOOL, { .i64=0 }, 0, 1, FLAGS },
    { "chroma", "Enable analysis of chroma channels", OFFSET(enable_chroma), AV_OPT_TYPE_BOOL, { .i64=0 }, 0, 1, FLAGS },
    // Output
    { "file", "Set file where to print analysis information", OFFSET(file_str), AV_OPT_TYPE_STRING, {.str=NULL}, 0, 0, FLAGS },
    { "yuview", "Produce a detailed blockwise output for YUView", OFFSET(yuview), AV_OPT_TYPE_BOOL, { .i64=0 }, 0, 1, FLAGS },
    { NULL }
};

AVFILTER_DEFINE_CLASS(vca_cuda);

static const enum AVPixelFormat pix_fmts[] = { AV_PIX_FMT_CUDA, AV_PIX_FMT_NONE };

static void print_log(AVFilterContext *ctx, int lvl, const char *msg, ...)
{
    va_list argument_list;

    va_start(argument_list, msg);
    if (msg)
        av_vlog(ctx, lvl, msg, argument_list);
    va_end(argument_list);
}

static void print_file(AVFilterContext *ctx, int lvl, const char *msg, ...)
{
    VCACudaContext *v = ctx->priv;
    va_list argument_list;

    va_start(argument_list, msg);
    if (msg) {
        char buf[128];
        int ret = vsnprintf(buf, sizeof(buf), msg, argument_list);
        avio_write(v->avio_context, buf, ret);
    }
    va_end(argument_list);
}

static const char *const analyze_names[3][2][2] = {
    { { "vca_analyze_b8_lp0_pd1",  "vca_analyze_b8_lp0_pd2"  },
      { "vca_analyze_b8_lp1_pd1",  "vca_analyze_b8_lp1_pd2"  } },
    { { "vca_analyze_b16_lp0_pd1", "vca_analyze_b16_lp0_pd2" },
      { "vca_analyze_b16_lp1_pd1", "vca_analyze_b16_lp1_pd2" } },
    { { "vca_analyze_b32_lp0_pd1", "vca_analyze_b32_lp0_pd2" },
      { "vca_analyze_b32_lp1_pd1", "vca_analyze_b32_lp1_pd2" } },
};

static int bs_idx(unsigned blocksize)
{
    return blocksize == 8 ? 0 : (blocksize == 16 ? 1 : 2);
}

/*
 * Module load, per-plane geometry and device allocations. Deferred to the
 * first frame because the CUDA device/frames context is only known there
 * (config_input sees AV_PIX_FMT_CUDA without sw_format).
 */
static int vca_cuda_configure(AVFilterContext *ctx, AVFrame *in)
{
    VCACudaContext *s = ctx->priv;
    const CudaFunctions *cu;
    AVHWFramesContext *frames_ctx = (AVHWFramesContext *)in->hw_frames_ctx->data;
    const AVPixFmtDescriptor *desc = av_pix_fmt_desc_get(frames_ctx->sw_format);
    CUcontext dummy;
    int max_pixsteps[4];
    int ret = 0, i, bi, lp, pd;

    switch (frames_ctx->sw_format) {
    case AV_PIX_FMT_YUV420P:   case AV_PIX_FMT_YUV422P:   case AV_PIX_FMT_YUV444P:
    case AV_PIX_FMT_YUV440P:   case AV_PIX_FMT_YUV411P:   case AV_PIX_FMT_YUV410P:
    case AV_PIX_FMT_YUVJ411P:  case AV_PIX_FMT_YUVJ420P:  case AV_PIX_FMT_YUVJ422P:
    case AV_PIX_FMT_YUVJ440P:  case AV_PIX_FMT_YUVJ444P:
    case AV_PIX_FMT_YUV420P10LE: case AV_PIX_FMT_YUV422P10LE: case AV_PIX_FMT_YUV444P10LE:
    case AV_PIX_FMT_YUV420P12LE: case AV_PIX_FMT_YUV422P12LE: case AV_PIX_FMT_YUV444P12LE:
        break;
    default:
        av_log(ctx, AV_LOG_ERROR,
               "vca_cuda: unsupported CUDA frame sw_format '%s' (needs planar "
               "yuv420/422/444 or p10/p12 variants)\n",
               av_get_pix_fmt_name(frames_ctx->sw_format));
        return AVERROR(ENOSYS);
    }

    s->hwctx = frames_ctx->device_ctx->hwctx;
    cu = s->hwctx->internal->cuda_dl;

    CHECK_CU(cu->cuCtxPushCurrent(s->hwctx->cuda_ctx));

    ret = ff_cuda_load_module(ctx, s->hwctx, &s->cu_module,
                              ff_vf_vca_cuda_ptx_data, ff_vf_vca_cuda_ptx_len);
    for (bi = 0; bi < 3 && ret >= 0; bi++)
        for (lp = 0; lp < 2 && ret >= 0; lp++)
            for (pd = 0; pd < 2 && ret >= 0; pd++)
                ret = CHECK_CU(cu->cuModuleGetFunction(&s->fn_analyze[bi][lp][pd],
                                                       s->cu_module,
                                                       analyze_names[bi][lp][pd]));
    if (ret >= 0)
        ret = CHECK_CU(cu->cuModuleGetFunction(&s->fn_reduce, s->cu_module,
                                               "vca_reduce"));
    if (ret >= 0)
        s->module_loaded = 1;  /* cu_module valid: safe to unload from here on */

    /* Geometry: upstream vf_vca.c config_input, but the pixel descriptor
     * comes from the frames' sw_format (AV_PIX_FMT_CUDA carries none). */
    if (ret >= 0) {
        s->plane[0]->w_pxls_src = frames_ctx->width;
        s->plane[0]->h_pxls_src = frames_ctx->height;
        if (s->enable_chroma) {
            s->plane[1]->w_pxls_src = AV_CEIL_RSHIFT(frames_ctx->width,  desc->log2_chroma_w);
            s->plane[1]->h_pxls_src = AV_CEIL_RSHIFT(frames_ctx->height, desc->log2_chroma_h);
            s->plane[2]->w_pxls_src = AV_CEIL_RSHIFT(frames_ctx->width,  desc->log2_chroma_w);
            s->plane[2]->h_pxls_src = AV_CEIL_RSHIFT(frames_ctx->height, desc->log2_chroma_h);
        }
        for (i = 0; i < s->planes; i++) {
            PlaneInfo *p = s->plane[i];
            p->bit_depth = desc->comp[i].depth;
            av_image_fill_max_pixsteps(max_pixsteps, NULL, desc);
            p->pxl_depth = max_pixsteps[i];

            p->w_blocks = (p->w_pxls_src + s->blocksize - 1) / s->blocksize;
            p->h_blocks = (p->h_pxls_src + s->blocksize - 1) / s->blocksize;
            p->n_blocks = p->w_blocks * p->h_blocks;
            p->w_pxls = p->w_blocks * s->blocksize;
            p->h_pxls = p->h_blocks * s->blocksize;

            if (p->bit_depth != 8 && p->bit_depth != 10 && p->bit_depth != 12) {
                av_log(ctx, AV_LOG_ERROR, "vca_cuda: unsupported bit depth %d\n", p->bit_depth);
                ret = AVERROR(AVERROR_INVALIDDATA);
                break;
            }
            if (!p->h_part_h)
                p->h_part_h = av_malloc_array(p->h_blocks, sizeof(double));
            if (!p->h_part_h) {
                ret = AVERROR(ENOMEM);
                break;
            }

#define MEMALLOC(PP, BYTES) do { if (ret >= 0) ret = CHECK_CU(cu->cuMemAlloc(&(PP), (BYTES))); } while (0)
            MEMALLOC(p->energy,      (size_t)p->n_blocks * sizeof(uint32_t));
            MEMALLOC(p->energy_prev, (size_t)p->n_blocks * sizeof(uint32_t));
            MEMALLOC(p->bright,      (size_t)p->n_blocks * sizeof(uint32_t));
            MEMALLOC(p->s_blk,  (size_t)p->n_blocks * s->blocksize * s->blocksize * sizeof(int16_t));
            MEMALLOC(p->s_tmp,  (size_t)p->n_blocks * s->blocksize * s->blocksize * sizeof(int16_t));
            MEMALLOC(p->s_coef, (size_t)p->n_blocks * s->blocksize * s->blocksize * sizeof(int16_t));
            MEMALLOC(p->tot, 2 * sizeof(uint32_t));
            MEMALLOC(p->h_part, (size_t)p->h_blocks * sizeof(double));
#undef MEMALLOC
        }
    }

    cu->cuCtxPopCurrent(&dummy);
    if (ret < 0)
        return ret;

    /* CSV header: upstream config_input, else-branch (yuview rejected). */
    s->print(ctx, AV_LOG_INFO, "POC,E,h");
    if (s->enable_brightness)
        s->print(ctx, AV_LOG_INFO, ",L");
    if (s->enable_chroma)
        s->print(ctx, AV_LOG_INFO, ",EV,hV,EU,hE");
    if (s->enable_brightness && s->enable_chroma)
        s->print(ctx, AV_LOG_INFO, ",LV,LU");

    s->print(ctx, AV_LOG_INFO, "\n");

    av_log(ctx, AV_LOG_INFO, "threads: %d\n", ff_filter_get_nb_threads(ctx));

    s->configured = 1;
    return 0;
}

static int filter_frame(AVFilterLink *inlink, AVFrame *in)
{
    AVFilterContext *ctx = inlink->dst;
    VCACudaContext *s = ctx->priv;
    FilterLink *inl = ff_filter_link(inlink);
    const CudaFunctions *cu;
    CUcontext dummy;
    int planes = s->planes;
    int ret, i, j;
    int isnf = s->n_frames_processed > 0;
    int nb_threads = ff_filter_get_nb_threads(ctx);
    uint32_t E[3] = {0, 0, 0};
    uint32_t L[3] = {0, 0, 0};
    double h[3] = {0, 0, 0};

    if (s->n_frames_processed >= s->n_frames && s->n_frames != -1)
        return ff_filter_frame(inlink->dst->outputs[0], in);

    if (!s->configured) {
        ret = vca_cuda_configure(ctx, in);
        if (ret < 0)
            return ret;
    }
    cu = s->hwctx->internal->cuda_dl;

    for (i = 0; i < planes; i++) {
        int bd = s->plane[i]->bit_depth;
        if (bd != 8 && bd != 10 && bd != 12)
            return AVERROR(AVERROR_INVALIDDATA);
    }

    ret = CHECK_CU(cu->cuCtxPushCurrent(s->hwctx->cuda_ctx));
    if (ret < 0)
        return ret;

    for (i = 0; i < planes; i++) {
        PlaneInfo *p = s->plane[i];
        int nb_jobs = FFMIN(p->h_blocks, nb_threads);
        int w_src = p->w_pxls_src;
        int h_src = p->h_pxls_src;
        int stride = in->linesize[i] / p->pxl_depth;
        unsigned bit_depth = p->bit_depth;
        int n_blocks = p->n_blocks;
        int w_blocks = p->w_blocks;
        int compute_L = s->enable_brightness;
        void *plane_dev = in->data[i];
        CUdeviceptr energy = p->energy, bright = p->bright,
                    s_blk = p->s_blk, s_tmp = p->s_tmp, s_coef = p->s_coef;
        CUdeviceptr etot = p->tot, ltot = p->tot + sizeof(uint32_t);
        CUdeviceptr eprev = p->energy_prev, hpart = p->h_part;

        void *aargs[] = { &plane_dev, &w_src, &h_src, &stride, &bit_depth,
                          &n_blocks, &w_blocks,
                          &energy, &bright, &s_coef, &s_blk, &s_tmp };
        CUfunction f = s->fn_analyze[bs_idx(s->blocksize)]
                                   [s->enable_lowpass ? 1 : 0]
                                   [p->pxl_depth - 1];

        ret = CHECK_CU(cu->cuLaunchKernel(f, (n_blocks + 255) / 256, 1, 1,
                                          256, 1, 1, 0, s->hwctx->stream, aargs, NULL));
        if (ret < 0)
            goto fail;

        void *rargs[] = { &energy, &bright, &eprev, &isnf, &compute_L,
                          &p->h_blocks, &p->w_blocks, &p->n_blocks, &nb_jobs,
                          &etot, &ltot, &hpart };
        ret = CHECK_CU(cu->cuLaunchKernel(s->fn_reduce, nb_jobs, 1, 1,
                                          256, 1, 1, 0, s->hwctx->stream, rargs, NULL));
        if (ret < 0)
            goto fail;
    }

    /* Upstream copies energy -> energy_prev at the end of perform_vca; the
     * reduce kernel must still see the old prev, so enqueue this after it. */
    for (i = 0; i < planes; i++) {
        ret = CHECK_CU(cu->cuMemcpyDtoDAsync(s->plane[i]->energy_prev,
                                             s->plane[i]->energy,
                                             s->plane[i]->n_blocks * sizeof(uint32_t),
                                             s->hwctx->stream));
        if (ret < 0)
            goto fail;
    }

    for (i = 0; i < planes; i++) {
        PlaneInfo *p = s->plane[i];
        int nb_jobs = FFMIN(p->h_blocks, nb_threads);
        ret = CHECK_CU(cu->cuMemcpyDtoHAsync(p->tot_h, p->tot, 2 * sizeof(uint32_t),
                                             s->hwctx->stream));
        if (ret < 0)
            goto fail;
        ret = CHECK_CU(cu->cuMemcpyDtoHAsync(p->h_part_h, p->h_part,
                                             sizeof(double) * nb_jobs, s->hwctx->stream));
        if (ret < 0)
            goto fail;
    }
    ret = CHECK_CU(cu->cuStreamSynchronize(s->hwctx->stream));
    if (ret < 0)
        goto fail;
    CHECK_CU(cu->cuCtxPopCurrent(&dummy));

    /* Same accumulation and normalization statements as vf_vca.c. */
    for (i = 0; i < planes; i++) {
        PlaneInfo *p = s->plane[i];
        int nb_jobs = FFMIN(p->h_blocks, nb_threads);
        double hh = 0.0;

        E[i] = p->tot_h[0];
        L[i] = p->tot_h[1];
        for (j = 0; j < nb_jobs; j++)
            hh += p->h_part_h[j];
        h[i] = hh;

        E[i] /= (p->n_blocks * E_norm_factor);
        L[i] /= (p->n_blocks);
        h[i] /= (p->n_blocks * h_norm_factor);
    }

    s->n_frames_processed++;

    // Dump info;
    s->print(ctx, AV_LOG_INFO,
        "%4"PRId64,
        inl->frame_count_out);
    s->print(ctx, AV_LOG_INFO,
            ",%d,%f",
            E[0], h[0]);
    if (s->enable_brightness)
            s->print(ctx, AV_LOG_INFO,",%d",L[0]);
    if (s->enable_chroma) {
        s->print(ctx, AV_LOG_INFO,
            ",%d,%f",
            E[1], h[1]);
        s->print(ctx, AV_LOG_INFO,
            ",%d,%f",
            E[2], h[2]);
        if (s->enable_brightness)
            s->print(ctx, AV_LOG_INFO,",%d,%d",L[1],L[2]);
    }

    s->print(ctx, AV_LOG_INFO, "\n");
    return ff_filter_frame(inlink->dst->outputs[0], in);

fail:
    cu->cuCtxPopCurrent(&dummy);
    return ret;
}

static int config_input(AVFilterLink *inlink)
{
    if (inlink->format != AV_PIX_FMT_CUDA) {
        av_log(inlink->dst, AV_LOG_ERROR,
               "vca_cuda requires CUDA hardware frames; insert hwupload_cuda "
               "before this filter (the CPU filter is called 'vca')\n");
        return AVERROR(ENOSYS);
    }
    return 0;
}

static av_cold int init(AVFilterContext *ctx)
{
    VCACudaContext *v = ctx->priv;
    int ret, planes = v->enable_chroma ? 3 : 1;

    if (v->yuview) {
        av_log(ctx, AV_LOG_ERROR,
               "vca_cuda: yuview output is not supported; use the CPU 'vca' "
               "filter for YUView logs\n");
        return AVERROR(ENOSYS);
    }

    switch (v->blocksize) {
        case 8: case 16: case 32: break;
        default:
            av_log(ctx, AV_LOG_ERROR, "Unallowed blocksize: %d\n", v->blocksize);
            return AVERROR(AVERROR_INVALIDDATA);
    }

    v->planes = planes;
    for (int i = 0; i < planes; i++) {
        v->plane[i] = av_mallocz(sizeof(*v->plane[i]));
        if (!v->plane[i])
            return AVERROR(ENOMEM);
    }

    v->n_frames_processed = 0;

    if (v->file_str) {
        v->print = print_file;
    } else {
        v->print = print_log;
    }

    if (v->enable_simd)
        av_log(ctx, AV_LOG_VERBOSE,
               "vca_cuda: the simd option is ignored (analysis always runs on "
               "the GPU; the results match the CPU filter bit-exactly)\n");

    v->avio_context = NULL;
    if (v->file_str) {
        ret = avio_open(&v->avio_context, v->file_str, AVIO_FLAG_WRITE);

        if (ret < 0) {
            av_log(ctx, AV_LOG_ERROR, "Could not open %s: %s\n",
                   v->file_str, av_err2str(ret));
            return ret;
        }
    }
    return 0;
}

static av_cold void uninit(AVFilterContext *ctx)
{
    VCACudaContext *s = ctx->priv;

    if (s->configured) {
        const CudaFunctions *cu = s->hwctx->internal->cuda_dl;
        CUcontext dummy;
        int i;

        if (CHECK_CU(cu->cuCtxPushCurrent(s->hwctx->cuda_ctx)) >= 0) {
            for (i = 0; i < s->planes; i++) {
                PlaneInfo *p = s->plane[i];
                cu->cuMemFree(p->energy);
                cu->cuMemFree(p->energy_prev);
                cu->cuMemFree(p->bright);
                cu->cuMemFree(p->s_blk);
                cu->cuMemFree(p->s_tmp);
                cu->cuMemFree(p->s_coef);
                cu->cuMemFree(p->tot);
                cu->cuMemFree(p->h_part);
                av_freep(&p->h_part_h);
            }
            if (s->module_loaded)
                cu->cuModuleUnload(s->cu_module);
            cu->cuCtxPopCurrent(&dummy);
        }
    }

    for (int i = 0; i < s->planes; i++)
        av_freep(&s->plane[i]);

    if (s->avio_context)
        avio_closep(&s->avio_context);
}

static const AVFilterPad avfilter_vf_vca_cuda_inputs[] = {
    {
        .name             = "default",
        .type             = AVMEDIA_TYPE_VIDEO,
        .filter_frame     = filter_frame,
        .config_props     = config_input,
    },
};

const FFFilter ff_vf_vca_cuda = {
    .p.name        = "vca_cuda",
    .p.description = NULL_IF_CONFIG_SMALL("Perform VCA analysis on CUDA (bit-exact with vca)."),
    .p.priv_class  = &vca_cuda_class,
    .priv_size     = sizeof(VCACudaContext),
    .init          = init,
    .uninit        = uninit,
    FILTER_PIXFMTS_ARRAY(pix_fmts),
    FILTER_INPUTS(avfilter_vf_vca_cuda_inputs),
    FILTER_OUTPUTS(ff_video_default_filterpad),
};
