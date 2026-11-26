#!/usr/bin/env bash
# FR-30 验收：输出 MP4/MKV，支持 H.264/H.265 编码；常见播放器可正常播放
#
#   E01 H.264 MP4：序列超分 → mp4，ffprobe 断言 codec/分辨率/帧数/像素格式
#   E02 H.265 MP4：codec_name=hevc
#   E03 H.264 MKV：matroska 容器
#   E04 H.265 MKV：hevc in matroska
#   E05 解码往返质量：解码回原尺寸帧，平均像素误差在阈值内（有损编码）
#   E06 播放器兼容代理指标：yuv420p + MP4 faststart（moov 在 mdat 之前）
#   E07 非法 codec 明确拒绝
#   E08 ffmpeg 缺失场景明确报错（PATH 隔离）
#   E09 回归：--out-dir 帧输出不受影响
#   E10 输出行日志记录 codec/fps/帧数
#
#   tools/encode_matrix.sh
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

probe() { # file -> "codec WxH frames pix_fmt"
  ffprobe -v error -select_streams v:0 \
    -show_entries stream=codec_name,width,height,nb_frames,pix_fmt \
    -of csv=p=0 "$1" 2>/dev/null | tr ',' ' '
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

encode_case() { # id out codec expect_codec
  local id="$1" out="$2" codec="$3" expect_codec="$4"
  local log="$WORK/log_$id.txt"
  TOTAL=$((TOTAL + 1))
  if "$BIN" upscale --in-dir "$SEQ/in" --out "$out" --engine cuda \
        --codec "$codec" --fps 24 --quiet > "$log" 2>&1 \
      && grep -q "^output  : .*($codec, 24 fps, 6 frames, " "$log"; then
    local info
    info="$(probe "$out")"
    # ffprobe csv order: codec_name width height pix_fmt nb_frames
    if echo "$info" | grep -qE "^$expect_codec 64 48 yuv420p (6|N/A)$"; then
      report_pass "$id" "$codec -> $(basename "$out")" "PASS ($info)"
    else
      report_fail "$id" "$codec -> $(basename "$out")" "FAIL (probe: ${info:-none})"
    fi
  else
    report_fail "$id" "$codec -> $(basename "$out")" "FAIL ($(tail -1 "$log"))"
  fi
}

# E01-E04: codec/container matrix
encode_case E01 "$WORK/a.mp4" h264 h264
encode_case E02 "$WORK/b.mp4" h265 hevc
encode_case E03 "$WORK/c.mkv" h264 h264
encode_case E04 "$WORK/d.mkv" h265 hevc
# container check for the mkv cases (ffprobe reports format_name)
TOTAL=$((TOTAL + 1))
FMTS="$(ffprobe -v error -show_entries format=format_name -of default=noprint_wrappers=1:nokey=1 "$WORK/c.mkv" 2>/dev/null)"
if echo "$FMTS" | grep -q matroska; then
  report_pass E03b "mkv container is matroska" "PASS ($FMTS)"
else
  report_fail E03b "mkv container is matroska" "FAIL ($FMTS)"
fi

# E05: decode roundtrip quality (lossy by design; mean abs error must stay low)
# Baseline = the native super-resolved frames (--out-dir), same pipeline.
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/frames_ref"
"$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/frames_ref" --engine cuda --quiet > /dev/null 2>&1
ffmpeg -y -loglevel error -i "$WORK/a.mp4" -f rawvideo -pix_fmt rgb24 "$WORK/dec.raw" 2>/dev/null
python3 - "$WORK/frames_ref" "$WORK/dec.raw" <<'PYEOF' && E05=PASS || E05=FAIL
import sys, os
d = sys.argv[1]
raw = open(sys.argv[2], "rb").read()
W, H, n = 64, 48, 6
frame_bytes = W * H * 3
if len(raw) != frame_bytes * n:
    print("decode size mismatch", len(raw))
    sys.exit(1)
worst_mean = 0.0
for i in range(n):
    with open(os.path.join(d, "f_%03d.ppm" % i), "rb") as f:
        data = f.read()
    # PPM header: P6 <W> <H> <maxval> <single whitespace> <binary payload>
    parts = []
    j = 0
    while len(parts) < 4:
        while data[j:j+1].isspace():
            j += 1
        k = j
        while not data[k:k+1].isspace():
            k += 1
        parts.append(data[j:k])
        j = k
    while data[j:j+1].isspace():
        j += 1
    src = data[j:j + frame_bytes]
    if len(src) != frame_bytes:
        print("baseline frame size mismatch", len(src))
        sys.exit(1)
    diffs = []
    for p in range(W * H):
        for c in range(3):
            diffs.append(abs(src[p * 3 + c] - raw[i * frame_bytes + p * 3 + c]))
    mean = sum(diffs) / len(diffs)
    worst_mean = max(worst_mean, mean)
print("worst frame mean abs error: %.2f/255" % worst_mean)
sys.exit(0 if worst_mean <= 8.0 else 1)
PYEOF
if [ "$E05" = "PASS" ]; then
  report_pass E05 "decode roundtrip quality" "PASS (mean abs error <= 8/255)"
else
  report_fail E05 "decode roundtrip quality" "FAIL"
fi

# E06: player-compatibility proxy: yuv420p + faststart (moov before mdat)
TOTAL=$((TOTAL + 1))
if python3 - "$WORK/a.mp4" <<'PYEOF'
import sys
data = open(sys.argv[1], "rb").read()
moov = data.find(b"moov")
mdat = data.find(b"mdat")
sys.exit(0 if (0 < moov < mdat) else 1)
PYEOF
then
  report_pass E06 "mp4 faststart (moov before mdat)" "PASS"
else
  report_fail E06 "mp4 faststart (moov before mdat)" "FAIL"
fi

# E07: invalid codec rejected explicitly
TOTAL=$((TOTAL + 1))
LOG="$WORK/e07.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out "$WORK/e07.mp4" --codec h266 > "$LOG" 2>&1; then
  report_fail E07 "invalid codec rejected" "FAIL (accepted)"
elif grep -q "unknown codec: h266" "$LOG"; then
  report_pass E07 "invalid codec rejected" "PASS (explicit error)"
else
  report_fail E07 "invalid codec rejected" "FAIL (wrong rejection: $(tail -1 "$LOG"))"
fi

# E08: missing ffmpeg is reported clearly (PATH isolated)
TOTAL=$((TOTAL + 1))
LOG="$WORK/e08.txt"
if PATH=/nonexistent "$BIN" upscale --in-dir "$SEQ/in" --out "$WORK/e08.mp4" \
      --engine cpu > "$LOG" 2>&1; then
  report_fail E08 "missing ffmpeg reported" "FAIL (succeeded without ffmpeg)"
elif grep -q "ffmpeg was not found on PATH" "$LOG"; then
  report_pass E08 "missing ffmpeg reported" "PASS (explicit error)"
else
  report_fail E08 "missing ffmpeg reported" "FAIL (wrong rejection: $(tail -1 "$LOG"))"
fi

# E09: regression - --out-dir frame output is untouched
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/frames"
LOG="$WORK/e09.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/frames" --engine cuda --quiet > "$LOG" 2>&1 \
    && [ "$(ls "$WORK/frames" | wc -l)" -eq 6 ] \
    && python3 "$ROOT/tools/lib/verify_size.py" "$WORK/frames/f_005.ppm" 64 48 > /dev/null 2>&1; then
  report_pass E09 "frame output regression" "PASS (6 frames, 64x48)"
else
  report_fail E09 "frame output regression" "FAIL ($(tail -1 "$LOG"))"
fi

# E10: output line records codec/fps/frame count (+ FR-31 quality info)
TOTAL=$((TOTAL + 1))
LOG="$WORK/log_E01.txt"
if grep -q "^output  : .*a\.mp4 (h264, 24 fps, 6 frames, encoder default quality yuv420p, no audio)$" "$LOG"; then
  report_pass E10 "output line records codec/fps/frames" "PASS"
else
  report_fail E10 "output line records codec/fps/frames" "FAIL ($(grep '^output' "$LOG"))"
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-30: PASS  (%d/%d cases: MP4/MKV H.264/H.265 output decodable by common players)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-30: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
