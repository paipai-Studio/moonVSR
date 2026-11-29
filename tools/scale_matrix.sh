#!/usr/bin/env bash
# FR-10 验收：x2 / x4 超分倍率，输出尺寸按倍率计算，输入输出尺寸关系正确
#
# PPM 序列走 GPU CLI（尺寸逐帧断言），视频走全链路管线（verify_video 分辨率断言）：
#   S01 320x180  x2 -> 640x360      S05 1280x720 x4 -> 5120x2880（大尺寸边界）
#   S02 320x180  x4 -> 1280x720     S06 视频端到端 x2
#   S03 321x179  x2 -> 642x358      S07 视频端到端 x4
#   S04 323x181  x4 -> 1292x724     S08/S09 负向 scale=5/0 必须被明确拒绝
#
#   tools/scale_matrix.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERIFY_SIZE="$ROOT/tools/lib/verify_size.py"
BIN="${MOONVSR_BIN:-$ROOT/_build/native/release/build/cmd/main/main.exe}"
if [ ! -x "$BIN" ]; then
  BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"
fi
if [ ! -x "$BIN" ]; then
  echo "moonVSR binary not found. Run: moon build --target native --release" >&2
  exit 1
fi
FIXTURES="$ROOT/fixtures/scale"
SAMPLE="$FIXTURES/sample_320x180.mp4"

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

mkdir -p "$FIXTURES"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gen_ppm() { # dir w h n
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import os
import sys

out, W, H, N = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
os.makedirs(out, exist_ok=True)
row = bytearray(W * 3)
for x in range(W):
    row[x * 3] = (x * 255) // W
    row[x * 3 + 2] = 96
for i in range(N):
    row[2::3] = bytes([(i * 40 + 96) % 256]) * W
    buf = bytearray()
    for y in range(H):
        row[1::3] = bytes([(y * 255) // H]) * W
        buf += row
    with open(os.path.join(out, f"frame_{i:06d}.ppm"), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(buf))
PYEOF
}

sample_ok() {
  local f="$1" err="$WORK/sample_check.err"
  [ -s "$f" ] || return 1
  ffmpeg -v error -i "$f" -f null - 2>"$err" || return 1
  [ -s "$err" ] && return 1
  return 0
}

if sample_ok "$SAMPLE"; then
  echo "[cache] reuse $SAMPLE" >&2
else
  echo "[gen] 320x180 / 30fps / 2s sample -> $SAMPLE"
  rm -f "$SAMPLE"
  ffmpeg -v error -y -f lavfi -i testsrc2=size=320x180:rate=30 -t 2 \
    -pix_fmt yuv420p -c:v libx264 -crf 18 "$SAMPLE" \
    || { rm -f "$SAMPLE"; echo "failed to generate sample" >&2; exit 1; }
fi

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-30s %s\n' "case" "request" "detail"
echo "-----------------------------------------------------------------------------------------------"

run_size_case() { # id desc w h scale
  local id="$1" desc="$2" w="$3" h="$4" scale="$5"
  local in="$WORK/in_$id" out="$WORK/out_$id" log="$WORK/log_$id.txt" detail
  TOTAL=$((TOTAL + 1))
  rm -rf "$in" "$out"
  gen_ppm "$in" "$w" "$h" 4
  if ! "$BIN" upscale --in-dir "$in" --out-dir "$out" --scale "$scale" \
      --sharpen 0.6 --temporal 0.2 > "$log" 2>&1; then
    printf '%-5s %-30s %s\n' "$id" "$desc" "CLI FAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: CLI failed"); cp "$log" "$WORK/fail_$id.log"; return
  fi
  if detail="$(python3 "$VERIFY_SIZE" "$out" "$((w * scale))" "$((h * scale))" 2>&1)"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-30s %s\n' "$id" "$desc" "$detail"
  else
    printf '%-5s %-30s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); cp "$log" "$WORK/fail_$id.log"
  fi
}

run_video_case() { # id desc scale
  local id="$1" desc="$2" scale="$3"
  local out="$WORK/out_$id.mp4" log="$WORK/log_$id.txt" detail
  TOTAL=$((TOTAL + 1))
  if ! "$ROOT/tools/ffmpeg_vsr.sh" "$SAMPLE" "$out" "$scale" 0.6 0.2 > "$log" 2>&1; then
    printf '%-5s %-30s %s\n' "$id" "$desc" "PIPELINE FAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: pipeline failed"); cp "$log" "$WORK/fail_$id.log"; return
  fi
  detail="$(sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -E '\[PASS\] resolution' | head -1 | awk '{$1=$1};1')"
  PASSED=$((PASSED + 1))
  printf '%-5s %-30s %s\n' "$id" "$desc" "${detail:-PASS}"
}

run_neg_case() { # id desc scale
  local id="$1" desc="$2" scale="$3"
  local single="$WORK/in_S01/frame_000000.ppm" log="$WORK/log_$id.txt"
  TOTAL=$((TOTAL + 1))
  if "$BIN" upscale --in "$single" --out "$WORK/neg_$id.ppm" --scale "$scale" > "$log" 2>&1; then
    printf '%-5s %-30s %s\n' "$id" "$desc" "FAIL (accepted)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: scale=$scale accepted")
  elif grep -q "scale must be within 1..4" "$log"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-30s %s\n' "$id" "$desc" "PASS (rejected: scale must be within 1..4)"
  else
    printf '%-5s %-30s %s\n' "$id" "$desc" "FAIL (rejected without expected message)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: rejected without expected message")
  fi
}

run_size_case S01 "320x180 x2 -> 640x360" 320 180 2
run_size_case S02 "320x180 x4 -> 1280x720" 320 180 4
run_size_case S03 "321x179 (odd) x2 -> 642x358" 321 179 2
run_size_case S04 "323x181 (odd) x4 -> 1292x724" 323 181 4
run_size_case S05 "1280x720 x4 -> 5120x2880" 1280 720 4
run_video_case S06 "video end-to-end x2" 2
run_video_case S07 "video end-to-end x4" 4
run_neg_case S08 "negative: scale=5" 5
run_neg_case S09 "negative: scale=0" 0

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-10: PASS  (%d/%d cases: x2/x4 output size == input size x scale)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-10: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
