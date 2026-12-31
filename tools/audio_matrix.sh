#!/usr/bin/env bash
# FR-32 验收：输出仅视频或带音轨视频；音画同步，音轨可选
#
#   A01 仅视频回归：无 --audio → 输出只有 video 流（音轨可选）
#   A02 带音轨端到端：--audio → video(h264) + audio(aac) 双流
#   A03 音画同步：等长音频下视频/音频流时长差 <= 0.2s
#   A04 -shortest 截断：音频长于视频 → 输出时长 = 视频时长
#   A05 MKV 容器音轨：matroska + aac
#   A06 音频文件缺失明确报错
#   A07 帧模式误用 --audio 明确拒绝
#   A08 输出行记录音轨信息（audio aac / no audio）
#   A09 H.265 + 音轨组合（codec 与音轨正交）
#
#   tools/audio_matrix.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${MOONVSR_BIN:-$ROOT/_build/native/release/build/cmd/main/main.exe}"
if [ ! -x "$BIN" ]; then
  BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"
fi
if [ ! -x "$BIN" ]; then
  echo "moonVSR binary not found. Run: moon build --target native" >&2
  exit 1
fi
command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v ffprobe >/dev/null || { echo "ffprobe is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gen_frames() { # dir count w h
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import sys, os
d, n, W, H = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
os.makedirs(d, exist_ok=True)
for i in range(n):
    data = bytearray()
    for y in range(H):
        for x in range(W):
            data += bytes([(x * 8 + i * 40) % 256, (y * 10) % 256, (x * y + i * 15) % 256])
    with open(os.path.join(d, "f_%03d.ppm" % i), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(data))
PYEOF
}

stream_types() { # file -> space-separated codec_type list
  ffprobe -v error -show_entries stream=codec_type -of default=noprint_wrappers=1:nokey=1 "$1" 2>/dev/null | tr '\n' ' '
}
stream_duration() { # file type -> duration (seconds)
  ffprobe -v error -select_streams "$2" -show_entries stream=duration \
    -of default=noprint_wrappers=1:nokey=1 "$1" 2>/dev/null | head -1
}

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-46s %s\n' "case" "request" "detail"
echo "-----------------------------------------------------------------------------------------------"

report_pass() { PASSED=$((PASSED + 1)); printf '%-5s %-46s %s\n' "$1" "$2" "$3"; }
report_fail() { FAILED=$((FAILED + 1)); FAIL_LIST+=("$1: $3"); printf '%-5s %-46s %s\n' "$1" "$2" "$3"; }

SEQ="$WORK/clip"
gen_frames "$SEQ/in" 6 32 24
# video = 6 frames @ 24 fps = 0.25 s
ffmpeg -y -loglevel error -f lavfi -i sine=frequency=440:duration=0.25 "$WORK/sync.aac"
ffmpeg -y -loglevel error -f lavfi -i sine=frequency=440:duration=2 "$WORK/long.aac"

# A01: video-only regression (no --audio)
TOTAL=$((TOTAL + 1))
LOG="$WORK/a01.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out "$WORK/plain.mp4" --engine cuda --quiet > "$LOG" 2>&1 \
    && [ "$(stream_types "$WORK/plain.mp4")" = "video " ]; then
  report_pass A01 "video-only output without --audio" "PASS (single video stream)"
else
  report_fail A01 "video-only output without --audio" "FAIL ($(tail -1 "$LOG"))"
fi

# A02: audio mux end to end
TOTAL=$((TOTAL + 1))
LOG="$WORK/a02.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out "$WORK/aud.mp4" --engine cuda \
      --audio "$WORK/sync.aac" --quiet > "$LOG" 2>&1; then
  T="$(stream_types "$WORK/aud.mp4")"
  # 流顺序无语义契约（map 出现顺序决定容器 track 顺序，跨 ffmpeg 版本可能
  # 不同）——排序后比较，同时保留"恰好一条 video + 一条 audio"的强度。
  T_SORTED="$(echo "$T" | tr ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' ')"
  AAC="$(ffprobe -v error -select_streams a -show_entries stream=codec_name -of default=noprint_wrappers=1:nokey=1 "$WORK/aud.mp4" 2>/dev/null)"
  if [ "$T_SORTED" = "audio video " ] && [ "$AAC" = "aac" ]; then
    report_pass A02 "audio track muxed as aac" "PASS (video + aac)"
  else
    report_fail A02 "audio track muxed as aac" "FAIL (streams: $T, audio codec: $AAC)"
  fi
else
  report_fail A02 "audio track muxed as aac" "FAIL ($(tail -1 "$LOG"))"
fi

# A03: audio/video sync with an equal-length track
TOTAL=$((TOTAL + 1))
VD="$(stream_duration "$WORK/aud.mp4" v)"
AD="$(stream_duration "$WORK/aud.mp4" a)"
if [ -n "$VD" ] && [ -n "$AD" ] \
    && python3 -c "
v, a = float('$VD'), float('$AD')
exit(0 if abs(v - a) <= 0.2 else 1)"; then
  report_pass A03 "audio/video in sync" "PASS (v=${VD}s a=${AD}s)"
else
  report_fail A03 "audio/video in sync" "FAIL (v=${VD:-none}s a=${AD:-none}s)"
fi

# A04: -shortest clips the longer audio stream
TOTAL=$((TOTAL + 1))
LOG="$WORK/a04.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out "$WORK/trunc.mp4" --engine cuda \
      --audio "$WORK/long.aac" --quiet > "$LOG" 2>&1; then
  D="$(ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 "$WORK/trunc.mp4" 2>/dev/null)"
  if [ -n "$D" ] && python3 -c "exit(0 if float('$D') <= 0.45 else 1)"; then
    report_pass A04 "-shortest clips to video duration" "PASS (duration=${D}s)"
  else
    report_fail A04 "-shortest clips to video duration" "FAIL (duration=${D:-none}s)"
  fi
else
  report_fail A04 "-shortest clips to video duration" "FAIL ($(tail -1 "$LOG"))"
fi

# A05: mkv container with an audio track
TOTAL=$((TOTAL + 1))
LOG="$WORK/a05.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out "$WORK/aud.mkv" --engine cuda \
      --audio "$WORK/sync.aac" --quiet > "$LOG" 2>&1; then
  T="$(stream_types "$WORK/aud.mkv")"
  T_SORTED="$(echo "$T" | tr ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' ')"
  if [ "$T_SORTED" = "audio video " ]; then
    report_pass A05 "mkv container with audio" "PASS (video + aac)"
  else
    report_fail A05 "mkv container with audio" "FAIL (streams: $T)"
  fi
else
  report_fail A05 "mkv container with audio" "FAIL ($(tail -1 "$LOG"))"
fi

# A06: missing audio file rejected explicitly
TOTAL=$((TOTAL + 1))
LOG="$WORK/a06.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out "$WORK/a06.mp4" --engine cuda \
      --audio "$WORK/missing.aac" > "$LOG" 2>&1; then
  report_fail A06 "missing audio file rejected" "FAIL (accepted)"
elif grep -q "audio file not found" "$LOG"; then
  report_pass A06 "missing audio file rejected" "PASS (explicit error)"
else
  report_fail A06 "missing audio file rejected" "FAIL (wrong rejection: $(tail -1 "$LOG"))"
fi

# A07: --audio with frame output rejected explicitly
TOTAL=$((TOTAL + 1))
LOG="$WORK/a07.txt"
rm -rf "$WORK/a07_out"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/a07_out" --audio "$WORK/sync.aac" > "$LOG" 2>&1; then
  report_fail A07 "frame-mode --audio rejected" "FAIL (accepted)"
elif grep -q -- "--audio applies to video output" "$LOG"; then
  report_pass A07 "frame-mode --audio rejected" "PASS (explicit error)"
else
  report_fail A07 "frame-mode --audio rejected" "FAIL (wrong rejection)"
fi

# A08: output line records the audio state
TOTAL=$((TOTAL + 1))
LOG="$WORK/a02.txt"
if grep -q "^output  : .*aud\.mp4 (h264, 24 fps, 6 frames, encoder default quality yuv420p, audio aac)$" "$LOG"; then
  report_pass A08 "output line records audio state" "PASS (audio aac)"
else
  report_fail A08 "output line records audio state" "FAIL ($(grep '^output' "$LOG"))"
fi

# A09: h265 + audio combination (codec and audio track are orthogonal)
TOTAL=$((TOTAL + 1))
LOG="$WORK/a09.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out "$WORK/a09.mkv" --engine cuda \
      --codec h265 --audio "$WORK/sync.aac" --quiet > "$LOG" 2>&1; then
  VC="$(ffprobe -v error -select_streams v -show_entries stream=codec_name -of default=noprint_wrappers=1:nokey=1 "$WORK/a09.mkv" 2>/dev/null)"
  AC="$(ffprobe -v error -select_streams a -show_entries stream=codec_name -of default=noprint_wrappers=1:nokey=1 "$WORK/a09.mkv" 2>/dev/null)"
  if [ "$VC" = "hevc" ] && [ "$AC" = "aac" ]; then
    report_pass A09 "h265 + audio combination" "PASS (hevc + aac)"
  else
    report_fail A09 "h265 + audio combination" "FAIL (v=$VC a=$AC)"
  fi
else
  report_fail A09 "h265 + audio combination" "FAIL ($(tail -1 "$LOG"))"
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-32: PASS  (%d/%d cases: video-only or audio-muxed output with sync)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-32: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
