#!/usr/bin/env bash
# FR-14 验收：ROI 区域超分——仅处理指定区域，ROI 外保持原始内容，边界自然
#
#   R01 ROI 基本功能：64x36 roi=8,6,24,16 x2 → 输出全帧 128x72（尺寸不变）
#   R02 ROI 外画面 == bilinear 参考实现（未增强内容逐像素吻合）
#   R03 ROI 内画面 == 全帧超分对应区域（ROI 模式不改变 ROI 内输出，maxdiff=0）
#   R04 边界自然：线性渐变图 ROI 边界在内全图梯度连续（max 相邻差 ≤ 8）
#   R05 负向：越界 / 零宽 / 格式错误的 --roi 必须被明确拒绝
#   R06 ROI + tile 组合：roi+tile=32 输出与 roi 整块输出逐帧 md5 一致
#   R07 ROI + 时序：temporal=0.4 window=3 两帧序列跑通且时序真实生效
#   R08 视频端到端 --roi（ffmpeg_vsr.sh 全链路 + verify_video 断言）
#   R09 配置绑定：config 文件 roi 键 + config-out 复现（md5 一致）
#
#   tools/roi_matrix.sh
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
FIXTURES="$ROOT/fixtures/roi"
SAMPLE="$FIXTURES/sample_320x180.mp4"

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }
command -v md5sum >/dev/null || { echo "md5sum is required" >&2; exit 2; }

mkdir -p "$FIXTURES"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gen_ppm() { # dir w h n（帧号编码进图案，保证帧间有运动）
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import os
import sys

out, W, H, N = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
os.makedirs(out, exist_ok=True)
header = b"P6\n%d %d\n255\n" % (W, H)
for i in range(N):
    row = bytearray(W * 3)
    for x in range(W):
        row[x * 3] = (x * 3 + i * 24) % 256
        row[x * 3 + 2] = 128 + ((x // 8 + i) % 2) * 60
    body = bytearray()
    for y in range(H):
        row[1::3] = bytes([(y * 7 + i * 12) % 256]) * W
        body += row
    with open(os.path.join(out, f"frame_{i:06d}.ppm"), "wb") as f:
        f.write(header + bytes(body))
PYEOF
}

gen_gradient() { # dir w h（线性渐变，无高频；供边界检测）
  python3 - "$1" "$2" "$3" <<'PYEOF'
import os
import sys

out, W, H = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
os.makedirs(out, exist_ok=True)
header = b"P6\n%d %d\n255\n" % (W, H)
body = bytearray()
for y in range(H):
    row = bytearray(W * 3)
    for x in range(W):
        row[x * 3] = x * 255 // W
        row[x * 3 + 1] = y * 255 // H
        row[x * 3 + 2] = (x + y) * 255 // (W + H)
    body += row
with open(os.path.join(out, "frame_000000.ppm"), "wb") as f:
    f.write(header + bytes(body))
PYEOF
}

md5_file() { md5sum "$1" | cut -d' ' -f1; }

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

IN="$WORK/in"
gen_ppm "$IN" 64 36 2
IN_GRAD="$WORK/in_grad"
gen_gradient "$IN_GRAD" 96 64

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-46s %s\n' "case" "assertion" "detail"
echo "--------------------------------------------------------------------------------------------------------"

# R01: ROI 基本功能（全帧尺寸不变）
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/out_R01"
if "$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_R01" --scale 2 --sharpen 0.5 \
    --roi 8,6,24,16 --quiet > "$WORK/log_R01.txt" 2>&1 \
  && detail="$(python3 "$VERIFY_SIZE" "$WORK/out_R01" 128 72 2>&1)"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "R01" "roi=8,6,24,16 x2 -> full 128x72" "$detail"
else
  printf '%-5s %-46s %s\n' "R01" "roi=8,6,24,16 x2 -> full 128x72" "FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("R01: roi run failed")
fi

# R02: ROI 外 == bilinear 参考；R03: ROI 内 == 全帧超分对应区域
rm -rf "$WORK/out_R03w"
"$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_R03w" --scale 2 --sharpen 0.5 --quiet \
  > "$WORK/log_R03w.txt" 2>&1 || true
R23_DETAIL="$(python3 - "$IN/frame_000000.ppm" "$WORK/out_R01/frame_000000.ppm" \
  "$WORK/out_R03w/frame_000000.ppm" <<'PYEOF'
import math
import os
import sys

sys.path.insert(0, os.path.join(os.getcwd(), "tools", "lib"))
from verify_range import read_ppm

in_w, in_h, src = read_ppm(sys.argv[1])
out_w, out_h, out_px = read_ppm(sys.argv[2])
wh_w, wh_h, wh_px = read_ppm(sys.argv[3])
rx, ry, rw, rh, scale = 8, 6, 24, 16, 2
ox0, oy0 = rx * scale, ry * scale
ox1, oy1 = (rx + rw) * scale, (ry + rh) * scale

def chan(img, w, x, y):
    i = (y * w + x) * 3
    return img[i], img[i + 1], img[i + 2]

max_bilinear = 0
max_roi = 0
for y in range(out_h):
    for x in range(out_w):
        if ox0 <= x < ox1 and oy0 <= y < oy1:
            continue
        cx = (x + 0.5) / scale - 0.5
        cy = (y + 0.5) / scale - 0.5
        x0 = math.floor(cx)
        y0 = math.floor(cy)
        fx = cx - x0
        fy = cy - y0
        x0c = min(max(x0, 0), in_w - 1)
        x1c = min(max(x0 + 1, 0), in_w - 1)
        y0c = min(max(y0, 0), in_h - 1)
        y1c = min(max(y0 + 1, 0), in_h - 1)
        for c in range(3):
            p00 = src[(y0c * in_w + x0c) * 3 + c]
            p10 = src[(y0c * in_w + x1c) * 3 + c]
            p01 = src[(y1c * in_w + x0c) * 3 + c]
            p11 = src[(y1c * in_w + x1c) * 3 + c]
            v = (p00 * (1 - fx) * (1 - fy) + p10 * fx * (1 - fy)
                 + p01 * (1 - fx) * fy + p11 * fx * fy)
            q = min(max(int(v + 0.5), 0), 255)
            i = (y * out_w + x) * 3
            d = abs(q - out_px[i + c])
            if d > max_bilinear:
                max_bilinear = d
for y in range(oy0, oy1):
    for x in range(ox0, ox1):
        a = chan(out_px, out_w, x, y)
        b = chan(wh_px, wh_w, x, y)
        for c in range(3):
            d = abs(a[c] - b[c])
            if d > max_roi:
                max_roi = d
ok = max_bilinear <= 2 and max_roi == 0
if ok:
    print(f"PASS complement==bilinear(maxdiff={max_bilinear}) roi==whole-frame(maxdiff={max_roi})")
else:
    print(f"FAIL complement maxdiff={max_bilinear} (>2) roi maxdiff={max_roi} (!=0)")
    raise SystemExit(1)
PYEOF
)"
TOTAL=$((TOTAL + 1))
if [[ "$R23_DETAIL" == PASS* ]]; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "R02" "complement == bilinear reference" "$R23_DETAIL"
else
  printf '%-5s %-46s %s\n' "R02" "complement == bilinear reference" "$R23_DETAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("R02: complement mismatch")
fi
TOTAL=$((TOTAL + 1))
if [[ "$R23_DETAIL" == PASS* ]]; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "R03" "roi interior == whole-frame run" "$R23_DETAIL"
else
  printf '%-5s %-46s %s\n' "R03" "roi interior == whole-frame run" "$R23_DETAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("R03: roi interior mismatch")
fi

# R04: 渐变图边界自然（ROI 边界在内全图梯度连续）
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/out_R04"
if "$BIN" upscale --in-dir "$IN_GRAD" --out-dir "$WORK/out_R04" --scale 2 --model fast \
    --roi 24,16,48,32 --quiet > "$WORK/log_R04.txt" 2>&1; then
  DETAIL="$(python3 - "$WORK/out_R04/frame_000000.ppm" <<'PYEOF'
import os
import sys

sys.path.insert(0, os.path.join(os.getcwd(), "tools", "lib"))
import numpy as np
from verify_range import read_ppm

w, h, px = read_ppm(sys.argv[1])
img = np.frombuffer(px, dtype=np.uint8).reshape(h, w, 3).astype(np.int16)
dh = int(np.abs(np.diff(img, axis=1)).max())
dv = int(np.abs(np.diff(img, axis=0)).max())
limit = 8
if max(dh, dv) <= limit:
    print(f"PASS gradient continuity (max adjacent diff h={dh} v={dv} <= {limit}, ROI edges included)")
else:
    print(f"FAIL seam detected: max adjacent diff h={dh} v={dv} > {limit}")
    raise SystemExit(1)
PYEOF
)"
  if [[ "$DETAIL" == PASS* ]]; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "R04" "gradient ROI edge continuity (tile fast)" "$DETAIL"
  else
    printf '%-5s %-46s %s\n' "R04" "gradient ROI edge continuity (tile fast)" "$DETAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("R04: ROI edge seam detected")
  fi
else
  printf '%-5s %-46s %s\n' "R04" "gradient ROI edge continuity (tile fast)" "CLI FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("R04: gradient roi run failed")
fi

# R05: 负向拒绝
run_neg_case() { # id desc args...
  local id="$1" desc="$2"
  shift 2
  local log="$WORK/log_neg_$id.txt"
  TOTAL=$((TOTAL + 1))
  if "$BIN" upscale --in "$IN/frame_000000.ppm" --out "$WORK/neg_$id.ppm" \
      --scale 2 "$@" > "$log" 2>&1; then
    printf '%-5s %-46s %s\n' "$id" "$desc" "FAIL (accepted)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: accepted")
  elif grep -qE 'roi must be' "$log"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "$id" "$desc" "PASS (rejected: $(grep -oE 'roi must be [^(]*' "$log" | head -1))"
  else
    printf '%-5s %-46s %s\n' "$id" "$desc" "FAIL (unexpected rejection)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: unexpected rejection message")
  fi
}
run_neg_case R05a "negative: roi out of bounds" --roi 100,0,8,8
run_neg_case R05b "negative: roi zero width" --roi 0,0,0,8
printf '8,8,32\n' > /dev/null
"$BIN" upscale --in "$IN/frame_000000.ppm" --out "$WORK/neg_R05c.ppm" --scale 2 --roi 8,8,32 \
  > "$WORK/log_neg_R05c.txt" 2>&1 && RC=0 || RC=$?
TOTAL=$((TOTAL + 1))
if [ "$RC" -ne 0 ] && grep -q 'roi must be' "$WORK/log_neg_R05c.txt"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "R05c" "negative: roi 3-segment format" "PASS (rejected: roi must be x,y,w,h)"
else
  printf '%-5s %-46s %s\n' "R05c" "negative: roi 3-segment format" "FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("R05c: bad roi format accepted")
fi

# R06: ROI + tile 组合一致
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/out_R06t" "$WORK/out_R06w"
if "$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_R06t" --scale 2 --sharpen 0.5 \
    --roi 8,6,24,16 --tile 32 --quiet > "$WORK/log_R06t.txt" 2>&1 \
  && "$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_R06w" --scale 2 --sharpen 0.5 \
    --roi 8,6,24,16 --quiet > "$WORK/log_R06w.txt" 2>&1; then
  H1="$(md5_file "$WORK/out_R06t/frame_000000.ppm")"
  H2="$(md5_file "$WORK/out_R06w/frame_000000.ppm")"
  if [ "$H1" = "$H2" ]; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "R06" "roi + tile=32 == roi untiled (md5)" "PASS (frame md5 identical)"
  else
    printf '%-5s %-46s %s\n' "R06" "roi + tile=32 == roi untiled (md5)" "FAIL (md5 mismatch)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("R06: tiled roi differs from untiled roi")
  fi
else
  printf '%-5s %-46s %s\n' "R06" "roi + tile=32 == roi untiled (md5)" "CLI FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("R06: roi tile run failed")
fi

# R07: ROI + 时序真实生效（两帧序列）
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/out_R07t" "$WORK/out_R07s"
if "$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_R07t" --scale 2 --sharpen 0.5 \
    --temporal 0.4 --window 3 --roi 8,6,24,16 --quiet > "$WORK/log_R07t.txt" 2>&1 \
  && "$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_R07s" --scale 2 --sharpen 0.5 \
    --roi 8,6,24,16 --quiet > "$WORK/log_R07s.txt" 2>&1; then
  ROI_DIFF="$(python3 - "$WORK/out_R07t/frame_000001.ppm" "$WORK/out_R07s/frame_000001.ppm" <<'PYEOF'
import os
import sys

sys.path.insert(0, os.path.join(os.getcwd(), "tools", "lib"))
from verify_range import read_ppm

out_w, out_h, a = read_ppm(sys.argv[1])
_, _, b = read_ppm(sys.argv[2])
rx, ry, rw, rh, scale = 8, 6, 24, 16, 2
ox0, oy0 = rx * scale, ry * scale
ox1, oy1 = (rx + rw) * scale, (ry + rh) * scale
max_diff = 0
for y in range(oy0, oy1):
    for x in range(ox0, ox1):
        i = (y * out_w + x) * 3
        for c in range(3):
            d = abs(a[i + c] - b[i + c])
            if d > max_diff:
                max_diff = d
print(f"roi frame-2 diff={max_diff}")
PYEOF
)"
  if [[ "$ROI_DIFF" == *"diff=0"* ]]; then
    printf '%-5s %-46s %s\n' "R07" "temporal fusion active inside roi" "FAIL (roi frame 2 identical to spatial-only)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("R07: temporal fusion inactive in roi")
  else
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "R07" "temporal fusion active inside roi" "PASS ($ROI_DIFF > 0 vs spatial-only)"
  fi
else
  printf '%-5s %-46s %s\n' "R07" "temporal fusion active inside roi" "CLI FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("R07: roi temporal run failed")
fi

# R08: 视频端到端 --roi
TOTAL=$((TOTAL + 1))
VLOG="$WORK/log_R08.txt"
if ! "$ROOT/tools/ffmpeg_vsr.sh" "$SAMPLE" "$WORK/out_R08.mp4" 2 0.5 0.3 --roi 40,30,240,120 > "$VLOG" 2>&1; then
  printf '%-5s %-46s %s\n' "R08" "video end-to-end --roi 40,30,240,120" "PIPELINE FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("R08: pipeline failed"); cp "$VLOG" "$WORK/fail_R08.log"
else
  DETAIL="$(sed 's/\x1b\[[0-9;]*m//g' "$VLOG" | grep -E '\[PASS\] (resolution|frame count)' | head -2 | tr '\n' ' ' | awk '{$1=$1};1')"
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "R08" "video end-to-end --roi 40,30,240,120" "${DETAIL:-PASS}"
fi

# R09: config roi 键 + config-out 复现
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/out_R09a" "$WORK/out_R09b"
printf 'roi = 8,6,24,16\nsharpen = 0.5\n' > "$WORK/roi.cfg"
if "$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_R09a" --scale 2 --config "$WORK/roi.cfg" \
    --config-out "$WORK/eff.cfg" --quiet > "$WORK/log_R09a.txt" 2>&1 \
  && "$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_R09b" --scale 2 --config "$WORK/eff.cfg" \
    --quiet > "$WORK/log_R09b.txt" 2>&1 \
  && grep -q '^roi = 8,6,24,16' "$WORK/eff.cfg"; then
  H1="$(md5_file "$WORK/out_R09a/frame_000000.ppm")"
  H2="$(md5_file "$WORK/out_R09b/frame_000000.ppm")"
  if [ "$H1" = "$H2" ]; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "R09" "config roi key + config-out reproduce" "PASS (roi line + md5 identical)"
  else
    printf '%-5s %-46s %s\n' "R09" "config roi key + config-out reproduce" "FAIL (md5 mismatch)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("R09: config roi reproduce mismatch")
  fi
else
  printf '%-5s %-46s %s\n' "R09" "config roi key + config-out reproduce" "FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("R09: config roi run failed")
fi

echo "--------------------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-14: PASS  (%d/%d cases: roi-only super-resolution, untouched complement, natural boundary)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-14: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
