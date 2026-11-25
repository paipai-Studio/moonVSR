#!/usr/bin/env bash
# FR-13 验收：分块（tile）推理避免显存/内存溢出——大分辨率输入不崩溃，拼接无明显接缝
#
#   T01 大图 2048x1152 x2 tile=512 跑通，尺寸/帧数正确（附 GPU 显存峰值报告）
#   T02 超大图 4096x2304 x2：tile=512 与 tile=0 输出逐帧 md5 一致（无接缝·数值证明）
#   T03 平滑渐变 512x512 x2 tile=128：全图相邻像素梯度连续（tile 边界无跳变）
#   T04 大图 + 时序组合：2048x1152 x3 帧 tile=512 window=7 temporal=0.4 跑通且时序生效
#   T05 大 tile 边界：tile=2048（输出 4096 宽 → 恰好 2 列分块）跑通
#   T06 大图时序下无缝：T04 序列 tile=512 vs tile=0 逐帧 md5 一致
#
#   tools/tile_matrix.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERIFY_SIZE="$ROOT/tools/lib/verify_size.py"
MONITORED="$ROOT/tools/run_monitored.sh"
BIN="${MOONVSR_BIN:-$ROOT/_build/native/release/build/cmd/main/main.exe}"
if [ ! -x "$BIN" ]; then
  BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"
fi
if [ ! -x "$BIN" ]; then
  echo "moonVSR binary not found. Run: moon build --target native --release" >&2
  exit 1
fi

command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }
command -v md5sum >/dev/null || { echo "md5sum is required" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gen_ppm() { # dir w h n（行复用构造，支撑大图快速生成；帧号编码进图案）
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

gen_gradient() { # dir w h（线性渐变，无高频；供接缝检测）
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

md5_dir() { # dir -> "hash filename" 行列表
  local dir="$1"
  (cd "$dir" && md5sum frame_*.ppm | sort)
}

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-46s %s\n' "case" "assertion" "detail"
echo "--------------------------------------------------------------------------------------------------------"

IN_BIG="$WORK/in_big"      # 2048x1152 x3
gen_ppm "$IN_BIG" 2048 1152 3
IN_HUGE="$WORK/in_huge"    # 4096x2304 x1
gen_ppm "$IN_HUGE" 4096 2304 1

# T01: 大图 tile 跑通（run_monitored 记录显存峰值）
TOTAL=$((TOTAL + 1))
MLOG="$WORK/log_T01.txt"
rm -rf "$WORK/out_T01"
"$MONITORED" "$BIN" upscale --in-dir "$IN_BIG" --out-dir "$WORK/out_T01" \
  --scale 2 --sharpen 0.5 --tile 512 --quiet > "$MLOG" 2>&1
RC=$?
DETAIL="$(sed 's/\x1b\[[0-9;]*m//g' "$MLOG" | grep -E '^GPU peak' | head -1)"
if [ "$RC" -eq 0 ] && detail="$(python3 "$VERIFY_SIZE" "$WORK/out_T01" 4096 2304 2>&1)"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s | %s\n' "T01" "2048x1152 x2 tile=512 (exit 0, size ok)" "$detail" "${DETAIL:-GPU peak n/a}"
else
  printf '%-5s %-46s %s\n' "T01" "2048x1152 x2 tile=512 (exit 0, size ok)" "FAIL exit=$RC ${DETAIL}"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("T01: big-frame tiled run failed"); cp "$MLOG" "$WORK/fail_T01.log"
fi

# T02: 超大图 tile=512 vs tile=0 逐帧 md5 一致（无接缝数值证明）
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/out_T02t" "$WORK/out_T02w"
if "$BIN" upscale --in-dir "$IN_HUGE" --out-dir "$WORK/out_T02t" --scale 2 --sharpen 0.5 --tile 512 --quiet \
    > "$WORK/log_T02t.txt" 2>&1 \
  && "$BIN" upscale --in-dir "$IN_HUGE" --out-dir "$WORK/out_T02w" --scale 2 --sharpen 0.5 --quiet \
    > "$WORK/log_T02w.txt" 2>&1; then
  if diff <(md5_dir "$WORK/out_T02t") <(md5_dir "$WORK/out_T02w") > /dev/null; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "T02" "4096x2304 x2 tile=512 == tile=0 (md5)" "PASS (frame md5 identical, 8192x4608)"
  else
    printf '%-5s %-46s %s\n' "T02" "4096x2304 x2 tile=512 == tile=0 (md5)" "FAIL (md5 mismatch -> seams)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("T02: tiled output differs from whole-frame run")
  fi
else
  printf '%-5s %-46s %s\n' "T02" "4096x2304 x2 tile=512 == tile=0 (md5)" "CLI FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("T02: huge-frame run failed")
fi

# T03: 渐变图 tile 边界梯度连续（numpy 全局相邻像素差检测）
TOTAL=$((TOTAL + 1))
IN_GRAD="$WORK/in_grad"
gen_gradient "$IN_GRAD" 512 512
rm -rf "$WORK/out_T03"
if "$BIN" upscale --in-dir "$IN_GRAD" --out-dir "$WORK/out_T03" --scale 2 --model fast --tile 128 --quiet \
    > "$WORK/log_T03.txt" 2>&1; then
  DETAIL="$(python3 - "$WORK/out_T03/frame_000000.ppm" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[0] and ".")
import os
sys.path.insert(0, os.path.join(os.getcwd(), "tools", "lib"))
import numpy as np
from verify_range import read_ppm

w, h, px = read_ppm(sys.argv[1])
img = np.frombuffer(px, dtype=np.uint8).reshape(h, w, 3).astype(np.int16)
dh = int(np.abs(np.diff(img, axis=1)).max())
dv = int(np.abs(np.diff(img, axis=0)).max())
limit = 8
if max(dh, dv) <= limit:
    print(f"PASS gradient continuity (max adjacent diff h={dh} v={dv} <= {limit}, tile edges included)")
else:
    print(f"FAIL seam detected: max adjacent diff h={dh} v={dv} > {limit}")
    raise SystemExit(1)
PYEOF
)"
  if [[ "$DETAIL" == PASS* ]]; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "T03" "gradient tile seams (512x512 x2 tile=128)" "$DETAIL"
  else
    printf '%-5s %-46s %s\n' "T03" "gradient tile seams (512x512 x2 tile=128)" "$DETAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("T03: gradient seam detected")
  fi
else
  printf '%-5s %-46s %s\n' "T03" "gradient tile seams (512x512 x2 tile=128)" "CLI FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("T03: gradient run failed")
fi

# T04/T05: 大图 + 时序组合（tile=512 window=7 temporal=0.4 ×3 帧）；
# T04 断言时序生效（与纯空间基准不同），T05 断言 tile=512 与 tile=0 在
# 完全相同的时序参数下逐帧 md5 一致。
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/out_T04" "$WORK/out_T04w" "$WORK/out_T04s"
if "$BIN" upscale --in-dir "$IN_BIG" --out-dir "$WORK/out_T04" --scale 2 --sharpen 0.5 \
    --temporal 0.4 --window 7 --tile 512 --quiet > "$WORK/log_T04.txt" 2>&1 \
  && "$BIN" upscale --in-dir "$IN_BIG" --out-dir "$WORK/out_T04w" --scale 2 --sharpen 0.5 \
    --temporal 0.4 --window 7 --quiet > "$WORK/log_T04w.txt" 2>&1 \
  && "$BIN" upscale --in-dir "$IN_BIG" --out-dir "$WORK/out_T04s" --scale 2 --sharpen 0.5 --quiet \
    > "$WORK/log_T04s.txt" 2>&1; then
  F3_T="$(cd "$WORK/out_T04" && md5sum frame_000002.ppm | cut -d' ' -f1)"
  F3_S="$(cd "$WORK/out_T04s" && md5sum frame_000002.ppm | cut -d' ' -f1)"
  if [ -n "$F3_T" ] && [ "$F3_T" != "$F3_S" ]; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "T04" "temporal window 7 on tiled big frames" "PASS (frame 3 differs from spatial-only baseline)"
  else
    printf '%-5s %-46s %s\n' "T04" "temporal window 7 on tiled big frames" "FAIL (temporal fusion had no effect)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("T04: temporal fusion inactive on tiled big frames")
  fi
else
  printf '%-5s %-46s %s\n' "T04" "temporal window 7 on tiled big frames" "CLI FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("T04: tiled temporal run failed")
fi

TOTAL=$((TOTAL + 1))
if diff <(md5_dir "$WORK/out_T04") <(md5_dir "$WORK/out_T04w") > /dev/null; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "T05" "tiled temporal run == whole-frame run (md5)" "PASS (3/3 frames identical, window 7 + tile 512)"
else
  printf '%-5s %-46s %s\n' "T05" "tiled temporal run == whole-frame run (md5)" "FAIL (md5 mismatch -> seams)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("T05: tiled temporal run differs from whole-frame run")
fi

# T06: 大 tile 边界（tile=2048，输出 4096 宽 → 2 列分块）
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/out_T06"
if "$BIN" upscale --in-dir "$IN_BIG" --out-dir "$WORK/out_T06" --scale 2 --sharpen 0.5 --tile 2048 --quiet \
    > "$WORK/log_T06.txt" 2>&1 \
  && detail="$(python3 "$VERIFY_SIZE" "$WORK/out_T06" 4096 2304 2>&1)"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "T06" "tile=2048 boundary split (2 column tiles)" "$detail"
else
  printf '%-5s %-46s %s\n' "T06" "tile=2048 boundary split (2 column tiles)" "FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("T06: large-tile boundary run failed")
fi

echo "--------------------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-13: PASS  (%d/%d cases: tiled inference on large frames, no seams, no OOM)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-13: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
