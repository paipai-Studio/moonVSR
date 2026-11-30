// Runtime bridge to the CUDA backend. The .so is located at load time so the
// MoonBit binary stays relocatable and CUDA remains an optional dependency.
#include <dlfcn.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <mach-o/dyld.h>
#include <stdint.h>
#endif

static void *g_lib = NULL;
static int g_tried = 0;
static char g_err[512] = {0};

typedef int (*available_fn)(void);
typedef int (*name_fn)(char *, int);
typedef int (*mem_fn)(void);
typedef int (*process_fn)(const unsigned char *, int, int, unsigned char *,
                          int, int, int, int, int, int, int, int, int, int);
typedef int (*batch_begin_fn)(int, int, int, int, int);
typedef int (*batch_upload_fn)(const unsigned char *, int);
typedef int (*batch_run_fn)(int, int, int);
typedef int (*batch_download_fn)(unsigned char *, int);
typedef void (*reset_fn)(void);
typedef void (*shutdown_fn)(void);
typedef const char *(*error_fn)(void);

static available_fn p_available = NULL;
static name_fn p_name = NULL;
static mem_fn p_mem = NULL;
static process_fn p_process = NULL;
static batch_begin_fn p_batch_begin = NULL;
static batch_upload_fn p_batch_upload = NULL;
static batch_run_fn p_batch_run = NULL;
static batch_download_fn p_batch_download = NULL;
static reset_fn p_reset = NULL;
static shutdown_fn p_shutdown = NULL;
static error_fn p_error = NULL;

static int try_open(const char *path) {
  void *h = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
  if (h == NULL) {
    return -1;
  }
  p_available = (available_fn)dlsym(h, "vsr_cuda_available");
  p_name = (name_fn)dlsym(h, "vsr_cuda_device_name");
  p_mem = (mem_fn)dlsym(h, "vsr_cuda_device_memory_mb");
  p_process = (process_fn)dlsym(h, "vsr_cuda_process");
  p_reset = (reset_fn)dlsym(h, "vsr_cuda_reset");
  p_shutdown = (shutdown_fn)dlsym(h, "vsr_cuda_shutdown");
  p_error = (error_fn)dlsym(h, "vsr_cuda_last_error");
  if (p_available == NULL || p_name == NULL || p_mem == NULL ||
      p_process == NULL || p_reset == NULL || p_shutdown == NULL ||
      p_error == NULL) {
    dlclose(h);
    p_available = NULL;
    return -2;
  }
  // FR-25: the batch entries are optional so older libvsr_cuda.so builds
  // keep working; MoonBit falls back to per-frame processing when missing.
  p_batch_begin = (batch_begin_fn)dlsym(h, "vsr_cuda_batch_begin");
  p_batch_upload = (batch_upload_fn)dlsym(h, "vsr_cuda_batch_upload");
  p_batch_run = (batch_run_fn)dlsym(h, "vsr_cuda_batch_run");
  p_batch_download = (batch_download_fn)dlsym(h, "vsr_cuda_batch_download");
  g_lib = h;
  return 0;
}

// Binary lives at <root>/_build/native/<cfg>/build/cmd/main/main.exe
#if defined(__APPLE__)
static void project_root(char *out, size_t cap) {
  char exe[PATH_MAX];
  uint32_t size = (uint32_t)sizeof(exe);
  if (_NSGetExecutablePath(exe, &size) != 0) {
    snprintf(out, cap, ".");
    return;
  }
  for (int i = 0; i < 7; i++) {
    char *slash = strrchr(exe, '/');
    if (slash == NULL) {
      break;
    }
    *slash = '\0';
  }
  snprintf(out, cap, "%s", exe);
}
#else
static void project_root(char *out, size_t cap) {
  char exe[PATH_MAX];
  ssize_t n = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
  if (n <= 0) {
    snprintf(out, cap, ".");
    return;
  }
  exe[n] = '\0';
  for (int i = 0; i < 7; i++) {
    char *slash = strrchr(exe, '/');
    if (slash == NULL) {
      break;
    }
    *slash = '\0';
  }
  snprintf(out, cap, "%s", exe);
}
#endif

static int ensure_loaded(void) {
  if (g_lib != NULL) {
    return 0;
  }
  if (g_tried) {
    return -1;
  }
  g_tried = 1;
  char root[PATH_MAX];
  char candidate[PATH_MAX];
  project_root(root, sizeof(root));
  const char *env = getenv("VSR_CUDA_LIB");
  if (env != NULL && *env != '\0' && try_open(env) == 0) {
    return 0;
  }
  if (try_open("libvsr_cuda.so") == 0) {
    return 0;
  }
  snprintf(candidate, sizeof(candidate), "%s/cuda/build/libvsr_cuda.so", root);
  if (try_open(candidate) == 0) {
    return 0;
  }
#if defined(__APPLE__)
  // macOS uses .dylib; CUDA is optional there, so a miss simply falls back.
  if (try_open("libvsr_cuda.dylib") == 0) {
    return 0;
  }
  snprintf(candidate, sizeof(candidate), "%s/cuda/build/libvsr_cuda.dylib",
           root);
  if (try_open(candidate) == 0) {
    return 0;
  }
#endif
  if (try_open("./cuda/build/libvsr_cuda.so") == 0) {
    return 0;
  }
  if (try_open("cuda/build/libvsr_cuda.so") == 0) {
    return 0;
  }
  snprintf(g_err, sizeof(g_err),
           "cannot load libvsr_cuda.so (tried $VSR_CUDA_LIB, ./cuda/build/, %s)",
           candidate);
  return -1;
}

int mbt_vsr_cuda_available(void) {
  if (ensure_loaded() != 0) {
    return 0;
  }
  return p_available();
}

int mbt_vsr_cuda_device_name(char *buf, int cap) {
  if (ensure_loaded() != 0) {
    if (buf != NULL && cap > 0) {
      snprintf(buf, (size_t)cap, "%s", g_err);
    }
    return -1;
  }
  return p_name(buf, cap);
}

int mbt_vsr_cuda_device_memory_mb(void) {
  if (ensure_loaded() != 0) {
    return -1;
  }
  return p_mem();
}

int mbt_vsr_cuda_process(const unsigned char *src, int src_w, int src_h,
                         unsigned char *dst, int scale, int sharpen_milli,
                         int temporal_milli, int window, int tile, int roi_x,
                         int roi_y, int roi_w, int roi_h, int use_prev) {
  if (ensure_loaded() != 0) {
    return -3;
  }
  int rc = p_process(src, src_w, src_h, dst, scale, sharpen_milli,
                     temporal_milli, window, tile, roi_x, roi_y, roi_w, roi_h,
                     use_prev);
  if (rc != 0) {
    snprintf(g_err, sizeof(g_err), "%s", p_error());
  }
  return rc;
}

void mbt_vsr_cuda_reset(void) {
  if (ensure_loaded() == 0) {
    p_reset();
  }
}

void mbt_vsr_cuda_shutdown(void) {
  if (g_lib != NULL) {
    p_shutdown();
    dlclose(g_lib);
    g_lib = NULL;
    g_tried = 0;
  }
}

// FR-25: 1 when the loaded .so exports the batch session entries, 0
// otherwise (older builds); callers fall back to per-frame processing on 0.
int mbt_vsr_cuda_batch_available(void) {
  if (ensure_loaded() != 0) {
    return 0;
  }
  return (p_batch_begin != NULL && p_batch_upload != NULL &&
          p_batch_run != NULL && p_batch_download != NULL)
             ? 1
             : 0;
}

int mbt_vsr_cuda_batch_begin(int batch, int src_w, int src_h, int scale,
                             int window) {
  if (ensure_loaded() != 0 || p_batch_begin == NULL) {
    snprintf(g_err, sizeof(g_err),
             "libvsr_cuda.so has no batch entries (stale build; rebuild cuda/)");
    return -2;
  }
  int rc = p_batch_begin(batch, src_w, src_h, scale, window);
  if (rc != 0) {
    snprintf(g_err, sizeof(g_err), "%s", p_error());
  }
  return rc;
}

int mbt_vsr_cuda_batch_upload(const unsigned char *src, int z) {
  if (ensure_loaded() != 0 || p_batch_upload == NULL) {
    return -2;
  }
  int rc = p_batch_upload(src, z);
  if (rc != 0) {
    snprintf(g_err, sizeof(g_err), "%s", p_error());
  }
  return rc;
}

int mbt_vsr_cuda_batch_run(int sharpen_milli, int temporal_milli,
                           int use_prev) {
  if (ensure_loaded() != 0 || p_batch_run == NULL) {
    return -2;
  }
  int rc = p_batch_run(sharpen_milli, temporal_milli, use_prev);
  if (rc != 0) {
    snprintf(g_err, sizeof(g_err), "%s", p_error());
  }
  return rc;
}

int mbt_vsr_cuda_batch_download(unsigned char *dst, int z) {
  if (ensure_loaded() != 0 || p_batch_download == NULL) {
    return -2;
  }
  int rc = p_batch_download(dst, z);
  if (rc != 0) {
    snprintf(g_err, sizeof(g_err), "%s", p_error());
  }
  return rc;
}

int mbt_vsr_cuda_error(char *buf, int cap) {
  if (buf == NULL || cap <= 0) {
    return 0;
  }
  if (g_lib != NULL && p_error != NULL) {
    const char *inner = p_error();
    if (inner != NULL && *inner != '\0') {
      snprintf(g_err, sizeof(g_err), "%s", inner);
    }
  }
  int n = snprintf(buf, (size_t)cap, "%s", g_err);
  if (n < 0) {
    return 0;
  }
  return n >= cap ? cap - 1 : n;
}