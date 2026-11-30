#!/usr/bin/env bash
# FR-25 验收：批处理推理（多帧合并），吞吐量相比逐帧提升，配置可关闭
#
#   BT01 默认（无 --batch）= 关闭：batch : off 日志，序列输出正确
#   BT02 --batch 3 序列端到端：batch : 3 frames per inference 日志 + 输出正确
#   BT03 批处理输出与逐帧像素一致（temporal=0.3 window=3，含批间历史衔接）
#   BT04 吞吐提升：序列模式 batch=3 的最佳 fps 严格大于逐帧最佳 fps
#   BT05 raw 序列路径批处理端到端（--in-raw --batch 2）
#   BT06 tile 激活时自动退化逐帧（batch : disabled (tile active)）
#   BT07 roi 激活时自动退化逐帧（batch : disabled (roi active)）
#   BT08 cpu 引擎自动退化逐帧（batch : disabled (engine does not support batching)）
#   BT09 --batch 1 显式关闭（batch : off）
#   BT10 非法 --batch 99 明确拒绝
#   BT11 config 文件 batch 键生效（config 行 batch=N）
#   BT12 回归：单帧 upscale 不受影响
#   BT13 --resume 与 --batch 共存端到端
#
#   tools/batch_matrix.sh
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

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-46s %s\n' "case" "request" "detail"
echo "-----------------------------------------------------------------------------------------------"

report_pass() { PASSED=$((PASSED + 1)); printf '%-5s %-46s %s\n' "$1" "$2" "$3"; }
report_fail() { FAILED=$((FAILED + 1)); FAIL_LIST+=("$1: $3"); printf '%-5s %-46s %s\n' "$1" "$2" "$3"; }

SEQ="$WORK/seq"
gen_frames "$SEQ/in" 6 32 24

# BT01: default run keeps batching off (temporal on so BT03 compares fairly)
TOTAL=$((TOTAL + 1))
LOG="$WORK/bt01.txt"
rm -rf "$SEQ/o1"; mkdir -p "$SEQ/o1"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$SEQ/o1" --engine cuda \
      --temporal 0.3 --window 3 --quiet > "$LOG" 2>&1 \
    && grep -q '^batch   : off$' "$LOG" \
    && [ "$(ls "$SEQ/o1" | wc -l)" -eq 6 ]; then
  report_pass BT01 "default = batching off" "PASS (batch : off, 6 frames)"
else
  report_fail BT01 "default = batching off" "FAIL ($(tail -1 "$LOG"))"
fi

# BT02: --batch 3 end to end
TOTAL=$((TOTAL + 1))
LOG="$WORK/bt02.txt"
rm -rf "$SEQ/o2"; mkdir -p "$SEQ/o2"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$SEQ/o2" --engine cuda \
      --temporal 0.3 --window 3 --batch 3 --quiet > "$LOG" 2>&1 \
    && grep -q '^batch   : 3 frames per inference$' "$LOG" \
    && [ "$(ls "$SEQ/o2" | wc -l)" -eq 6 ]; then
  report_pass BT02 "batch=3 sequence end to end" "PASS (batched, 6 frames)"
else
  report_fail BT02 "batch=3 sequence end to end" "FAIL ($(tail -1 "$LOG"))"
fi

# BT03: batched output is pixel-identical to per-frame processing
TOTAL=$((TOTAL + 1))
python3 - "$SEQ/o1" "$SEQ/o2" <<'PYEOF' && BT03=PASS || BT03=FAIL
import sys
def read_ppm(p):
    d = open(p, "rb").read()
    parts = []
    i = 0
    while len(parts) < 3:
        while d[i:i+1].isspace():
            i += 1
        j = i
        while not d[j:j+1].isspace():
            j += 1
        parts.append(d[i:j])
        i = j
    i += 1
    w, h = int(parts[1]), int(parts[2])
    return d[i:i + w * h * 3]
import os
bad = 0
for f in sorted(os.listdir(sys.argv[1])):
    a = read_ppm(os.path.join(sys.argv[1], f))
    b = read_ppm(os.path.join(sys.argv[2], f))
    if len(a) != len(b) or max(abs(a[k] - b[k]) for k in range(len(a))) != 0:
        print("mismatch:", f)
        bad = 1
sys.exit(1 if bad else 0)
PYEOF
if [ "$BT03" = "PASS" ]; then
  report_pass BT03 "batched output pixel-identical" "PASS (temporal on, 6 frames)"
else
  report_fail BT03 "batched output pixel-identical" "FAIL (mismatch)"
fi

# BT04: throughput - batched inference must strictly beat per-frame calls.
# Small frames keep the GPU unsaturated so the merged launches/transfer and
# the single sync per batch show their real effect (bench reports pure
# inference throughput at microsecond resolution).
TOTAL=$((TOTAL + 1))
bench_fps() { # batch -> prints fps
  "$BIN" bench --width 16 --height 12 --iters 100 --engine cuda \
    --batch "$1" --quiet 2>/dev/null | tail -1 \
    | sed -E 's/.*\| ([0-9.]+) fps.*/\1/'
}
# Interleave the two configurations so transient load on a shared host
# affects both samples symmetrically, and keep the best of 5 rounds each.
FPS_OFF=0
FPS_ON=0
for _ in 1 2 3 4 5; do
  v="$(bench_fps 1)"
  FPS_OFF="$(awk -v a="$FPS_OFF" -v b="${v:-0}" 'BEGIN{print (b>a)?b:a}')"
  v="$(bench_fps 3)"
  FPS_ON="$(awk -v a="$FPS_ON" -v b="${v:-0}" 'BEGIN{print (b>a)?b:a}')"
done
if [ -n "$FPS_OFF" ] && [ -n "$FPS_ON" ]; then
  if python3 -c "exit(0 if float('$FPS_ON') > float('$FPS_OFF') else 1)"; then
    report_pass BT04 "throughput improves vs per-frame" \
      "PASS (fps ${FPS_OFF%.*} -> ${FPS_ON%.*})"
  else
    report_fail BT04 "throughput improves vs per-frame" \
      "FAIL (per-frame ${FPS_OFF%.*} fps, batched ${FPS_ON%.*} fps)"
  fi
else
  report_fail BT04 "throughput improves vs per-frame" "FAIL (bench failed)"
fi

# BT05: raw sequence path
TOTAL=$((TOTAL + 1))
python3 - "$WORK/raw24.rgb24" <<'PYEOF'
import sys
W, H, n = 16, 12, 6
frames = bytearray()
for i in range(n):
    for y in range(H):
        for x in range(W):
            frames += bytes([(x * 16 + i * 30) % 256, (y * 20) % 256, 128])
open(sys.argv[1], "wb").write(bytes(frames))
PYEOF
LOG="$WORK/bt05.txt"
rm -rf "$WORK/rawout"; mkdir -p "$WORK/rawout"
if "$BIN" upscale --in-raw "$WORK/raw24.rgb24" --raw-format rgb24 --width 16 --height 12 \
      --out-dir "$WORK/rawout" --engine cuda --temporal 0.2 --batch 2 > "$LOG" 2>&1 \
    && grep -q '^batch   : 2 frames per inference$' "$LOG" \
    && grep -q '^summary : 6 frames' "$LOG"; then
  report_pass BT05 "raw path batched inference" "PASS (6 frames, batch 2)"
else
  report_fail BT05 "raw path batched inference" "FAIL ($(tail -1 "$LOG"))"
fi

check_fallback() { # id flag_args expect_msg
  local id="$1"; shift
  local expect="$1"; shift
  local log="$WORK/log_$id.txt"
  TOTAL=$((TOTAL + 1))
  rm -rf "$WORK/fb_out"; mkdir -p "$WORK/fb_out"
  if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/fb_out" --engine cuda \
        --batch 4 "$@" > "$log" 2>&1 \
      && grep -q "^batch   : $expect$" "$log" \
      && [ "$(ls "$WORK/fb_out" | wc -l)" -eq 6 ]; then
    report_pass "$id" "fallback: $expect" "PASS"
  else
    report_fail "$id" "fallback: $expect" "FAIL ($(tail -1 "$log"))"
  fi
}

# BT06-BT08: automatic per-frame fallback keeps the output coming
check_fallback BT06 "disabled (tile active)" --tile 64
check_fallback BT07 "disabled (roi active)" --roi 4,3,8,6
TOTAL=$((TOTAL + 1))
LOG="$WORK/log_bt08.txt"
rm -rf "$WORK/fb_out8"; mkdir -p "$WORK/fb_out8"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/fb_out8" --engine cpu \
      --batch 4 --quiet > "$LOG" 2>&1 \
    && grep -q '^batch   : disabled (engine does not support batching)$' "$LOG" \
    && [ "$(ls "$WORK/fb_out8" | wc -l)" -eq 6 ]; then
  report_pass BT08 "fallback: engine without batch support" "PASS"
else
  report_fail BT08 "fallback: engine without batch support" "FAIL ($(tail -1 "$LOG"))"
fi

# BT09: explicit --batch 1 disables batching
TOTAL=$((TOTAL + 1))
LOG="$WORK/log_bt09.txt"
rm -rf "$WORK/fb_out9"; mkdir -p "$WORK/fb_out9"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/fb_out9" --engine cuda \
      --batch 1 --quiet > "$LOG" 2>&1 \
    && grep -q '^batch   : off$' "$LOG"; then
  report_pass BT09 "explicit --batch 1 = off" "PASS"
else
  report_fail BT09 "explicit --batch 1 = off" "FAIL ($(tail -1 "$LOG"))"
fi

# BT10: invalid batch size is rejected explicitly
TOTAL=$((TOTAL + 1))
LOG="$WORK/log_bt10.txt"
if "$BIN" upscale --in "$SEQ/in/f_000.ppm" --out "$WORK/bt10.ppm" --batch 99 > "$LOG" 2>&1; then
  report_fail BT10 "invalid --batch rejected" "FAIL (accepted)"
elif grep -q "batch must be within 1..8 (1 disables batching)" "$LOG"; then
  report_pass BT10 "invalid --batch rejected" "PASS (explicit error)"
else
  report_fail BT10 "invalid --batch rejected" "FAIL (wrong rejection: $(tail -1 "$LOG"))"
fi

# BT11: config file batch key
TOTAL=$((TOTAL + 1))
printf 'engine = cuda\nbatch = 2\ntemporal = 0.2\n' > "$WORK/b.cfg"
LOG="$WORK/log_bt11.txt"
rm -rf "$WORK/cfg_out"; mkdir -p "$WORK/cfg_out"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/cfg_out" --config "$WORK/b.cfg" \
      --quiet > "$LOG" 2>&1 \
    && grep -q 'tile=0 batch=2 ' "$LOG" \
    && grep -q '^batch   : 2 frames per inference$' "$LOG"; then
  report_pass BT11 "config key batch=2" "PASS"
else
  report_fail BT11 "config key batch=2" "FAIL ($(tail -1 "$LOG"))"
fi

# BT12: regression - single-frame upscale is untouched
TOTAL=$((TOTAL + 1))
LOG="$WORK/log_bt12.txt"
if "$BIN" upscale --in "$SEQ/in/f_000.ppm" --out "$WORK/bt12.ppm" --engine cuda \
      > "$LOG" 2>&1 \
   && python3 "$ROOT/tools/lib/verify_size.py" "$WORK/bt12.ppm" 64 48 > /dev/null 2>&1; then
  report_pass BT12 "single-frame upscale regression" "PASS"
else
  report_fail BT12 "single-frame upscale regression" "FAIL ($(tail -1 "$LOG"))"
fi

# BT13: --resume and --batch coexist end to end
TOTAL=$((TOTAL + 1))
LOG="$WORK/log_bt13.txt"
rm -rf "$WORK/res_out"; mkdir -p "$WORK/res_out"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/res_out" --engine cuda \
      --temporal 0.2 --batch 3 --resume --quiet > "$LOG" 2>&1 \
    && [ "$(ls "$WORK/res_out" | wc -l)" -eq 6 ] \
    && python3 "$ROOT/tools/lib/verify_size.py" "$WORK/res_out/f_005.ppm" 64 48 > /dev/null 2>&1; then
  report_pass BT13 "resume + batch coexist" "PASS (6 frames, 64x48)"
else
  report_fail BT13 "resume + batch coexist" "FAIL ($(tail -1 "$LOG"))"
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-25: PASS  (%d/%d cases: batched inference with predictable per-frame fallback)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-25: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
