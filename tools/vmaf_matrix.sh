#!/usr/bin/env bash
# FR-41 验收：VMAF 计算（后端）与报告中的分数/配置
#
#   V01  --vmaf 端到端：JSON 报告含 VMAF 分数与配置，PSNR 仍保留
#   V02  显式 --vmaf-model 写入报告，控制台输出后端/模型
#   V03  未启用 --vmaf：config.vmaf=off，metrics.vmaf 为 null
#   V04  CSV 报告：vmaf 配置列 + 分数列，30 列扁平化（含 FR-40 ssim_avg）
#   V05  --vmaf 缺 --report 明确拒绝
#   V06  --vmaf 缺 --ref-dir 明确拒绝
#   V07  非法 VMAF 后端明确拒绝（available: ffmpeg）
#   V08  单帧模式拒绝 --vmaf
#   V09  后端非零退出明确报错（无真实后端时用 stub 注入失败）
#   V10  ffmpeg 不在 PATH 时明确报错
#   V11  --vmaf-model 缺 --vmaf 明确拒绝
#   V12  回归：无 --vmaf/--report 的序列运行不受影响
#   V13  后端返回帧数与记录的帧对数不一致 → 明确报错（防静默丢帧）
#
#   当 PATH 中没有带 libvmaf 的 ffmpeg 时，脚本放置一个生成 libvmaf JSON
#   的 ffmpeg stub，用于验证参数校验、帧对收集、报告序列化与错误路径；
#   有真实后端的 CI 会走真实 libvmaf 分数。
#
#   tools/vmaf_matrix.sh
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

gen_frames() { # dir count w h
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import sys, os
d, n, W, H = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
os.makedirs(d, exist_ok=True)
for i in range(n):
    data = bytearray()
    for y in range(H):
        for x in range(W):
            data += bytes([(x * 4 + i * 30) % 256, (y * 7) % 256, (x * y + i * 11) % 256])
    with open(os.path.join(d, "f_%03d.ppm" % i), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(data))
PYEOF
}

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
            out += bytes([min(255, payload[base + c] + (4 if (x + y) % 7 == 0 else 0)) for c in range(3)])
    with open(os.path.join(d, name), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W * scale, H * scale) + bytes(out))
PYEOF
}

VMAF_REAL=0
if command -v ffmpeg >/dev/null 2>&1 \
    && ffmpeg -hide_banner -filters 2>/dev/null | grep -q "libvmaf"; then
  VMAF_REAL=1
else
  STUB="$WORK/bin"
  mkdir -p "$STUB"
  cat > "$STUB/ffmpeg" <<'PYEOF'
#!/usr/bin/env python3
import os, sys, json
if os.environ.get("MOONVSR_VMAF_STUB_FAIL"):
    print("VMAF stub: forced failure", file=sys.stderr)
    sys.exit(3)
log = None
size = None
inputs = []
i = 1
while i < len(sys.argv):
    a = sys.argv[i]
    if a == "-s" and i + 1 < len(sys.argv):
        size = sys.argv[i + 1]
        i += 2
        continue
    if a == "-i" and i + 1 < len(sys.argv):
        inputs.append(sys.argv[i + 1])
        i += 2
        continue
    for part in a.split(":"):
        if part.startswith("log_path="):
            log = part[len("log_path="):]
    i += 1
if log is None:
    sys.exit(4)
frames = 1
if size and inputs:
    w, h = [int(v) for v in size.split("x")]
    try:
        frames = max(1, os.path.getsize(inputs[0]) // (w * h * 3))
    except OSError:
        frames = 1
scores = [90.0 - j for j in range(frames)]
if os.environ.get("MOONVSR_VMAF_STUB_DROP"):
    scores = scores[:-1]
data = {
    "version": "stub",
    "frames": [{"frameNum": j, "metrics": {"vmaf": s}} for j, s in enumerate(scores)],
    "pooled_metrics": {"vmaf": {"min": min(scores), "max": max(scores), "mean": sum(scores) / len(scores)}},
}
parent = os.path.dirname(log)
if parent:
    os.makedirs(parent, exist_ok=True)
with open(log, "w") as f:
    json.dump(data, f)
PYEOF
  chmod +x "$STUB/ffmpeg"
  export PATH="$STUB:$PATH"
fi

TOTAL=0
PASSED=0
FAILED=0
SKIPPED=0
FAIL_LIST=()

printf '%-5s %-46s %s\n' "case" "request" "detail"
echo "-----------------------------------------------------------------------------------------------"

report_pass() { PASSED=$((PASSED + 1)); printf '%-5s %-46s %s\n' "$1" "$2" "$3"; }
report_fail() { FAILED=$((FAILED + 1)); FAIL_LIST+=("$1: $3"); printf '%-5s %-46s %s\n' "$1" "$2" "$3"; }
report_skip() { SKIPPED=$((SKIPPED + 1)); printf '%-5s %-46s %s\n' "$1" "$2" "$3"; }

SEQ="$WORK/clip"
gen_frames "$SEQ/in" 4 128 96
gen_refs "$SEQ/in" "$SEQ/refs" 2

# V01: JSON report with VMAF + config + PSNR
TOTAL=$((TOTAL + 1))
LOG="$WORK/v01.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out1" --engine cpu \
      --report "$WORK/v1.json" --ref-dir "$SEQ/refs" --vmaf --quiet > "$LOG" 2>&1 \
    && grep -q "^vmaf    : " "$LOG" \
    && python3 -c "
import json
r = json.load(open('$WORK/v1.json'))
assert r['config']['vmaf'] == 'ffmpeg', r['config']
assert r['config']['vmaf_model'] == 'vmaf_v0.6.1', r['config']
v = r['metrics']['vmaf']
assert v is not None and v['frames'] == 4, v
assert 0.0 <= v['avg'] <= 100.0, v
assert r['metrics']['psnr_avg_db'] > 0
assert 0.0 < r['metrics']['ssim_avg'] <= 1.0, r['metrics']
"; then
  VMAF_AVG="$(python3 -c "import json; print(json.load(open('$WORK/v1.json'))['metrics']['vmaf']['avg'])")"
  report_pass V01 "json vmaf score + config + psnr" "PASS (vmaf_avg=${VMAF_AVG})"
else
  report_fail V01 "json vmaf score + config + psnr" "FAIL ($(tail -1 "$LOG"))"
fi

# V02: explicit model is recorded and printed with the backend
TOTAL=$((TOTAL + 1))
LOG="$WORK/v02.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out2" --engine cpu \
      --report "$WORK/v2.json" --ref-dir "$SEQ/refs" --vmaf \
      --vmaf-backend ffmpeg --vmaf-model vmaf_v0.6.1 --quiet > "$LOG" 2>&1 \
    && grep -Fq "backend=ffmpeg model=vmaf_v0.6.1" "$LOG" \
    && python3 -c "
import json
r = json.load(open('$WORK/v2.json'))
assert r['config']['vmaf_model'] == 'vmaf_v0.6.1'
"; then
  report_pass V02 "explicit vmaf backend/model config" "PASS (ffmpeg / vmaf_v0.6.1)"
else
  report_fail V02 "explicit vmaf backend/model config" "FAIL ($(tail -1 "$LOG"))"
fi

# V03: --vmaf absent -> config off + metrics.vmaf null (PSNR still present)
TOTAL=$((TOTAL + 1))
LOG="$WORK/v03.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out3" --engine cpu \
      --report "$WORK/v3.json" --ref-dir "$SEQ/refs" --quiet > "$LOG" 2>&1 \
    && python3 -c "
import json
r = json.load(open('$WORK/v3.json'))
assert r['config']['vmaf'] == 'off', r['config']
assert r['config']['vmaf_model'] == '', r['config']
assert r['metrics']['vmaf'] is None
assert r['metrics']['psnr_avg_db'] > 0
assert 0.0 < r['metrics']['ssim_avg'] <= 1.0, r['metrics']
"; then
  report_pass V03 "vmaf off by default" "PASS (config off, metrics.vmaf null)"
else
  report_fail V03 "vmaf off by default" "FAIL ($(tail -1 "$LOG"))"
fi

# V04: CSV report has vmaf config + score columns
TOTAL=$((TOTAL + 1))
LOG="$WORK/v04.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out4" --engine cpu \
      --report "$WORK/v4.csv" --ref-dir "$SEQ/refs" --vmaf --quiet > "$LOG" 2>&1 \
    && python3 -c "
lines = open('$WORK/v4.csv').read().strip().split('\n')
assert len(lines) == 2, lines
header, row = lines
assert header.startswith('model,engine,scale,')
for col in ('vmaf_backend', 'vmaf_model', 'vmaf_avg', 'vmaf_min', 'vmaf_max', 'vmaf_frames'):
    assert col in header, col
cells = row.split(',')
assert len(cells) == 32, len(cells)
h = header.split(',')
assert cells[h.index('vmaf_backend')] == 'ffmpeg'
assert cells[h.index('vmaf_model')] == 'vmaf_v0.6.1'
assert cells[h.index('vmaf_frames')] == '4'
assert cells[h.index('vmaf_avg')] != ''
"; then
  report_pass V04 "csv vmaf config + score columns" "PASS (32 columns)"
else
  report_fail V04 "csv vmaf config + score columns" "FAIL ($(tail -1 "$LOG"))"
fi

# V05: --vmaf without --report rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/v05.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out5" --engine cpu \
      --vmaf > "$LOG" 2>&1; then
  report_fail V05 "vmaf without report rejected" "FAIL (accepted)"
elif grep -Fq -- "--vmaf requires --report (FR-41)" "$LOG"; then
  report_pass V05 "vmaf without report rejected" "PASS (explicit error)"
else
  report_fail V05 "vmaf without report rejected" "FAIL (wrong rejection)"
fi

# V06: --vmaf without --ref-dir rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/v06.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out6" --engine cpu \
      --report "$WORK/v6.json" --vmaf > "$LOG" 2>&1; then
  report_fail V06 "vmaf without ref-dir rejected" "FAIL (accepted)"
elif grep -Fq -- "--vmaf requires --ref-dir (FR-41)" "$LOG"; then
  report_pass V06 "vmaf without ref-dir rejected" "PASS (explicit error)"
else
  report_fail V06 "vmaf without ref-dir rejected" "FAIL (wrong rejection)"
fi

# V07: unknown backend rejected with the available list
TOTAL=$((TOTAL + 1))
LOG="$WORK/v07.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out7" --engine cpu \
      --report "$WORK/v7.json" --ref-dir "$SEQ/refs" --vmaf \
      --vmaf-backend nope > "$LOG" 2>&1; then
  report_fail V07 "unknown vmaf backend rejected" "FAIL (accepted)"
elif grep -Fq "unknown VMAF backend: nope (available: ffmpeg)" "$LOG"; then
  report_pass V07 "unknown vmaf backend rejected" "PASS (available list)"
else
  report_fail V07 "unknown vmaf backend rejected" "FAIL (wrong rejection)"
fi

# V08: single-frame mode rejects --vmaf
TOTAL=$((TOTAL + 1))
LOG="$WORK/v08.txt"
if "$BIN" upscale --in "$SEQ/in/f_000.ppm" --out "$WORK/v8.ppm" --engine cpu \
      --vmaf > "$LOG" 2>&1; then
  report_fail V08 "single-frame vmaf rejected" "FAIL (accepted)"
elif grep -Fq -- "--vmaf/--quality-hints need a sequence run" "$LOG"; then
  report_pass V08 "single-frame vmaf rejected" "PASS (explicit error)"
else
  report_fail V08 "single-frame vmaf rejected" "FAIL (wrong rejection)"
fi

# V09: backend failure surfaces a clear error
TOTAL=$((TOTAL + 1))
LOG="$WORK/v09.txt"
if [ "$VMAF_REAL" -eq 0 ]; then
  if MOONVSR_VMAF_STUB_FAIL=1 "$BIN" upscale --in-dir "$SEQ/in" \
        --out-dir "$WORK/out9" --engine cpu --report "$WORK/v9.json" \
        --ref-dir "$SEQ/refs" --vmaf --quiet > "$LOG" 2>&1; then
    report_fail V09 "backend failure reported" "FAIL (accepted)"
  elif grep -Fq "VMAF backend (ffmpeg) failed" "$LOG"; then
    report_pass V09 "backend failure reported" "PASS (exit status + libvmaf hint)"
  else
    report_fail V09 "backend failure reported" "FAIL (wrong rejection)"
  fi
else
  report_skip V09 "backend failure reported" "SKIP (real backend)"
fi

# V10: missing ffmpeg on PATH is explicit
TOTAL=$((TOTAL + 1))
LOG="$WORK/v10.txt"
if PATH=/nonexistent "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out10" \
      --engine cpu --report "$WORK/v10.json" --ref-dir "$SEQ/refs" --vmaf \
      --quiet > "$LOG" 2>&1; then
  report_fail V10 "missing ffmpeg rejected" "FAIL (accepted)"
elif grep -Fq "VMAF backend ffmpeg was not found on PATH" "$LOG"; then
  report_pass V10 "missing ffmpeg rejected" "PASS (explicit error)"
else
  report_fail V10 "missing ffmpeg rejected" "FAIL (wrong rejection)"
fi

# V11: --vmaf-model without --vmaf rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/v11.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out11" --engine cpu \
      --report "$WORK/v11.json" --ref-dir "$SEQ/refs" \
      --vmaf-model vmaf_v0.6.1 > "$LOG" 2>&1; then
  report_fail V11 "vmaf-model without vmaf rejected" "FAIL (accepted)"
elif grep -Fq -- "--vmaf-backend/--vmaf-model require --vmaf (FR-41)" "$LOG"; then
  report_pass V11 "vmaf-model without vmaf rejected" "PASS (explicit error)"
else
  report_fail V11 "vmaf-model without vmaf rejected" "FAIL (wrong rejection)"
fi

# V12: regression - no --vmaf/--report run unaffected
TOTAL=$((TOTAL + 1))
LOG="$WORK/v12.txt"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out12" --engine cpu --quiet > "$LOG" 2>&1 \
    && [ "$(ls "$WORK/out12" | wc -l)" -eq 4 ] \
    && ! grep -q "^vmaf" "$LOG"; then
  report_pass V12 "runs without vmaf unaffected" "PASS (4 frames, no vmaf line)"
else
  report_fail V12 "runs without vmaf unaffected" "FAIL ($(tail -1 "$LOG"))"
fi

# V13: backend frame count mismatch is rejected instead of silently reported
TOTAL=$((TOTAL + 1))
LOG="$WORK/v13.txt"
if [ "$VMAF_REAL" -eq 0 ]; then
  if MOONVSR_VMAF_STUB_DROP=1 "$BIN" upscale --in-dir "$SEQ/in" \
        --out-dir "$WORK/out13" --engine cpu --report "$WORK/v13.json" \
        --ref-dir "$SEQ/refs" --vmaf --quiet > "$LOG" 2>&1; then
    report_fail V13 "vmaf frame count mismatch rejected" "FAIL (accepted)"
  elif grep -Fq "scored 3 frames but 4 output/reference pairs were recorded" "$LOG"; then
    report_pass V13 "vmaf frame count mismatch rejected" "PASS (explicit frame mismatch)"
  else
    report_fail V13 "vmaf frame count mismatch rejected" "FAIL (wrong rejection)"
  fi
else
  report_skip V13 "vmaf frame count mismatch rejected" "SKIP (real backend)"
fi

echo "-----------------------------------------------------------------------------------------------"
MODE="stub"
if [ "$VMAF_REAL" -eq 1 ]; then MODE="real libvmaf"; fi
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-41: PASS  (%d passed, %d skipped / %d cases; backend: %s)\033[0m\n' \
    "$PASSED" "$SKIPPED" "$TOTAL" "$MODE"
  exit 0
else
  printf '\033[31mFR-41: FAIL  (%d passed, %d skipped, %d failed / %d; backend: %s)\033[0m\n' \
    "$PASSED" "$SKIPPED" "$FAILED" "$TOTAL" "$MODE"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi