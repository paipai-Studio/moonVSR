#!/usr/bin/env bash
# FR-03 验收：YUV / RGB 原始帧序列输入
#
# 生成 10 帧已知图案（帧序号块 + 9 个纯色块），转成 8 种 raw 格式，
# 用 moonVSR 原生 raw 读取 + 超分输出 PPM，然后校验：
#   - 帧序正确（每帧左上角的帧号编码与输出帧序号一致）
#   - 无颜色偏移（红/绿/蓝等色块通道正确；黑/白块验证 limited range）
#
#   tools/raw_matrix.sh
#   tools/raw_matrix.sh --limit 3     # 只处理前 3 帧（调试）
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$ROOT/_build/native/release/build/cmd/main/main.exe"
[ -x "$BIN" ] || BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"
LIMIT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --limit) LIMIT="$2"; shift 2 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

VERIFY_RAW="$ROOT/tools/lib/verify_raw_frames.py"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/ref"
strip_color() { sed 's/\x1b\[[0-9;]*m//g'; }

W=320
H=180
N=10
[ "$LIMIT" -gt 0 ] 2>/dev/null && N="$LIMIT"

echo "[gen] ${N} reference frames (${W}x${H}) ..."
python3 - "$WORK/ref" "$W" "$H" "$N" <<'PY'
import sys, os
out, W, H, N = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
BX = [50, 140, 230]
BY = [10, 70, 130]
S = 40
GRID = [
    [(255, 0, 0), (0, 255, 0), (0, 0, 255)],
    [(0, 255, 255), (255, 0, 255), (255, 255, 0)],
    [(255, 255, 255), (128, 128, 128), (0, 0, 0)],
]
for i in range(N):
    buf = bytearray()
    for y in range(H):
        for x in range(W):
            col = (32, 32, 32)
            if 10 <= x < 26 and 10 <= y < 26:
                v = 20 + i * 16
                col = (v, v, v)
            else:
                for r in range(3):
                    for c in range(3):
                        if BX[c] <= x < BX[c] + S and BY[r] <= y < BY[r] + S:
                            col = GRID[r][c]
            buf += bytes(col)
    with open(os.path.join(out, f"ref_{i:06d}.ppm"), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(buf))
PY

FORMATS="rgb24 bgr24 rgba bgra yuv420p yuv422p yuv444p nv12"
TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-9s %-8s %-9s %-9s %s\n' "format" "frames" "order" "colors" "detail"
echo "----------------------------------------------------------------"

for fmt in $FORMATS; do
  TOTAL=$((TOTAL + 1))
  extra=()
  case "$fmt" in
    yuv*) extra=(-color_range tv -colorspace bt470bg) ;;
    nv12) extra=(-color_range tv -colorspace bt470bg) ;;
  esac
  if ! ffmpeg -v error -y -i "$WORK/ref/ref_%06d.ppm" -pix_fmt "$fmt" "${extra[@]}" \
      -f rawvideo "$WORK/in_$fmt.raw"; then
    printf '%-9s %s\n' "$fmt" "GEN FAILED"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$fmt:generate"); continue
  fi

  outdir="$WORK/out_$fmt"
  mkdir -p "$outdir"
  if ! "$BIN" upscale --in-raw "$WORK/in_$fmt.raw" --raw-format "$fmt" \
      --width "$W" --height "$H" --out-dir "$outdir" --scale 2 --sharpen 0.6 \
      > "$WORK/pipe_$fmt.log" 2>&1; then
    printf '%-9s %s\n' "$fmt" "UPSCALE FAILED"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$fmt:upscale"); continue
  fi

  if result="$(python3 "$VERIFY_RAW" "$outdir" "$fmt" "$N" 2>&1)"; then
    rc=0
  else
    rc=$?
  fi

  if [ "$rc" -eq 0 ]; then
    PASSED=$((PASSED + 1))
    printf '%-9s %-8s %-9s %-9s %s\n' "$fmt" "$N" "ok" "ok" "${result#PASS }"
  else
    FAILED=$((FAILED + 1))
    FAIL_LIST+=("$fmt: $result")
    printf '%-9s %-8s %-9s %-9s %s\n' "$fmt" "$N" "-" "-" "$result"
  fi
done

# 负向用例：把 rgb24 数据按 bgr24 解码（红蓝互换），校验器必须报颜色错误
echo "----------------------------------------------------------------"
TOTAL=$((TOTAL + 1))
negdir="$WORK/neg_swap"
mkdir -p "$negdir"
"$BIN" upscale --in-raw "$WORK/in_rgb24.raw" --raw-format bgr24 \
  --width "$W" --height "$H" --out-dir "$negdir" --scale 2 --sharpen 0.6 \
  > "$WORK/neg_pipe.log" 2>&1
if python3 "$VERIFY_RAW" "$negdir" rgb24 "$N" > "$WORK/neg.log" 2>&1; then
  FAILED=$((FAILED + 1))
  FAIL_LIST+=("negative: channel swap was NOT detected")
  printf '\033[31m[FAIL]\033[0m negative  channel swap not detected\n'
else
  PASSED=$((PASSED + 1))
  printf '\033[32m[PASS]\033[0m negative  swap detected: %s\n' "$(cat "$WORK/neg.log")"
fi

if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-03: PASS  (%d/%d cases: 8 raw formats order+colour ok, swap detected)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-03: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi