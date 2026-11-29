#!/usr/bin/env bash
# FR-05 验收：指定时间区间 / 帧范围处理，起止帧准确（误差 ≤ 1 帧）
#
# 源视频共 300 帧（30fps / 320x180），每帧左上角用 12 个黑白块编码帧号
# （低位在前，8x8 块 + 2px 间隔，起点 (8,8)，支持帧号 < 4096）。黑白在
# limited range 往返中是精确锚点，编解码量化误差不会翻转位判定（此前用
# 灰度值直接编码帧号，RGB→YUV→RGB 往返有 ±1~3 误差，导致帧号误读）。
# 每个用例处理后回读输出片段的首末帧号，断言与请求的起止帧完全一致（实测误差 0）。
#
#   tools/range_matrix.sh
#   tools/range_matrix.sh --frames 300   # 调整源帧数（调试）
#   tools/range_matrix.sh --regen        # 忽略缓存，强制重新生成源视频
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SAMPLES="$ROOT/fixtures/range"
VERIFY_RANGE="$ROOT/tools/lib/verify_range.py"
TOTAL_FRAMES=300
REGEN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --frames) TOTAL_FRAMES="$2"; shift 2 ;;
    --regen) REGEN=1; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

mkdir -p "$SAMPLES"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

SRC="$SAMPLES/sample_frames.mp4"
W=320
H=180
FPS=30

src_matches() {
  [ -s "$SRC" ] || return 1
  local n w h
  n="$(ffprobe -v error -select_streams v:0 -count_frames \
    -show_entries stream=nb_read_frames -of default=nw=1:nk=1 "$SRC" 2>/dev/null | head -1)"
  [ "$n" = "$TOTAL_FRAMES" ] || return 1
  w="$(ffprobe -v error -select_streams v:0 -show_entries stream=width \
    -of default=nw=1:nk=1 "$SRC" 2>/dev/null | head -1)"
  [ "$w" = "$W" ] || return 1
  h="$(ffprobe -v error -select_streams v:0 -show_entries stream=height \
    -of default=nw=1:nk=1 "$SRC" 2>/dev/null | head -1)"
  [ "$h" = "$H" ] || return 1
  return 0
}

if [ "$REGEN" = "0" ] && src_matches; then
  echo "[cache] reuse $SRC ($TOTAL_FRAMES frames, ${W}x${H})"
else
  echo "[gen] ${TOTAL_FRAMES} frames with index markers -> $SRC"
  rm -f "$SRC"
  mkdir -p "$WORK/ref"
  python3 - "$WORK/ref" "$W" "$H" "$TOTAL_FRAMES" <<'PYEOF'
import os
import sys

out, W, H, N = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
base = bytearray()
for y in range(H):
    for x in range(W):
        base += bytes(((x * 255) // W, (y * 255) // H, 96))
for i in range(N):
    buf = bytearray(base)
    for b in range(12):
        v = 255 if (i >> b) & 1 else 0
        x0 = 8 + b * 10
        for y in range(8, 16):
            for x in range(x0, x0 + 8):
                k = (y * W + x) * 3
                buf[k] = buf[k + 1] = buf[k + 2] = v
    with open(os.path.join(out, f"ref_{i:06d}.ppm"), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(buf))
PYEOF
  ffmpeg -v error -y -framerate "$FPS" -i "$WORK/ref/ref_%06d.ppm" \
    -fps_mode passthrough -c:v libx264 -crf 0 -pix_fmt yuv420p "$SRC" \
    || { rm -f "$SRC"; echo "failed to encode source video" >&2; exit 1; }
fi

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-38s %-8s %-7s %-7s %s\n' "case" "request" "frames" "first" "last" "detail"
echo "-----------------------------------------------------------------------------------------"

run_case() {
  local id="$1" desc="$2" expect_n="$3" expect_first="$4" expect_last="$5"
  shift 5
  local out="$WORK/out_$id.mp4" log="$WORK/pipe_$id.log"
  TOTAL=$((TOTAL + 1))

  if ! "$ROOT/tools/ffmpeg_vsr.sh" "$SRC" "$out" 2 0.6 0 "$@" > "$log" 2>&1; then
    printf '%-5s %-38s %-8s %-7s %-7s %s\n' "$id" "$desc" "?" "?" "?" "PIPELINE FAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: pipeline"); cp "$log" "$WORK/fail_$id.log"; return
  fi

  local detail rc
  if detail="$(python3 "$VERIFY_RANGE" "$out" "$expect_first" "$expect_last" 2>&1)"; then
    rc=0
  else
    rc=$?
  fi

  if [ "$rc" -eq 0 ]; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-38s %-8s %-7s %-7s %s\n' "$id" "$desc" "$expect_n" "$expect_first" "$expect_last" "PASS(0 err)"
  else
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail")
    printf '%-5s %-38s %-8s %-7s %-7s %s\n' "$id" "$desc" "$expect_n" "$expect_first" "$expect_last" "$detail"
  fi
}

run_case R01 "--start-frame 30 --end-frame 59" 30 30 59 --start-frame 30 --end-frame 59
run_case R02 "--start-frame 0 --end-frame 0" 1 0 0 --start-frame 0 --end-frame 0
run_case R03 "--start 1.0 --end 2.0" 30 30 59 --start 1.0 --end 2.0
run_case R04 "--start 2.5 --end 3.0" 15 75 89 --start 2.5 --end 3.0
run_case R05 "--start-frame 290 --end-frame 299" 10 290 299 --start-frame 290 --end-frame 299
run_case R06 "--start-frame 250 --end-frame 400" 50 250 299 --start-frame 250 --end-frame 400
run_case R07 "--end 0.5" 15 0 14 --end 0.5

# 负向：起止倒置必须被拒绝
echo "-----------------------------------------------------------------------------------------"
TOTAL=$((TOTAL + 1))
if "$ROOT/tools/ffmpeg_vsr.sh" "$SRC" "$WORK/out_bad.mp4" 2 0.6 0 \
    --start-frame 100 --end-frame 50 > "$WORK/bad.log" 2>&1; then
  FAILED=$((FAILED + 1))
  FAIL_LIST+=("R08: reversed range was accepted")
  printf '%-5s %-38s %s\n' "R08" "--start-frame 100 --end-frame 50" "FAIL (accepted)"
else
  PASSED=$((PASSED + 1))
  printf '%-5s %-38s %s\n' "R08" "--start-frame 100 --end-frame 50" "PASS (rejected)"
fi

echo "-----------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-05: PASS  (%d/%d cases: start/end frame exact, error 0 <= 1 frame)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-05: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi