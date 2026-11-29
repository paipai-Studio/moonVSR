#!/usr/bin/env bash
# FR-42 验收：无 GT 场景的基础质量提示（清晰度 / 压缩伪影估计）
#
#   H01  无参考目录 + --quality-hints：JSON 含 hints，metrics 为 null
#   H02  高清晰度帧序列 → sharpness=high
#   H03  平滑帧序列 → sharpness=low
#   H04  带 8x8 块边界的帧序列 → compression_artifacts=high
#   H05  未启用 hints：JSON 顶层不出现 hints 键（FR-33 兼容）
#   H06  CSV 启用 hints：34 列，hint 列有值
#   H07  --quality-hints 缺 --report 明确拒绝
#   H08  单帧模式拒绝 --quality-hints
#   H09  与 --ref-dir 共存：hints 与 PSNR metrics 同时写入
#   H10  未启用 hints 的 CSV 仍为 32 列（FR-33/FR-40/FR-41 兼容）
#   H11  hints JSON 带 advisory method 说明（定性、无 GT）
#
#   tools/hints_matrix.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELEASE="$ROOT/_build/native/release/build/cmd/main/main.exe"
DEBUG="$ROOT/_build/native/debug/build/cmd/main/main.exe"
BIN="${MOONVSR_BIN:-}"
if [ -z "$BIN" ]; then
  # use the newer artifact so a stale release build cannot mask debug changes
  if [ -x "$DEBUG" ] && { [ ! -x "$RELEASE" ] || [ "$DEBUG" -nt "$RELEASE" ]; }; then
    BIN="$DEBUG"
  else
    BIN="$RELEASE"
  fi
fi
if [ ! -x "$BIN" ]; then
  echo "moonVSR binary not found. Run: moon build --target native" >&2
  exit 1
fi
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gen_frames() { # dir kind count w h
  python3 - "$1" "$2" "$3" "$4" "$5" <<'PYEOF'
import sys, os
d, kind, n, W, H = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
os.makedirs(d, exist_ok=True)

def value(x, y, i):
    if kind == "sharp":
        return 235 if (x + y) % 2 == 0 else 20
    base = x * 255 // (W - 1)
    if kind == "blocky":
        if x % 8 == 0:
            return min(255, base + 40)
        return base
    return base

for i in range(n):
    data = bytearray()
    for y in range(H):
        for x in range(W):
            v = value(x, y, i)
            data += bytes([v, v, v])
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

SEQ="$WORK/clip"
gen_frames "$SEQ/smooth" smooth 4 64 48
gen_frames "$SEQ/sharp" sharp 4 64 48
gen_frames "$SEQ/blocky" blocky 4 64 48

# Stable identity-ish settings so the hint features come from the source frames.
COMMON="--engine cpu --scale 1 --model fast --sharpen 0 --temporal 0 --window 1 --quiet"

# H01: no reference directory, hints still produced; metrics stays null
TOTAL=$((TOTAL + 1))
LOG="$WORK/h01.txt"
if "$BIN" upscale --in-dir "$SEQ/smooth" --out-dir "$WORK/out1" $COMMON \
      --report "$WORK/h1.json" --quality-hints > "$LOG" 2>&1 \
    && grep -q "^hints   : " "$LOG" \
    && python3 -c "
import json
r = json.load(open('$WORK/h1.json'))
assert set(r) == {'config', 'timing', 'metrics', 'hints'}, r.keys()
assert r['metrics'] is None
assert r['hints']['sharpness'] == 'low', r['hints']
assert r['hints']['compression_artifacts'] == 'low', r['hints']
assert r['hints']['summary'] != ''
"; then
  report_pass H01 "no-GT hints with null metrics" "PASS (hints present, metrics null)"
else
  report_fail H01 "no-GT hints with null metrics" "FAIL ($(tail -1 "$LOG"))"
fi

# H02: sharp source -> sharpness high
TOTAL=$((TOTAL + 1))
LOG="$WORK/h02.txt"
if "$BIN" upscale --in-dir "$SEQ/sharp" --out-dir "$WORK/out2" $COMMON \
      --report "$WORK/h2.json" --quality-hints > "$LOG" 2>&1 \
    && python3 -c "
import json
h = json.load(open('$WORK/h2.json'))['hints']
assert h['sharpness'] == 'high', h
"; then
  report_pass H02 "sharp sequence -> high sharpness" "PASS (sharpness=high)"
else
  report_fail H02 "sharp sequence -> high sharpness" "FAIL ($(tail -1 "$LOG"))"
fi

# H03: smooth source -> sharpness low
TOTAL=$((TOTAL + 1))
LOG="$WORK/h03.txt"
if "$BIN" upscale --in-dir "$SEQ/smooth" --out-dir "$WORK/out3" $COMMON \
      --report "$WORK/h3.json" --quality-hints > "$LOG" 2>&1 \
    && python3 -c "
import json
h = json.load(open('$WORK/h3.json'))['hints']
assert h['sharpness'] == 'low', h
"; then
  report_pass H03 "smooth sequence -> low sharpness" "PASS (sharpness=low)"
else
  report_fail H03 "smooth sequence -> low sharpness" "FAIL ($(tail -1 "$LOG"))"
fi

# H04: block-edge source -> high compression artifacts
TOTAL=$((TOTAL + 1))
LOG="$WORK/h04.txt"
if "$BIN" upscale --in-dir "$SEQ/blocky" --out-dir "$WORK/out4" $COMMON \
      --report "$WORK/h4.json" --quality-hints > "$LOG" 2>&1 \
    && python3 -c "
import json
h = json.load(open('$WORK/h4.json'))['hints']
assert h['compression_artifacts'] == 'high', h
assert 'block' in h['summary'], h
"; then
  report_pass H04 "blocky sequence -> high artifacts" "PASS (compression_artifacts=high)"
else
  report_fail H04 "blocky sequence -> high artifacts" "FAIL ($(tail -1 "$LOG"))"
fi

# H05: hints disabled -> no hints key (FR-33 top-level shape preserved)
TOTAL=$((TOTAL + 1))
LOG="$WORK/h05.txt"
if "$BIN" upscale --in-dir "$SEQ/smooth" --out-dir "$WORK/out5" $COMMON \
      --report "$WORK/h5.json" > "$LOG" 2>&1 \
    && python3 -c "
import json
r = json.load(open('$WORK/h5.json'))
assert set(r) == {'config', 'timing', 'metrics'}, r.keys()
assert r['metrics'] is None
"; then
  report_pass H05 "hints disabled -> no hints key" "PASS (config/timing/metrics only)"
else
  report_fail H05 "hints disabled -> no hints key" "FAIL ($(tail -1 "$LOG"))"
fi

# H06: CSV with hints -> 34 columns and populated hint cells
TOTAL=$((TOTAL + 1))
LOG="$WORK/h06.txt"
if "$BIN" upscale --in-dir "$SEQ/smooth" --out-dir "$WORK/out6" $COMMON \
      --report "$WORK/h6.csv" --quality-hints > "$LOG" 2>&1 \
    && python3 -c "
lines = open('$WORK/h6.csv').read().strip().split('\n')
assert len(lines) == 2, lines
header, row = lines
assert 'sharpness_hint,compression_artifacts_hint' in header, header
cells = row.split(',')
assert len(cells) == 34, len(cells)
h = header.split(',')
assert cells[h.index('sharpness_hint')] == 'low'
assert cells[h.index('compression_artifacts_hint')] == 'low'
"; then
  report_pass H06 "csv hints columns populated" "PASS (34 columns)"
else
  report_fail H06 "csv hints columns populated" "FAIL ($(tail -1 "$LOG"))"
fi

# H07: --quality-hints without --report rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/h07.txt"
if "$BIN" upscale --in-dir "$SEQ/smooth" --out-dir "$WORK/out7" $COMMON \
      --quality-hints > "$LOG" 2>&1; then
  report_fail H07 "hints without report rejected" "FAIL (accepted)"
elif grep -Fq -- "--quality-hints requires --report (FR-42)" "$LOG"; then
  report_pass H07 "hints without report rejected" "PASS (explicit error)"
else
  report_fail H07 "hints without report rejected" "FAIL (wrong rejection)"
fi

# H08: single-frame mode rejects --quality-hints
TOTAL=$((TOTAL + 1))
LOG="$WORK/h08.txt"
if "$BIN" upscale --in "$SEQ/smooth/f_000.ppm" --out "$WORK/h8.ppm" --engine cpu \
      --quality-hints > "$LOG" 2>&1; then
  report_fail H08 "single-frame hints rejected" "FAIL (accepted)"
elif grep -Fq -- "--vmaf/--quality-hints need a sequence run" "$LOG"; then
  report_pass H08 "single-frame hints rejected" "PASS (explicit error)"
else
  report_fail H08 "single-frame hints rejected" "FAIL (wrong rejection)"
fi

# H09: hints + reference -> PSNR metrics and hints coexist
TOTAL=$((TOTAL + 1))
LOG="$WORK/h09.txt"
if "$BIN" upscale --in-dir "$SEQ/smooth" --out-dir "$WORK/out9" $COMMON \
      --report "$WORK/h9.json" --ref-dir "$SEQ/smooth" --quality-hints > "$LOG" 2>&1 \
    && python3 -c "
import json
r = json.load(open('$WORK/h9.json'))
assert r['metrics'] is not None and r['metrics']['psnr_avg_db'] > 0, r['metrics']
assert r['hints']['sharpness'] == 'low', r['hints']
"; then
  report_pass H09 "hints coexist with psnr metrics" "PASS (metrics + hints)"
else
  report_fail H09 "hints coexist with psnr metrics" "FAIL ($(tail -1 "$LOG"))"
fi

# H10: CSV without hints stays at 32 columns
TOTAL=$((TOTAL + 1))
LOG="$WORK/h10.txt"
if "$BIN" upscale --in-dir "$SEQ/smooth" --out-dir "$WORK/out10" $COMMON \
      --report "$WORK/h10.csv" > "$LOG" 2>&1 \
    && python3 -c "
lines = open('$WORK/h10.csv').read().strip().split('\n')
assert len(lines[0].split(',')) == 32, len(lines[0].split(','))
assert len(lines[1].split(',')) == 32, len(lines[1].split(','))
assert 'sharpness_hint' not in lines[0]
"; then
  report_pass H10 "csv without hints stays 32 columns" "PASS (FR-33/FR-40/FR-41 compatible)"
else
  report_fail H10 "csv without hints stays 32 columns" "FAIL ($(tail -1 "$LOG"))"
fi

# H11: hints JSON advertises its advisory, no-ground-truth method
TOTAL=$((TOTAL + 1))
LOG="$WORK/h11.txt"
if "$BIN" upscale --in-dir "$SEQ/smooth" --out-dir "$WORK/out11" $COMMON \
      --report "$WORK/h11.json" --quality-hints > "$LOG" 2>&1 \
    && python3 -c "
import json
h = json.load(open('$WORK/h11.json'))['hints']
m = h.get('method', '')
assert m.startswith('advisory:'), h
assert 'no ground truth' in m, m
"; then
  report_pass H11 "hints expose advisory method" "PASS (advisory method text)"
else
  report_fail H11 "hints expose advisory method" "FAIL ($(tail -1 "$LOG"))"
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-42: PASS  (%d/%d cases: qualitative no-GT hints)\033[0m\n' "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-42: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi