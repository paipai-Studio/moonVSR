// FR-30: ffmpeg encode bridge. Frames are streamed into ffmpeg's stdin via
// popen("w"); ffmpeg performs the actual H.264/H.265 encoding and muxing.
//
// FFI notes: MoonBit Bytes arrive as a bare data pointer without a NUL
// terminator, so the command is copied into a NUL-terminated buffer here.
// The popen handle is a 64-bit pointer and is kept as int64_t on the
// MoonBit side (Int would truncate it).
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <errno.h>
#if defined(_WIN32)
#include <io.h>
#define VSR_POPEN _popen
#define VSR_PCLOSE _pclose
#define VSR_POPEN_MODE "wb"
#else
#define VSR_POPEN popen
#define VSR_PCLOSE pclose
#define VSR_POPEN_MODE "w"
#endif

static char g_ffmpeg_error[512] = {0};

// 1 when an ffmpeg binary is reachable on PATH, 0 otherwise.
int vsr_ffmpeg_available(void) {
#if defined(_WIN32)
  int rc = system("where ffmpeg >nul 2>nul");
#else
  int rc = system("command -v ffmpeg >/dev/null 2>&1");
#endif
  return rc == 0 ? 1 : 0;
}

// 1 when this ffmpeg understands the -display_rotation input option
// (ffmpeg 6.0+). On 6.x the mov muxer no longer honours the legacy
// `rotate`/`rotation` stream metadata — not even on the -c copy path —
// so rotation injection must switch to -display_rotation there.
int vsr_ffmpeg_display_rotation_support(void) {
#if defined(_WIN32)
  int rc = system("ffmpeg -hide_banner -h full 2>nul | findstr /C:\"display_rotation\" >nul 2>nul");
#else
  int rc = system("ffmpeg -hide_banner -h full 2>/dev/null | grep -q display_rotation");
#endif
  return rc == 0 ? 1 : 0;
}

// Opens ffmpeg with its stdin connected to the returned handle.
void *vsr_ffmpeg_open(const char *cmd_data, int cmd_len) {
  char buf[4096];
  if (cmd_data == NULL || cmd_len < 0 || cmd_len >= (int)sizeof(buf)) {
    snprintf(g_ffmpeg_error, sizeof(g_ffmpeg_error),
             "command too long or invalid (%d bytes)", cmd_len);
    return NULL;
  }
  memcpy(buf, cmd_data, (size_t)cmd_len);
  buf[cmd_len] = '\0';
  FILE *f = VSR_POPEN(buf, VSR_POPEN_MODE);
  if (f == NULL) {
    snprintf(g_ffmpeg_error, sizeof(g_ffmpeg_error), "popen failed");
    return NULL;
  }
  return (void *)f;
}

// Writes one buffer to ffmpeg's stdin; returns 0 on success.
int vsr_ffmpeg_write(long long handle, const unsigned char *data, int len) {
  FILE *f = (FILE *)(intptr_t)handle;
  if (f == NULL || data == NULL || len < 0) {
    snprintf(g_ffmpeg_error, sizeof(g_ffmpeg_error), "invalid write argument");
    return -2;
  }
  if (len == 0) {
    return 0;
  }
  size_t written = fwrite(data, 1, (size_t)len, f);
  if (written != (size_t)len || ferror(f)) {
    snprintf(g_ffmpeg_error, sizeof(g_ffmpeg_error),
             "short write to ffmpeg stdin (%zu/%d bytes); the encoder may have exited early",
             written, len);
    return -1;
  }
  return 0;
}

// Closes stdin and waits for ffmpeg; returns its exit status (0 = success).
int vsr_ffmpeg_finish(long long handle) {
  FILE *f = (FILE *)(intptr_t)handle;
  if (f == NULL) {
    snprintf(g_ffmpeg_error, sizeof(g_ffmpeg_error), "invalid finish argument");
    return -2;
  }
  int rc = VSR_PCLOSE(f);
  if (rc == -1) {
    snprintf(g_ffmpeg_error, sizeof(g_ffmpeg_error), "pclose failed");
    return -1;
  }
  if (rc != 0) {
    snprintf(g_ffmpeg_error, sizeof(g_ffmpeg_error),
             "ffmpeg exited with status %d", rc);
    return rc;
  }
  return 0;
}

int vsr_ffmpeg_last_error(char *buf, int cap) {
  if (buf == NULL || cap <= 0) {
    return 0;
  }
  snprintf(buf, (size_t)cap, "%s", g_ffmpeg_error);
  return (int)strlen(buf);
}

// Renames old_path to new_path, atomically replacing the target. Used by the
// rotation inject step to swap the stream-copied file over the encoded one.
int vsr_ffmpeg_rename(const char *old_data, int old_len,
                      const char *new_data, int new_len) {
  char old_path[4096], new_path[4096];
  if (old_data == NULL || old_len < 0 || old_len >= (int)sizeof(old_path) ||
      new_data == NULL || new_len < 0 || new_len >= (int)sizeof(new_path)) {
    snprintf(g_ffmpeg_error, sizeof(g_ffmpeg_error),
             "rename path too long or invalid");
    return -1;
  }
  memcpy(old_path, old_data, (size_t)old_len);
  old_path[old_len] = '\0';
  memcpy(new_path, new_data, (size_t)new_len);
  new_path[new_len] = '\0';
#if defined(_WIN32)
  // POSIX rename() atomically replaces; Windows rename() fails when the
  // target exists, so drop it first.
  remove(new_path);
#endif
  if (rename(old_path, new_path) != 0) {
    snprintf(g_ffmpeg_error, sizeof(g_ffmpeg_error),
             "rename %.2048s -> %.2048s failed: %s", old_path, new_path,
             strerror(errno));
    return -1;
  }
  return 0;
}
