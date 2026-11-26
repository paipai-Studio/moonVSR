// moonVSR CUDA backend.
// Three kernels mirror the WebGPU pipeline: horizontal Lanczos3 -> vertical
// Lanczos3 -> edge-aware unsharp + temporal accumulation. Every kernel works
// on a region (VsrRegion) in full-frame coordinates; tile = whole frame is the
// degenerate region, so tiled and untiled runs share one code path and stay
// pixel-exact.
#include <cuda_runtime.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#define VSR_TAPS 7
#define VSR_MAX_HIST 6
#define VSR_MAX_BATCH 8

typedef struct VsrRegion {
  int x;      // output region origin (full-frame coords)
  int y;
  int w;      // output region size (= dispatch grid extent = local width)
  int h;
  int off_x;  // input buffer origin (full-frame coords)
  int off_y;
  int in_w;   // input buffer size
  int in_h;
} VsrRegion;

static uchar4 *g_src = nullptr;
static uchar4 *g_mid = nullptr;
static uchar4 *g_cur = nullptr;
static uchar4 *g_out = nullptr;
static int g_src_px = 0;
static int g_mid_px = 0;
static int g_cur_px = 0;
static int g_out_px = 0;
// FR-25 batched inference: dedicated device buffers so the per-frame path is
// untouched (single-frame capacity state stays independent).
static uchar4 *g_src_b = nullptr;
static uchar4 *g_mid_b = nullptr;
static uchar4 *g_cur_b = nullptr;
static uchar4 *g_out_b = nullptr;
static int g_src_b_px = 0;
static int g_mid_b_px = 0;
static int g_cur_b_px = 0;
static int g_out_b_px = 0;
// FR-25: pinned host staging so each batch takes exactly two PCIe transfers
// (one merged H2D, one merged D2H); per-frame upload/download is a plain
// host memcpy into/from the staging area.
static unsigned char *g_pin_src = nullptr;
static unsigned char *g_pin_dst = nullptr;
static size_t g_pin_src_bytes = 0;
static size_t g_pin_dst_bytes = 0;
static uchar4 *g_hist[VSR_MAX_HIST] = {nullptr};
static int g_hist_cap[VSR_MAX_HIST] = {0};
static int g_hist_count = 0;  // stored frames (max 6), newest at slot 0
static int g_hist_w = 0;
static int g_hist_h = 0;
static cudaStream_t g_stream = nullptr;
static char g_error[512] = {0};

static void set_error(const char *where) {
  cudaError_t e = cudaGetLastError();
  snprintf(g_error, sizeof(g_error), "%s: %s", where, cudaGetErrorString(e));
}

static int ensure_stream() {
  if (g_stream != nullptr) {
    return 0;
  }
  if (cudaStreamCreate(&g_stream) != cudaSuccess) {
    set_error("cudaStreamCreate");
    return -1;
  }
  return 0;
}

// Grows (never shrinks) a device buffer so repeated frames reuse allocations.
static int ensure_buf(uchar4 **buf, int *capacity, int pixels) {
  if (pixels <= *capacity) {
    return 0;
  }
  if (*buf != nullptr) {
    cudaFree(*buf);
    *buf = nullptr;
    *capacity = 0;
  }
  if (cudaMalloc((void **)buf, (size_t)pixels * sizeof(uchar4)) != cudaSuccess) {
    *buf = nullptr;
    set_error("cudaMalloc");
    return -1;
  }
  *capacity = pixels;
  return 0;
}

__device__ __forceinline__ float lanczos3(float d) {
  float a = fabsf(d);
  if (a >= 3.0f) {
    return 0.0f;
  }
  float px = 3.141592653589793f * d;
  float s = (a < 1e-6f) ? 1.0f : sinf(px) / px;
  float py = px / 3.0f;
  float s2 = (a < 1e-6f) ? 1.0f : sinf(py) / py;
  return s * s2;
}

__device__ __forceinline__ unsigned char quantize(float v) {
  float c = v + 0.5f;
  if (c <= 0.0f) {
    return 0;
  }
  if (c >= 255.0f) {
    return 255;
  }
  return (unsigned char)c;
}

__device__ __forceinline__ int clamp_i(int v, int lo, int hi) {
  return v < lo ? lo : (v > hi ? hi : v);
}

// Horizontal Lanczos3: full-frame source -> intermediate region
// columns [x, x+w) x source rows [y, y+h) (rows are independent, no halo).
__global__ void lanczos_h_kernel(const uchar4 *__restrict__ src,
                                 uchar4 *__restrict__ dst, int src_w,
                                 VsrRegion reg, float scale) {
  int lx = blockIdx.x * blockDim.x + threadIdx.x;
  int ly = blockIdx.y * blockDim.y + threadIdx.y;
  if (lx >= reg.w || ly >= reg.h) {
    return;
  }
  int x = reg.x + lx;
  int y = reg.y + ly;
  float cx = (x + 0.5f) / scale - 0.5f;
  int base = (int)floorf(cx);
  float acc_r = 0.0f, acc_g = 0.0f, acc_b = 0.0f, wsum = 0.0f;
#pragma unroll
  for (int i = 0; i < VSR_TAPS; ++i) {
    int tap = base - 3 + i;
    float w = lanczos3((float)tap - cx);
    int sx = clamp_i(tap, 0, src_w - 1);
    uchar4 c = src[y * src_w + sx];
    acc_r += (float)c.x * w;
    acc_g += (float)c.y * w;
    acc_b += (float)c.z * w;
    wsum += w;
  }
  if (fabsf(wsum) > 1e-6f) {
    acc_r /= wsum;
    acc_g /= wsum;
    acc_b /= wsum;
  }
  dst[ly * reg.w + lx] = make_uchar4(quantize(acc_r), quantize(acc_g), quantize(acc_b), 255);
}

// Vertical Lanczos3: intermediate rows [off_y, off_y+in_h) x columns
// [x, x+w) -> output region rows [y, y+h). Row taps clamp to the mid extent,
// which carries a +/-3 halo so sampling matches the full-frame path exactly.
__global__ void lanczos_v_kernel(const uchar4 *__restrict__ src,
                                 uchar4 *__restrict__ dst, VsrRegion reg,
                                 float scale) {
  int lx = blockIdx.x * blockDim.x + threadIdx.x;
  int ly = blockIdx.y * blockDim.y + threadIdx.y;
  if (lx >= reg.w || ly >= reg.h) {
    return;
  }
  int y = reg.y + ly;
  float cy = (y + 0.5f) / scale - 0.5f;
  int base = (int)floorf(cy);
  int lo = reg.off_y;
  int hi = reg.off_y + reg.in_h - 1;
  float acc_r = 0.0f, acc_g = 0.0f, acc_b = 0.0f, wsum = 0.0f;
#pragma unroll
  for (int i = 0; i < VSR_TAPS; ++i) {
    int tap = base - 3 + i;
    float w = lanczos3((float)tap - cy);
    int sy = clamp_i(tap, lo, hi) - lo;
    uchar4 c = src[sy * reg.w + lx];
    acc_r += (float)c.x * w;
    acc_g += (float)c.y * w;
    acc_b += (float)c.z * w;
    wsum += w;
  }
  if (fabsf(wsum) > 1e-6f) {
    acc_r /= wsum;
    acc_g /= wsum;
    acc_b /= wsum;
  }
  dst[ly * reg.w + lx] = make_uchar4(quantize(acc_r), quantize(acc_g), quantize(acc_b), 255);
}

__device__ __forceinline__ uchar4 fetch(const uchar4 *buf, int x, int y, int w, int h) {
  return buf[clamp_i(y, 0, h - 1) * w + clamp_i(x, 0, w - 1)];
}

__device__ __forceinline__ float3 as_float3(uchar4 c) {
  return make_float3((float)c.x, (float)c.y, (float)c.z);
}

// Bilinear upscale for the ROI complement (FR-14): untouched content is
// smoothly resampled so the transition to the Lanczos/sharpened ROI stays
// natural (no blocky seam). Region-based like every other pass; sampling
// stays in full-frame coordinates.
__global__ void bilinear_kernel(const uchar4 *__restrict__ src,
                                uchar4 *__restrict__ dst, int src_w, int src_h,
                                int frame_w, VsrRegion reg, float scale) {
  int lx = blockIdx.x * blockDim.x + threadIdx.x;
  int ly = blockIdx.y * blockDim.y + threadIdx.y;
  if (lx >= reg.w || ly >= reg.h) {
    return;
  }
  int x = reg.x + lx;
  int y = reg.y + ly;
  float cx = (x + 0.5f) / scale - 0.5f;
  float cy = (y + 0.5f) / scale - 0.5f;
  int x0 = (int)floorf(cx);
  int y0 = (int)floorf(cy);
  float fx = cx - (float)x0;
  float fy = cy - (float)y0;
  int x0c = clamp_i(x0, 0, src_w - 1);
  int x1c = clamp_i(x0 + 1, 0, src_w - 1);
  int y0c = clamp_i(y0, 0, src_h - 1);
  int y1c = clamp_i(y0 + 1, 0, src_h - 1);
  uchar4 p00 = src[y0c * src_w + x0c];
  uchar4 p10 = src[y0c * src_w + x1c];
  uchar4 p01 = src[y1c * src_w + x0c];
  uchar4 p11 = src[y1c * src_w + x1c];
  float w00 = (1.0f - fx) * (1.0f - fy);
  float w10 = fx * (1.0f - fy);
  float w01 = (1.0f - fx) * fy;
  float w11 = fx * fy;
  float3 v;
  v.x = (float)p00.x * w00 + (float)p10.x * w10 + (float)p01.x * w01 + (float)p11.x * w11;
  v.y = (float)p00.y * w00 + (float)p10.y * w10 + (float)p01.y * w01 + (float)p11.y * w11;
  v.z = (float)p00.z * w00 + (float)p10.z * w10 + (float)p01.z * w01 + (float)p11.z * w11;
  dst[y * frame_w + x] = make_uchar4(quantize(v.x), quantize(v.y), quantize(v.z), 255);
}

// Temporal window state passed by value (FR-11): slot 0 is the newest history
// frame, weights are milli-precision triangular (newest heaviest).
typedef struct VsrHistSet {
  const uchar4 *ptrs[VSR_MAX_HIST];
  int weights_milli[VSR_MAX_HIST];
  int count;
} VsrHistSet;

// Final pass on output region [x, x+w) x [y, y+h). cur holds the same area
// plus a 1px halo (origin off_x/off_y, size in_w/in_h), so the 3x3 clamped
// sampling matches the full-frame path exactly. History and out buffers are
// full-frame (pitch = frame width).
__global__ void finish_kernel(const uchar4 *__restrict__ cur,
                              uchar4 *__restrict__ out, int frame_w,
                              float sharpen, VsrHistSet hist, VsrRegion reg) {
  int lx = blockIdx.x * blockDim.x + threadIdx.x;
  int ly = blockIdx.y * blockDim.y + threadIdx.y;
  if (lx >= reg.w || ly >= reg.h) {
    return;
  }
  int x = reg.x + lx;
  int y = reg.y + ly;
  int idx = y * frame_w + x;
  int cw = reg.in_w;
  int ch = reg.in_h;
  int cx = x - reg.off_x;
  int cy = y - reg.off_y;
  float3 c = as_float3(fetch(cur, cx, cy, cw, ch));
  float3 l = as_float3(fetch(cur, cx - 1, cy, cw, ch));
  float3 r = as_float3(fetch(cur, cx + 1, cy, cw, ch));
  float3 t = as_float3(fetch(cur, cx, cy - 1, cw, ch));
  float3 b = as_float3(fetch(cur, cx, cy + 1, cw, ch));
  float3 tl = as_float3(fetch(cur, cx - 1, cy - 1, cw, ch));
  float3 tr = as_float3(fetch(cur, cx + 1, cy - 1, cw, ch));
  float3 bl = as_float3(fetch(cur, cx - 1, cy + 1, cw, ch));
  float3 br = as_float3(fetch(cur, cx + 1, cy + 1, cw, ch));

  float3 blur;
  blur.x = (tl.x + t.x * 2.0f + tr.x + l.x * 2.0f + c.x * 4.0f + r.x * 2.0f + bl.x + b.x * 2.0f + br.x) / 16.0f;
  blur.y = (tl.y + t.y * 2.0f + tr.y + l.y * 2.0f + c.y * 4.0f + r.y * 2.0f + bl.y + b.y * 2.0f + br.y) / 16.0f;
  blur.z = (tl.z + t.z * 2.0f + tr.z + l.z * 2.0f + c.z * 4.0f + r.z * 2.0f + bl.z + b.z * 2.0f + br.z) / 16.0f;

  float grad = (fabsf(l.x - r.x) + fabsf(l.y - r.y) + fabsf(l.z - r.z) +
                fabsf(t.x - b.x) + fabsf(t.y - b.y) + fabsf(t.z - b.z)) / 6.0f;
  float edge = grad / 12.0f;
  edge = edge < 0.0f ? 0.0f : (edge > 1.0f ? 1.0f : edge);

  float3 outc = c;
  if (sharpen > 0.0f) {
    outc.x = c.x + sharpen * edge * (c.x - blur.x);
    outc.y = c.y + sharpen * edge * (c.y - blur.y);
    outc.z = c.z + sharpen * edge * (c.z - blur.z);
  }
  if (hist.count > 0) {
    float3 mn, mx;
    mn.x = fminf(fminf(fminf(l.x, r.x), fminf(t.x, b.x)), c.x);
    mn.y = fminf(fminf(fminf(l.y, r.y), fminf(t.y, b.y)), c.y);
    mn.z = fminf(fminf(fminf(l.z, r.z), fminf(t.z, b.z)), c.z);
    mx.x = fmaxf(fmaxf(fmaxf(l.x, r.x), fmaxf(t.x, b.x)), c.x);
    mx.y = fmaxf(fmaxf(fmaxf(l.y, r.y), fmaxf(t.y, b.y)), c.y);
    mx.z = fmaxf(fmaxf(fmaxf(l.z, r.z), fmaxf(t.z, b.z)), c.z);
    float3 acc = make_float3(0.0f, 0.0f, 0.0f);
    float wsum = 0.0f;
    for (int i = 0; i < hist.count; ++i) {
      float w = (float)hist.weights_milli[i] / 1000.0f;
      if (w <= 0.0f) {
        continue;
      }
      float3 p = as_float3(hist.ptrs[i][idx]);
      float3 pc;
      pc.x = fminf(fmaxf(p.x, mn.x), mx.x);
      pc.y = fminf(fmaxf(p.y, mn.y), mx.y);
      pc.z = fminf(fmaxf(p.z, mn.z), mx.z);
      acc.x += pc.x * w;
      acc.y += pc.y * w;
      acc.z += pc.z * w;
      wsum += w;
    }
    outc.x = outc.x * (1.0f - wsum) + acc.x;
    outc.y = outc.y * (1.0f - wsum) + acc.y;
    outc.z = outc.z * (1.0f - wsum) + acc.z;
  }
  out[idx] = make_uchar4(quantize(outc.x), quantize(outc.y), quantize(outc.z), 255);
}

extern "C" {

int vsr_cuda_available(void) {
  int count = 0;
  if (cudaGetDeviceCount(&count) != cudaSuccess) {
    return 0;
  }
  return count > 0 ? 1 : 0;
}

int vsr_cuda_device_name(char *buf, int cap) {
  if (buf == nullptr || cap <= 0) {
    return -1;
  }
  cudaDeviceProp prop;
  if (cudaGetDeviceProperties(&prop, 0) != cudaSuccess) {
    set_error("cudaGetDeviceProperties");
    buf[0] = '\0';
    return -1;
  }
  snprintf(buf, (size_t)cap, "%s (sm_%d%d)", prop.name, prop.major, prop.minor);
  return 0;
}

int vsr_cuda_device_memory_mb(void) {
  size_t free_bytes = 0;
  size_t total_bytes = 0;
  if (cudaMemGetInfo(&free_bytes, &total_bytes) != cudaSuccess) {
    return -1;
  }
  return (int)(total_bytes / (1024 * 1024));
}

const char *vsr_cuda_last_error(void) { return g_error; }

void vsr_cuda_reset(void) { g_hist_count = 0; }

// Returns 0 on success. `dst` must hold dst_w*dst_h*4 bytes.
int vsr_cuda_process(const unsigned char *src, int src_w, int src_h,
                     unsigned char *dst, int scale, int sharpen_milli,
                     int temporal_milli, int window, int tile, int roi_x,
                     int roi_y, int roi_w, int roi_h, int use_prev) {
  if (src == nullptr || dst == nullptr || src_w <= 0 || src_h <= 0 || scale < 1) {
    snprintf(g_error, sizeof(g_error), "invalid argument");
    return -2;
  }
  if (window != 1 && window != 3 && window != 5 && window != 7) {
    snprintf(g_error, sizeof(g_error), "window must be one of 1/3/5/7");
    return -2;
  }
  if (tile != 0 && (tile < 32 || tile > 2048)) {
    snprintf(g_error, sizeof(g_error), "tile must be 0 (off) or within 32..2048");
    return -2;
  }
  // FR-14: roi_w <= 0 disables ROI; otherwise the rectangle must be inside
  // the source frame (mirrors MoonBit validation).
  if (roi_w > 0 &&
      (roi_x < 0 || roi_y < 0 || roi_x + roi_w > src_w || roi_y + roi_h > src_h)) {
    snprintf(g_error, sizeof(g_error), "roi must be within the input frame");
    return -2;
  }
  if (ensure_stream() != 0) {
    return -1;
  }
  int dst_w = src_w * scale;
  int dst_h = src_h * scale;
  int src_px = src_w * src_h;
  int out_px = dst_w * dst_h;

  if (ensure_buf(&g_src, &g_src_px, src_px) != 0 ||
      ensure_buf(&g_out, &g_out_px, out_px) != 0) {
    return -1;
  }

  // FR-11: a resolution change invalidates stored history; sequence heads
  // with less history than the window shrink the window (weights are
  // re-normalized over the available frames, no padding).
  if (g_hist_count > 0 && (g_hist_w != dst_w || g_hist_h != dst_h)) {
    g_hist_count = 0;
  }
  int half = (window - 1) / 2;
  int hist_used = 0;
  if (use_prev != 0 && half > 0 && temporal_milli > 0 && g_hist_count > 0) {
    hist_used = half < g_hist_count ? half : g_hist_count;
  }
  VsrHistSet hist;
  memset(&hist, 0, sizeof(hist));
  hist.count = hist_used;
  if (hist_used > 0) {
    double denom = (double)hist_used * ((double)hist_used + 1.0) / 2.0;
    for (int i = 0; i < hist_used; ++i) {
      double w = (double)temporal_milli * (double)(hist_used - i) / denom;
      int wm = (int)(w + 0.5);
      if (wm < 0) {
        wm = 0;
      }
      if (wm > 900) {
        wm = 900;
      }
      hist.weights_milli[i] = wm;
      hist.ptrs[i] = g_hist[i];
    }
  }

  size_t src_bytes = (size_t)src_px * 4;
  size_t out_bytes = (size_t)out_px * 4;

  if (cudaMemcpyAsync(g_src, src, src_bytes, cudaMemcpyHostToDevice, g_stream) != cudaSuccess) {
    set_error("cudaMemcpyAsync(H2D)");
    return -1;
  }

  // FR-12 tile execution: tile = 0 means a single region covering the whole
  // processing area (identical math); FR-14 limits the area to the ROI
  // rectangle when one is given.
  int area_x0 = 0;
  int area_y0 = 0;
  int area_x1 = dst_w;
  int area_y1 = dst_h;
  if (roi_w > 0) {
    area_x0 = roi_x * scale;
    area_y0 = roi_y * scale;
    area_x1 = (roi_x + roi_w) * scale;
    area_y1 = (roi_y + roi_h) * scale;
  }
  int area_w = area_x1 - area_x0;
  int area_h = area_y1 - area_y0;
  int tile_w = (tile <= 0) ? area_w : (tile < area_w ? tile : area_w);
  int tile_h = (tile <= 0) ? area_h : (tile < area_h ? tile : area_h);
  float sharpen = (float)sharpen_milli / 1000.0f;
  float scale_f = (float)scale;
  dim3 block(8, 8);
  int launched = 0;

  for (int cy0 = area_y0; cy0 < area_y1; cy0 += tile_h) {
    int cy1 = cy0 + tile_h < area_y1 ? cy0 + tile_h : area_y1;
    for (int cx0 = area_x0; cx0 < area_x1; cx0 += tile_w) {
      int cx1 = cx0 + tile_w < area_x1 ? cx0 + tile_w : area_x1;
      // Region plan (mirrors MoonBit TilePlan::build): 1px halo for the
      // finish pass, +/-3 source-row halo for the vertical pass.
      int ax0 = cx0 > 0 ? cx0 - 1 : 0;
      int ay0 = cy0 > 0 ? cy0 - 1 : 0;
      int ax1 = cx1 + 1 < dst_w ? cx1 + 1 : dst_w;
      int ay1 = cy1 + 1 < dst_h ? cy1 + 1 : dst_h;
      int my = (int)floor(((double)ay0 + 0.5) / scale_f - 0.5) - 3;
      if (my < 0) {
        my = 0;
      }
      int my1 = (int)floor(((double)ay1 - 0.5) / scale_f - 0.5) + 4;
      if (my1 > src_h) {
        my1 = src_h;
      }
      if (my1 <= my) {
        my1 = my + 1;
      }
      VsrRegion reg_h = {ax0, my, ax1 - ax0, my1 - my, 0, 0, 0, 0};
      VsrRegion reg_v = {ax0, ay0, ax1 - ax0, ay1 - ay0, 0, my, ax1 - ax0, my1 - my};
      VsrRegion reg_f = {cx0, cy0, cx1 - cx0, cy1 - cy0, ax0, ay0, ax1 - ax0, ay1 - ay0};
      if (ensure_buf(&g_mid, &g_mid_px, reg_h.w * reg_h.h) != 0 ||
          ensure_buf(&g_cur, &g_cur_px, reg_v.w * reg_v.h) != 0) {
        return -1;
      }
      dim3 grid_h((reg_h.w + 7) / 8, (reg_h.h + 7) / 8);
      lanczos_h_kernel<<<grid_h, block, 0, g_stream>>>(g_src, g_mid, src_w, reg_h, scale_f);
      dim3 grid_v((reg_v.w + 7) / 8, (reg_v.h + 7) / 8);
      lanczos_v_kernel<<<grid_v, block, 0, g_stream>>>(g_mid, g_cur, reg_v, scale_f);
      dim3 grid_f((reg_f.w + 7) / 8, (reg_f.h + 7) / 8);
      finish_kernel<<<grid_f, block, 0, g_stream>>>(g_cur, g_out, dst_w, sharpen, hist, reg_f);
      launched = 1;
    }
  }
  // FR-14: fill the ROI complement with bilinear content (smooth, un-enhanced
  // resampling of the untouched picture; 4 rectangles around the ROI).
  if (roi_w > 0) {
    int rects[4][4];
    int n = 0;
    if (area_y0 > 0) {
      rects[n][0] = 0; rects[n][1] = 0; rects[n][2] = dst_w; rects[n][3] = area_y0; n++;
    }
    if (area_y1 < dst_h) {
      rects[n][0] = 0; rects[n][1] = area_y1; rects[n][2] = dst_w; rects[n][3] = dst_h - area_y1; n++;
    }
    if (area_x0 > 0) {
      rects[n][0] = 0; rects[n][1] = area_y0; rects[n][2] = area_x0; rects[n][3] = area_h; n++;
    }
    if (area_x1 < dst_w) {
      rects[n][0] = area_x1; rects[n][1] = area_y0; rects[n][2] = dst_w - area_x1; rects[n][3] = area_h; n++;
    }
    for (int r = 0; r < n; ++r) {
      VsrRegion reg_b = {rects[r][0], rects[r][1], rects[r][2], rects[r][3], 0, 0, 0, 0};
      dim3 grid_b((reg_b.w + 7) / 8, (reg_b.h + 7) / 8);
      bilinear_kernel<<<grid_b, block, 0, g_stream>>>(g_src, g_out, src_w, src_h,
                                                      dst_w, reg_b, scale_f);
      launched = 1;
    }
  }
  if (launched && cudaGetLastError() != cudaSuccess) {
    set_error("kernel launch");
    return -1;
  }
  if (cudaMemcpyAsync(dst, g_out, out_bytes, cudaMemcpyDeviceToHost, g_stream) != cudaSuccess) {
    set_error("cudaMemcpyAsync(D2H)");
    return -1;
  }
  if (cudaStreamSynchronize(g_stream) != cudaSuccess) {
    set_error("cudaStreamSynchronize");
    return -1;
  }

  // Rotate history: the finished frame becomes the newest slot (0); the
  // retired oldest slot's buffer is reused as next frame's output buffer.
  // Pointer shuffle only — no device-to-device pixel copy. FR-13: only
  // max(half, 1) slots stay active so huge frames do not pin 6 full-frame
  // buffers when the temporal window is small or off.
  int hist_slots = half > 0 ? half : 1;
  if (hist_slots > VSR_MAX_HIST) {
    hist_slots = VSR_MAX_HIST;
  }
  uchar4 *retired = g_hist[hist_slots - 1];
  int retired_cap = g_hist_cap[hist_slots - 1];
  for (int i = hist_slots - 1; i > 0; --i) {
    g_hist[i] = g_hist[i - 1];
    g_hist_cap[i] = g_hist_cap[i - 1];
  }
  g_hist[0] = g_out;
  g_hist_cap[0] = g_out_px;
  g_out = retired;
  g_out_px = retired_cap;
  if (g_hist_count < hist_slots) {
    g_hist_count += 1;
  }
  g_hist_w = dst_w;
  g_hist_h = dst_h;
  return 0;
}

// FR-25 batched inference, session style: begin() reserves the batch device
// buffers, upload()/download() move one frame at a time (plain per-frame
// H2D/D2H, no host-side packing on the caller side), run() does the batched
// Lanczos launches (grid.z = batch) plus the temporal finish pass frame by
// frame in batch order so every frame sees exactly the same history as in
// per-frame execution - outputs stay pixel-identical. tile/roi are not part
// of the batch path (callers fall back to per-frame processing for those).
static int g_bs_active = 0;
static int g_bs_batch = 0;
static int g_bs_src_w = 0;
static int g_bs_src_h = 0;
static int g_bs_scale = 0;
static int g_bs_dst_w = 0;
static int g_bs_dst_h = 0;
static int g_bs_window = 0;

int vsr_cuda_batch_begin(int batch, int src_w, int src_h, int scale,
                         int window) {
  if (batch < 1 || batch > VSR_MAX_BATCH || src_w <= 0 || src_h <= 0 ||
      scale < 1) {
    snprintf(g_error, sizeof(g_error), "invalid batch argument");
    return -2;
  }
  if (window != 1 && window != 3 && window != 5 && window != 7) {
    snprintf(g_error, sizeof(g_error), "window must be one of 1/3/5/7");
    return -2;
  }
  if (ensure_stream() != 0) {
    return -1;
  }
  int dst_w = src_w * scale;
  int dst_h = src_h * scale;
  int src_px = src_w * src_h;
  int out_px = dst_w * dst_h;
  // horizontal pass region (tile=0): all source rows, full output width
  int mid_px = dst_w * src_h;
  if (ensure_buf(&g_src_b, &g_src_b_px, src_px * batch) != 0 ||
      ensure_buf(&g_mid_b, &g_mid_b_px, mid_px * batch) != 0 ||
      ensure_buf(&g_cur_b, &g_cur_b_px, out_px * batch) != 0 ||
      ensure_buf(&g_out_b, &g_out_b_px, out_px * batch) != 0) {
    return -1;
  }
  size_t need_src = (size_t)src_px * 4 * batch;
  size_t need_dst = (size_t)out_px * 4 * batch;
  if (g_pin_src == nullptr || g_pin_src_bytes < need_src) {
    if (g_pin_src != nullptr) {
      cudaFreeHost(g_pin_src);
      g_pin_src = nullptr;
      g_pin_src_bytes = 0;
    }
    if (cudaMallocHost((void **)&g_pin_src, need_src) != cudaSuccess) {
      g_pin_src = nullptr;
      set_error("cudaMallocHost(batch src)");
      return -1;
    }
    g_pin_src_bytes = need_src;
  }
  if (g_pin_dst == nullptr || g_pin_dst_bytes < need_dst) {
    if (g_pin_dst != nullptr) {
      cudaFreeHost(g_pin_dst);
      g_pin_dst = nullptr;
      g_pin_dst_bytes = 0;
    }
    if (cudaMallocHost((void **)&g_pin_dst, need_dst) != cudaSuccess) {
      g_pin_dst = nullptr;
      set_error("cudaMallocHost(batch dst)");
      return -1;
    }
    g_pin_dst_bytes = need_dst;
  }
  // FR-11: a resolution change invalidates stored history.
  if (g_hist_count > 0 && (g_hist_w != dst_w || g_hist_h != dst_h)) {
    g_hist_count = 0;
  }
  g_bs_active = 1;
  g_bs_batch = batch;
  g_bs_src_w = src_w;
  g_bs_src_h = src_h;
  g_bs_scale = scale;
  g_bs_dst_w = dst_w;
  g_bs_dst_h = dst_h;
  g_bs_window = window;
  return 0;
}

int vsr_cuda_batch_upload(const unsigned char *src, int z) {
  if (!g_bs_active || z < 0 || z >= g_bs_batch || src == nullptr) {
    snprintf(g_error, sizeof(g_error),
             "batch upload outside an active session");
    return -2;
  }
  size_t frame_bytes = (size_t)g_bs_src_w * g_bs_src_h * 4;
  memcpy(g_pin_src + (size_t)z * frame_bytes, src, frame_bytes);
  return 0;
}

int vsr_cuda_batch_run(int sharpen_milli, int temporal_milli, int use_prev) {
  if (!g_bs_active) {
    snprintf(g_error, sizeof(g_error), "batch run outside an active session");
    return -2;
  }
  int batch = g_bs_batch;
  int src_w = g_bs_src_w;
  int src_h = g_bs_src_h;
  int scale = g_bs_scale;
  int dst_w = g_bs_dst_w;
  int dst_h = g_bs_dst_h;
  int window = g_bs_window;
  int src_px = src_w * src_h;
  int out_px = dst_w * dst_h;
  int mid_px = dst_w * src_h;
  int half = (window - 1) / 2;

  // one merged pinned H2D for the whole batch
  size_t total_src = (size_t)src_px * 4 * batch;
  if (cudaMemcpyAsync(g_src_b, g_pin_src, total_src, cudaMemcpyHostToDevice,
                      g_stream) != cudaSuccess) {
    set_error("cudaMemcpyAsync(H2D batch)");
    return -1;
  }

  float sharpen = (float)sharpen_milli / 1000.0f;
  float scale_f = (float)scale;
  dim3 block(8, 8);
  VsrRegion reg_h = {0, 0, dst_w, src_h, 0, 0, src_w, src_h};
  VsrRegion reg_v = {0, 0, dst_w, dst_h, 0, 0, dst_w, src_h};
  VsrRegion reg_f = {0, 0, dst_w, dst_h, 0, 0, dst_w, dst_h};
  dim3 grid_h((reg_h.w + 7) / 8, (reg_h.h + 7) / 8, batch);
  dim3 grid_v((reg_v.w + 7) / 8, (reg_v.h + 7) / 8, batch);
  for (int z = 0; z < batch; ++z) {
    lanczos_h_kernel<<<grid_h, block, 0, g_stream>>>(
        g_src_b + (size_t)z * src_px, g_mid_b + (size_t)z * mid_px, src_w,
        reg_h, scale_f);
    lanczos_v_kernel<<<grid_v, block, 0, g_stream>>>(
        g_mid_b + (size_t)z * mid_px, g_cur_b + (size_t)z * out_px, reg_v,
        scale_f);
  }

  // Temporal finish pass, frame by frame in batch order: frame z sees the
  // pre-batch history plus the batch outputs 0..z-1, exactly as per-frame
  // execution would.
  int base_count = g_hist_count;
  for (int z = 0; z < batch; ++z) {
    int hist_used = 0;
    if (use_prev != 0 && half > 0 && temporal_milli > 0 && base_count + z > 0) {
      hist_used = half < base_count + z ? half : base_count + z;
    }
    VsrHistSet hist;
    memset(&hist, 0, sizeof(hist));
    hist.count = hist_used;
    if (hist_used > 0) {
      double denom = (double)hist_used * ((double)hist_used + 1.0) / 2.0;
      for (int i = 0; i < hist_used; ++i) {
        double w = (double)temporal_milli * (double)(hist_used - i) / denom;
        int wm = (int)(w + 0.5);
        if (wm < 0) {
          wm = 0;
        }
        if (wm > 900) {
          wm = 900;
        }
        hist.weights_milli[i] = wm;
        // slot 0 is the newest frame: batch outputs first (frame z-1 .. 0),
        // then the global history slots (slot 0 = newest global frame).
        if (i < z) {
          hist.ptrs[i] = g_out_b + (size_t)(z - 1 - i) * out_px;
        } else {
          hist.ptrs[i] = g_hist[i - z];
        }
      }
    }
    dim3 grid_f((reg_f.w + 7) / 8, (reg_f.h + 7) / 8);
    finish_kernel<<<grid_f, block, 0, g_stream>>>(
        g_cur_b + (size_t)z * out_px, g_out_b + (size_t)z * out_px, dst_w,
        sharpen, hist, reg_f);
  }
  if (cudaGetLastError() != cudaSuccess) {
    set_error("kernel launch batch");
    return -1;
  }

  // Retain the newest outputs as history: the batch output area is
  // overwritten by the next batch, so the surviving frames are copied
  // device-to-device into the per-slot buffers (slot 0 = newest).
  int hist_slots = half > 0 ? half : 1;
  if (hist_slots > VSR_MAX_HIST) {
    hist_slots = VSR_MAX_HIST;
  }
  int keep = hist_slots < base_count + batch ? hist_slots : base_count + batch;
  const uchar4 *old_ptrs[VSR_MAX_HIST];
  for (int j = 0; j < VSR_MAX_HIST; ++j) {
    old_ptrs[j] = g_hist[j];
  }
  for (int i = 0; i < keep; ++i) {
    if (ensure_buf(&g_hist[i], &g_hist_cap[i], out_px) != 0) {
      return -1;
    }
    const uchar4 *src_ptr =
        i < batch ? (const uchar4 *)(g_out_b + (size_t)(batch - 1 - i) * out_px)
                  : old_ptrs[i - batch];
    if (src_ptr != (const uchar4 *)g_hist[i]) {
      if (cudaMemcpyAsync(g_hist[i], src_ptr, (size_t)out_px * 4,
                          cudaMemcpyDeviceToDevice,
                          g_stream) != cudaSuccess) {
        set_error("cudaMemcpyAsync(D2D history)");
        return -1;
      }
    }
  }
  g_hist_count = keep;
  g_hist_w = dst_w;
  g_hist_h = dst_h;
  // one merged pinned D2H for the whole batch
  size_t total_dst = (size_t)out_px * 4 * batch;
  if (cudaMemcpyAsync(g_pin_dst, g_out_b, total_dst, cudaMemcpyDeviceToHost,
                      g_stream) != cudaSuccess) {
    set_error("cudaMemcpyAsync(D2H batch)");
    return -1;
  }
  if (cudaStreamSynchronize(g_stream) != cudaSuccess) {
    set_error("cudaStreamSynchronize");
    return -1;
  }
  return 0;
}

int vsr_cuda_batch_download(unsigned char *dst, int z) {
  if (!g_bs_active || z < 0 || z >= g_bs_batch || dst == nullptr) {
    snprintf(g_error, sizeof(g_error),
             "batch download outside an active session");
    return -2;
  }
  size_t frame_bytes = (size_t)g_bs_dst_w * g_bs_dst_h * 4;
  memcpy(dst, g_pin_dst + (size_t)z * frame_bytes, frame_bytes);
  return 0;
}

void vsr_cuda_shutdown(void) {
  if (g_stream != nullptr) {
    cudaStreamDestroy(g_stream);
    g_stream = nullptr;
  }
  cudaFree(g_src);
  cudaFree(g_mid);
  cudaFree(g_cur);
  cudaFree(g_out);
  cudaFree(g_src_b);
  cudaFree(g_mid_b);
  cudaFree(g_cur_b);
  cudaFree(g_out_b);
  if (g_pin_src != nullptr) {
    cudaFreeHost(g_pin_src);
    g_pin_src = nullptr;
    g_pin_src_bytes = 0;
  }
  if (g_pin_dst != nullptr) {
    cudaFreeHost(g_pin_dst);
    g_pin_dst = nullptr;
    g_pin_dst_bytes = 0;
  }
  for (int i = 0; i < VSR_MAX_HIST; ++i) {
    cudaFree(g_hist[i]);
    g_hist[i] = nullptr;
    g_hist_cap[i] = 0;
  }
  g_src = g_mid = g_cur = g_out = nullptr;
  g_src_px = g_mid_px = g_cur_px = g_out_px = 0;
  g_src_b = g_mid_b = g_cur_b = g_out_b = nullptr;
  g_src_b_px = g_mid_b_px = g_cur_b_px = g_out_b_px = 0;
  g_hist_count = 0;
  g_hist_w = 0;
  g_hist_h = 0;
}

}  // extern "C"
