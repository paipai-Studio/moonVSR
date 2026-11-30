// FR-01/FR-02/FR-05/FR-06: ffmpeg decode + probe bridge.
// Decodes video containers (MP4/MOV/MKV/AVI/WebM) into raw RGB24 frame
// streams piped out of ffmpeg's stdout, and probes video metadata via
// ffprobe. All heavy lifting stays inside ffmpeg/ffmpeg; the bridge is a
// thin popen wrapper so MoonBit's FFI surface stays small.
//
// The decode path opens ffmpeg as
//   ffmpeg -i <input> [-ss ... -to ... or -vf select=...]
//          -f rawvideo -pix_fmt rgb24 -r <fps> pipe:1
// and returns stdout as a blocking pipe. MoonBit reads raw RGB24 chunks of
// exactly width * height * 3 bytes. The callers are responsible for framing.
//
// The probe path shells ffprobe with -of json and returns the full JSON
// blob — MoonBit parses it with its built-in JSON parser.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stdarg.h>
#if defined(_WIN32)
#include <io.h>
#define VSR_POPEN _popen
#define VSR_PCLOSE _pclose
#define VSR_POPEN_MODE "rb"
#else
#define VSR_POPEN popen
#define VSR_PCLOSE pclose
#define VSR_POPEN_MODE "r"
#endif

static char g_bridge_error[1024] = {0};

static void bridge_set_error(const char *fmt, ...) {
    va_list ap;
    int n;
    g_bridge_error[0] = '\0';
    va_start(ap, fmt);
    n = vsnprintf(g_bridge_error, sizeof(g_bridge_error), fmt, ap);
    va_end(ap);
    if (n < 0 || n >= (int)sizeof(g_bridge_error)) {
        g_bridge_error[sizeof(g_bridge_error) - 1] = '\0';
    }
}

int vsr_bridge_last_error(char *buf, int cap) {
    if (buf == NULL || cap <= 0) return 0;
    snprintf(buf, (size_t)cap, "%s", g_bridge_error);
    return (int)strlen(buf);
}

// --- DECODE ---

// Opens ffmpeg with `cmd` as a rawvideo rgb24 pipe-out decoder. Returns a
// popen handle (FILE*) cast to int64_t on success, 0 on failure.
int64_t vsr_decode_open(const char *cmd_data, int cmd_len) {
    if (cmd_data == NULL || cmd_len <= 0 || cmd_len >= 8192) {
        bridge_set_error("invalid decode command (%d bytes)", cmd_len);
        return 0;
    }
    char *cmd = (char *)malloc((size_t)cmd_len + 1);
    if (cmd == NULL) {
        bridge_set_error("out of memory");
        return 0;
    }
    memcpy(cmd, cmd_data, (size_t)cmd_len);
    cmd[cmd_len] = '\0';
    FILE *f = VSR_POPEN(cmd, VSR_POPEN_MODE);
    free(cmd);
    if (f == NULL) {
        bridge_set_error("popen failed for decode command");
        return 0;
    }
    return (int64_t)(intptr_t)f;
}

// Reads up to `cap` bytes from the ffmpeg pipe into `out`. The caller owns
// the buffer; MoonBit-side callers pass the *entire* frame buffer each time
// and slice the result in MoonBit (the slice is owned via Array[Byte], not
// BytesView). Returns the bytes actually read (0 on EOF, -1 on error, -2 on
// invalid handle).
int vsr_decode_read(int64_t handle, unsigned char *out, int cap) {
    FILE *f = (FILE *)(intptr_t)handle;
    if (f == NULL || out == NULL || cap <= 0) {
        bridge_set_error("invalid decode read argument");
        return -2;
    }
    size_t got = fread(out, 1, (size_t)cap, f);
    if (got < (size_t)cap && ferror(f)) {
        bridge_set_error("decode pipe read error");
        return -1;
    }
    return (int)got;
}

// Closes the decode pipe; returns the ffmpeg exit status (0 = success).
int vsr_decode_close(int64_t handle) {
    FILE *f = (FILE *)(intptr_t)handle;
    if (f == NULL) {
        bridge_set_error("invalid decode close argument");
        return -2;
    }
    int rc = VSR_PCLOSE(f);
    if (rc == -1) {
        bridge_set_error("pclose failed for decode");
        return -1;
    }
    return rc;
}

// --- PROBE ---

// Runs `ffprobe <path> -of json ...` and writes the JSON output into the
// caller-provided buffer (cap bytes). Returns the JSON length on success,
// -1 on failure, -2 if the buffer is too small.
int vsr_probe_json(const char *path, int path_len, unsigned char *out, int cap) {
    if (path == NULL || path_len <= 0 || out == NULL || cap <= 0) {
        bridge_set_error("invalid probe argument");
        return -1;
    }
    // Build the ffprobe command. We collect streams, format, and the first
    // 5 frames' side data so the caller can detect HDR mastering display /
    // content light level metadata even when it only lives on frame NALUs
    // (some MOV / MP4 variants).
    char *cmd = (char *)malloc((size_t)path_len + 512);
    if (cmd == NULL) {
        bridge_set_error("out of memory");
        return -1;
    }
    int n = snprintf(cmd, (size_t)path_len + 512,
        "ffprobe -v error -print_format json -show_format -show_streams "
        "-show_frames -select_streams v -read_intervals %%+#5 '%.*s' 2>/dev/null",
        path_len, path);
    if (n < 0 || n >= (int)(path_len + 512)) {
        bridge_set_error("probe command too long");
        free(cmd);
        return -1;
    }
    FILE *f = VSR_POPEN(cmd, VSR_POPEN_MODE);
    free(cmd);
    if (f == NULL) {
        bridge_set_error("ffprobe not available or path invalid");
        return -1;
    }
    int total = 0;
    int rc = 0;
    while (total < cap - 1) {
        size_t got = fread(out + total, 1, (size_t)(cap - 1 - total), f);
        if (got == 0) break;
        total += (int)got;
    }
    out[total] = '\0';
    int exit_status = VSR_PCLOSE(f);
    if (exit_status != 0) {
        // ffmpeg exited non-zero — still return whatever we captured so the
        // caller gets diagnostic context.
        bridge_set_error("ffprobe exited with status %d", exit_status);
        if (total == 0) {
            return -1;
        }
    }
    return total;
}

// --- UTILITY ---
//
// `vsr_ffmpeg_available` lives in ffmpeg_encoder.c (same native-stub unit)
// — this file intentionally does NOT redeclare it, otherwise the MoonBit
// native-stub compiler (which merges all .c into one TU) hits a duplicate
// symbol at link time. `vsr_ffprobe_available` stays here because encoder.c
// has no need for ffprobe.

// Returns 1 when ffprobe is reachable on PATH, 0 otherwise.
int vsr_ffprobe_available(void) {
#if defined(_WIN32)
    int rc = system("where ffprobe >nul 2>nul");
#else
    int rc = system("command -v ffprobe >/dev/null 2>&1");
#endif
    return rc == 0 ? 1 : 0;
}
