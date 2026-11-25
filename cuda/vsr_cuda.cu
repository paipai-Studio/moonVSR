// moonVSR CUDA backend.
// Three kernels mirror the WebGPU pipeline: horizontal Lanczos3 -> vertical
// Lanczos3 -> edge-aware unsharp + temporal accumulation.
#include <cuda_runtime.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#define VSR_TAPS 7
#define VSR_MAX_HIST 6

static uchar4 *g_src = nullptr;
static uchar4 *g_mid = nullptr;
static uchar4 *g_cur = nullptr;
static uchar4 *g_out = nullptr;
static int g_src_px = 0;
static int g_mid_px = 0;
static int g_cur_px = 0;
static int g_out_px = 0;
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

__global__ void lanczos_h_kernel(const uchar4 *__restrict__ src,
                                 uchar4 *__restrict__ dst, int src_w, int src_h,
                                 int dst_w, float scale) {
  int x = blockIdx.x * blockDim.x + threadIdx.x;
  int y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= dst_w || y >= src_h) {
    return;
  }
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
  dst[y * dst_w + x] = make_uchar4(quantize(acc_r), quantize(acc_g), quantize(acc_b), 255);
}

__global__ void lanczos_v_kernel(const uchar4 *__restrict__ src,
                                 uchar4 *__restrict__ dst, int width, int src_h,
                                 int dst_h, float scale) {
  int x = blockIdx.x * blockDim.x + threadIdx.x;
  int y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= width || y >= dst_h) {
    return;
  }
  float cy = (y + 0.5f) / scale - 0.5f;
  int base = (int)floorf(cy);
  float acc_r = 0.0f, acc_g = 0.0f, acc_b = 0.0f, wsum = 0.0f;
#pragma unroll
  for (int i = 0; i < VSR_TAPS; ++i) {
    int tap = base - 3 + i;
    float w = lanczos3((float)tap - cy);
    int sy = clamp_i(tap, 0, src_h - 1);
    uchar4 c = src[sy * width + x];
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
  dst[y * width + x] = make_uchar4(quantize(acc_r), quantize(acc_g), quantize(acc_b), 255);
}

__device__ __forceinline__ uchar4 fetch(const uchar4 *buf, int x, int y, int w, int h) {
  return buf[clamp_i(y, 0, h - 1) * w + clamp_i(x, 0, w - 1)];
}

__device__ __forceinline__ float3 as_float3(uchar4 c) {
  return make_float3((float)c.x, (float)c.y, (float)c.z);
}

// Temporal window state passed by value (FR-11): slot 0 is the newest history
// frame, weights are milli-precision triangular (newest heaviest).
typedef struct VsrHistSet {
  const uchar4 *ptrs[VSR_MAX_HIST];
  int weights_milli[VSR_MAX_HIST];
  int count;
} VsrHistSet;

__global__ void finish_kernel(const uchar4 *__restrict__ cur,
                              uchar4 *__restrict__ out, int w, int h,
                              float sharpen, VsrHistSet hist) {
  int x = blockIdx.x * blockDim.x + threadIdx.x;
  int y = blockIdx.y * blockDim.y + threadIdx.y;
  if (x >= w || y >= h) {
    return;
  }
  int idx = y * w + x;
  float3 c = as_float3(cur[idx]);
  float3 l = as_float3(fetch(cur, x - 1, y, w, h));
  float3 r = as_float3(fetch(cur, x + 1, y, w, h));
  float3 t = as_float3(fetch(cur, x, y - 1, w, h));
  float3 b = as_float3(fetch(cur, x, y + 1, w, h));
  float3 tl = as_float3(fetch(cur, x - 1, y - 1, w, h));
  float3 tr = as_float3(fetch(cur, x + 1, y - 1, w, h));
  float3 bl = as_float3(fetch(cur, x - 1, y + 1, w, h));
  float3 br = as_float3(fetch(cur, x + 1, y + 1, w, h));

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
                     int temporal_milli, int window, int use_prev) {
  if (src == nullptr || dst == nullptr || src_w <= 0 || src_h <= 0 || scale < 1) {
    snprintf(g_error, sizeof(g_error), "invalid argument");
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
  int mid_px = dst_w * src_h;
  int out_px = dst_w * dst_h;

  if (ensure_buf(&g_src, &g_src_px, src_px) != 0 ||
      ensure_buf(&g_mid, &g_mid_px, mid_px) != 0 ||
      ensure_buf(&g_cur, &g_cur_px, out_px) != 0 ||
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

  dim3 block(8, 8);
  dim3 grid_h((dst_w + 7) / 8, (src_h + 7) / 8);
  lanczos_h_kernel<<<grid_h, block, 0, g_stream>>>(g_src, g_mid, src_w, src_h, dst_w,
                                                   (float)scale);
  dim3 grid_v((dst_w + 7) / 8, (dst_h + 7) / 8);
  lanczos_v_kernel<<<grid_v, block, 0, g_stream>>>(g_mid, g_cur, dst_w, src_h, dst_h,
                                                   (float)scale);
  finish_kernel<<<grid_v, block, 0, g_stream>>>(g_cur, g_out, dst_w, dst_h,
                                                (float)sharpen_milli / 1000.0f,
                                                hist);
  if (cudaGetLastError() != cudaSuccess) {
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
  // Pointer shuffle only — no device-to-device pixel copy.
  uchar4 *retired = g_hist[VSR_MAX_HIST - 1];
  int retired_cap = g_hist_cap[VSR_MAX_HIST - 1];
  for (int i = VSR_MAX_HIST - 1; i > 0; --i) {
    g_hist[i] = g_hist[i - 1];
    g_hist_cap[i] = g_hist_cap[i - 1];
  }
  g_hist[0] = g_out;
  g_hist_cap[0] = g_out_px;
  g_out = retired;
  g_out_px = retired_cap;
  if (g_hist_count < VSR_MAX_HIST) {
    g_hist_count += 1;
  }
  g_hist_w = dst_w;
  g_hist_h = dst_h;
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
  for (int i = 0; i < VSR_MAX_HIST; ++i) {
    cudaFree(g_hist[i]);
    g_hist[i] = nullptr;
    g_hist_cap[i] = 0;
  }
  g_src = g_mid = g_cur = g_out = nullptr;
  g_src_px = g_mid_px = g_cur_px = g_out_px = 0;
  g_hist_count = 0;
  g_hist_w = 0;
  g_hist_h = 0;
}

}  // extern "C"