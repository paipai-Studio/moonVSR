#!/usr/bin/env bash
# FR-33 验收：输出质量报告文件（JSON/CSV）；报告包含配置、耗时、指标（若计算）
#
#   R01 JSON 报告生成：config/timing/metrics 三对象可解析
#   R02 PSNR 指标计算：--ref-dir 提供参考帧 → psnr_avg_db 在合理范围
#   R03 指标空缺：无 --ref-dir → metrics 为 null（"若计算"语义）
#   R04 CSV 报告：表头 + 单行扁平化（无 ref 时 psnr 列空）
#   R05 配置字段正确：engine/scale 与 CLI 参数一致
#   R06 耗时字段正确：total_ms > 0、frames 与序列长度一致
#   R07 report 格式非法拒绝（r.txt）
#   R08 --ref-dir 无 --report 明确拒绝
#   R09 ref 目录缺失明确报错
#   R10 ref 尺寸不符明确报错（含帧名上下文）
#   R11 单帧模式拒绝 --report
#   R12 回归：无 --report 的运行不受影响
#
#   tools/report_matrix.sh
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

# lossy reference frames: nearest-neighbour upscale of the source (imperfect
# reference so PSNR lands in a realistic 20..50 dB band, not the 99 dB cap)
gen_refs() { # src_dir dst_dir scale
  python3 - "$1" "$2" "$3" <<'PYEOF'
import sys, os
src, d, scale = sys.argv[1], sys.argv[2], int(sys.argv[3])
os.makedirs(d, exist_ok=True)
for name in sorted(os.listdir(src)):
    if not name.endswith(".ppm"):
        continue
    data = open(os.path.join(src, name), "rb").read()
    parts = []
    i = 0
    while len(parts) < 4:
        while data[i:i+1].isspace():
            i += 1
        k = i
        while not data[k:k+1].isspace():
            k += 1
        parts.append(data[i:k])
        i = k
    while data[i:i+1].isspace():
        i += 1
    W, H = int(parts[1]), int(parts[2])
    payload = data[i:i + W * H * 3]
    out = bytearray()
    for y in range(H * scale):
        sy = y // scale
        for x in range(W * scale):
            sx = x // scale
            base = (sy * W + sx) * 3
            out += bytes([min(255, payload[base + c] + (5 if (x + y) % 7 == 0 else 0)) for c in range(3)])
    with open(os.path.join(d, name), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W * scale, H * scale) + bytes(out))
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
gen_frames "$SEQ/in" 4 32 24

# R01: JSON report with metrics (reference provided)
TOTAL=$((TOTAL + 1))
gen_refs "$SEQ/in" "$SEQ/refs" 2
LOG="$WORK/r01.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out" --engine cuda \
      --report "$WORK/r.json" --ref-dir "$SEQ/refs" --quiet > "$LOG" 2>&1 \
    && grep -q "^report  : .*r\.json (psnr " "$LOG" \
    && python3 -c "
import json
r = json.load(open('$WORK/r.json'))
assert set(r) == {'config', 'timing', 'metrics'}, r.keys()
assert r['metrics'] and r['metrics']['frames_compared'] == 4
assert 20 <= r['metrics']['psnr_avg_db'] <= 60
"; then
  PSNR="$(python3 -c "import json; print(json.load(open('$WORK/r.json'))['metrics']['psnr_avg_db'])")"
  report_pass R01 "json report with psnr metrics" "PASS (psnr_avg=${PSNR} dB)"
else
  report_fail R01 "json report with psnr metrics" "FAIL ($(tail -1 "$LOG"))"
fi

# R02: metrics null without --ref-dir
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/out2"
LOG="$WORK/r02.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out2" --engine cuda \
      --report "$WORK/r2.json" --quiet > "$LOG" 2>&1 \
    && python3 -c "
import json
r = json.load(open('$WORK/r2.json'))
assert r['metrics'] is None
"; then
  report_pass R02 "metrics null without reference" "PASS (\"metrics\": null)"
else
  report_fail R02 "metrics null without reference" "FAIL ($(tail -1 "$LOG"))"
fi

# R03: CSV report flattens config/timing, empty psnr columns
TOTAL=$((TOTAL + 1))
LOG="$WORK/r03.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out3" --engine cuda \
      --report "$WORK/r.csv" --quiet > "$LOG" 2>&1 \
    && python3 -c "
lines = open('$WORK/r.csv').read().strip().split('\n')
assert len(lines) == 2, lines
header, row = lines
assert header.startswith('model,engine,scale,') and 'psnr_avg_db' in header
cells = row.split(',')
assert len(cells) == len(header.split(','))
assert cells[0] == 'default' and cells[1] == 'cuda'
# no reference -> every psnr/ssim metric column stays empty
h = header.split(',')
assert all(c == '' for c in cells[h.index('psnr_avg_db'):h.index('frames_compared')]), cells
"; then
  report_pass R03 "csv report flattened row" "PASS (header + row, empty psnr)"
else
  report_fail R03 "csv report flattened row" "FAIL ($(tail -1 "$LOG"))"
fi

# R04: config fields match the CLI parameters
TOTAL=$((TOTAL + 1))
LOG="$WORK/r04.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out4" --engine cpu --scale 3 \
      --report "$WORK/r4.json" --quiet > "$LOG" 2>&1 \
    && python3 -c "
import json
r = json.load(open('$WORK/r4.json'))
assert r['config']['engine'] == 'cpu'
assert r['config']['scale'] == 3
assert r['timing']['frames'] == 4
assert r['timing']['total_ms'] > 0
"; then
  report_pass R04 "config/timing fields match the run" "PASS (cpu, scale 3)"
else
  report_fail R04 "config/timing fields match the run" "FAIL ($(tail -1 "$LOG"))"
fi

# R05: invalid report extension rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/r05.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out5" --engine cuda \
      --report "$WORK/r.txt" > "$LOG" 2>&1; then
  report_fail R05 "invalid report format rejected" "FAIL (accepted)"
elif grep -q "report format must be .json or .csv" "$LOG"; then
  report_pass R05 "invalid report format rejected" "PASS (explicit error)"
else
  report_fail R05 "invalid report format rejected" "FAIL (wrong rejection)"
fi

# R06: --ref-dir without --report rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/r06.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out6" --engine cuda \
      --ref-dir "$SEQ/refs" > "$LOG" 2>&1; then
  report_fail R06 "ref-dir without report rejected" "FAIL (accepted)"
elif grep -q -- "--ref-dir requires --report (FR-33)" "$LOG"; then
  report_pass R06 "ref-dir without report rejected" "PASS (explicit error)"
else
  report_fail R06 "ref-dir without report rejected" "FAIL (wrong rejection)"
fi

# R07: missing reference directory rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/r07.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out7" --engine cuda \
      --report "$WORK/r7.json" --ref-dir "$WORK/nowhere" > "$LOG" 2>&1; then
  report_fail R07 "missing reference dir rejected" "FAIL (accepted)"
elif grep -q "reference directory not found" "$LOG"; then
  report_pass R07 "missing reference dir rejected" "PASS (explicit error)"
else
  report_fail R07 "missing reference dir rejected" "FAIL (wrong rejection)"
fi

# R08: mismatched reference size raises with frame context
TOTAL=$((TOTAL + 1))
gen_refs "$SEQ/in" "$WORK/badrefs" 1
LOG="$WORK/r08.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out8" --engine cuda \
      --report "$WORK/r8.json" --ref-dir "$WORK/badrefs" > "$LOG" 2>&1; then
  report_fail R08 "mismatched reference size rejected" "FAIL (accepted)"
elif grep -q "reference frame f_000.ppm is 32x24" "$LOG"; then
  report_pass R08 "mismatched reference size rejected" "PASS (frame context)"
else
  report_fail R08 "mismatched reference size rejected" "FAIL (wrong rejection)"
fi

# R09: single-frame mode rejects --report
TOTAL=$((TOTAL + 1))
LOG="$WORK/r09.txt"
if "$BIN" upscale --in "$SEQ/in/f_000.ppm" --out "$WORK/r9.ppm" --engine cuda \
      --report "$WORK/r9.json" > "$LOG" 2>&1; then
  report_fail R09 "single-frame --report rejected" "FAIL (accepted)"
elif grep -q -- "--report/--ref-dir apply to sequence runs" "$LOG"; then
  report_pass R09 "single-frame --report rejected" "PASS (explicit error)"
else
  report_fail R09 "single-frame --report rejected" "FAIL (wrong rejection)"
fi

# R10: regression - runs without --report are unaffected
TOTAL=$((TOTAL + 1))
LOG="$WORK/r10.txt"
rm -rf "$WORK/out10"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out10" --engine cuda --quiet > "$LOG" 2>&1 \
    && [ "$(ls "$WORK/out10" | wc -l)" -eq 4 ] \
    && [ ! -f "$WORK/r10.json" ]; then
  report_pass R10 "runs without report unaffected" "PASS (no report file)"
else
  report_fail R10 "runs without report unaffected" "FAIL ($(tail -1 "$LOG"))"
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-33: PASS  (%d/%d cases: JSON/CSV quality reports with config/timing/metrics)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-33: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
