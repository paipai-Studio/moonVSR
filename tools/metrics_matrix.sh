#!/usr/bin/env bash
# FR-40 验收：有 GT 的场景计算 PSNR、SSIM；与主流工具误差在可接受范围内
#
#   M01 端到端报告：--ref-dir → JSON metrics 含 psnr_avg_db + ssim_avg，8 帧齐全
#   M02 PSNR 交叉验证：报告 psnr_avg_db 与 ffmpeg psnr filter 逐帧平均误差 <= 0.05 dB
#   M03 SSIM 交叉验证：报告 ssim_avg 与 ffmpeg ssim filter 逐帧平均误差 <= 0.005
#   M04 指标范围合理：psnr 落在 10..90 dB、ssim 落在 (0,1)
#   M05 CSV 报告携带 ssim 列（avg/min/max）
#   M06 参考尺寸不匹配 → 明确报错（含两侧分辨率说明）
#   M07 回归：无 --ref-dir 时 metrics 为 null，运行不受影响
#   M08 小于一个 8x8 窗口的 4x4 帧仍能计算 SSIM（不崩溃）
#   M09 非 8 倍数尺寸（37x23）尾部像素纳入 SSIM，仍与 ffmpeg 对齐
#
#   tools/metrics_matrix.sh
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
command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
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

# deterministic "reference" frames at the output resolution: a lossy
# nearest-neighbour upscale of the source so PSNR lands in a realistic band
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
            k = (sy * W + sx) * 3
            out += payload[k:k+3]
    with open(os.path.join(d, name), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W * scale, H * scale) + bytes(out))
PYEOF
}

ffmpeg_metric() { # metric=out|all out_frame ref_frame -> float
  local what="$1" out="$2" ref="$3" pat
  if [ "$what" = "psnr" ]; then
    pat='average:[0-9.]*'
  else
    pat='All:[0-9.]*'
  fi
  ffmpeg -hide_banner -i "$out" -i "$ref" -lavfi "$what" -f null - 2>&1 \
    | grep -o "$pat" | head -1 | cut -d: -f2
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
gen_frames "$SEQ/in" 8 32 24
gen_refs "$SEQ/in" "$WORK/ref" 2

REPORT="$WORK/metrics.json"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out" --scale 2 \
      --ref-dir "$WORK/ref" --engine cpu --report "$REPORT" --quiet \
      > "$WORK/log_M01.txt" 2>&1; then
  SUMMARY="$(python3 -c "
import json
r = json.load(open('$REPORT'))
m = r.get('metrics') or {}
print('psnr=%s ssim=%s frames=%s' % (m.get('psnr_avg_db'), m.get('ssim_avg'), m.get('frames_compared')))
")"
  PSNR="$(echo "$SUMMARY" | sed 's/.*psnr=\([^ ]*\).*/\1/')"
  SSIM="$(echo "$SUMMARY" | sed 's/.*ssim=\([^ ]*\).*/\1/')"
  FRAMES="$(echo "$SUMMARY" | sed 's/.*frames=\([^ ]*\).*/\1/')"
  TOTAL=$((TOTAL + 1))
  if [ -n "$PSNR" ] && [ "$PSNR" != "None" ] && [ -n "$SSIM" ] && [ "$SSIM" != "None" ] \
       && [ "$FRAMES" = "8" ]; then
    report_pass "M01" "report metrics psnr+ssim over 8 frames" \
      "psnr=${PSNR}dB ssim=${SSIM} frames=${FRAMES}"
  else
    report_fail "M01" "report metrics psnr+ssim over 8 frames" "summary=$SUMMARY"
  fi

  # per-frame ffmpeg cross-check on the same (output, reference) pairs
  CROSS="$(python3 - "$WORK/out" "$WORK/ref" <<'PYEOF'
import sys, os, subprocess
out, ref = sys.argv[1], sys.argv[2]
outs = sorted(f for f in os.listdir(out) if f.endswith(".ppm"))
refs = sorted(f for f in os.listdir(ref) if f.endswith(".ppm"))
psnr_sum = ssim_sum = 0.0
n = 0
for i, name in enumerate(outs):
    o = os.path.join(out, name)
    r = os.path.join(ref, refs[i]) if i < len(refs) else None
    if r is None or not os.path.isfile(r):
        continue
    for what in ("psnr", "ssim"):
        p = subprocess.run(["ffmpeg", "-hide_banner", "-i", o, "-i", r,
                            "-lavfi", what, "-f", "null", "-"],
                           capture_output=True, text=True)
        import re
        key = "average:" if what == "psnr" else "All:"
        m = re.search(key + r"([0-9.]+)", p.stderr)
        if m is None:
            print("MISSING", what)
            sys.exit(0)
        if what == "psnr":
            psnr_sum += float(m.group(1))
        else:
            ssim_sum += float(m.group(1))
    n += 1
if n == 0:
    print("NO FRAMES")
else:
    print("%.6f %.6f %d" % (psnr_sum / n, ssim_sum / n, n))
PYEOF
)"
  F_PSNR="$(echo "$CROSS" | awk '{print $1}')"
  F_SSIM="$(echo "$CROSS" | awk '{print $2}')"
  F_N="$(echo "$CROSS" | awk '{print $3}')"
  if [ -n "$F_PSNR" ] && [ -n "$F_SSIM" ] && [ "$F_N" = "8" ]; then
    DIFF_PSNR="$(python3 -c "print(abs($PSNR - $F_PSNR))")"
    DIFF_SSIM="$(python3 -c "print(abs($SSIM - $F_SSIM))")"
    TOTAL=$((TOTAL + 1))
    if python3 -c "
import sys
sys.exit(0 if float('$DIFF_PSNR') <= 0.05 else 1)"; then
      report_pass "M02" "psnr vs ffmpeg (8-frame mean, <=0.05dB)" \
        "ours=${PSNR} ffmpeg=${F_PSNR} diff=${DIFF_PSNR}"
    else
      report_fail "M02" "psnr vs ffmpeg (8-frame mean, <=0.05dB)" \
        "ours=${PSNR} ffmpeg=${F_PSNR} diff=${DIFF_PSNR}"
    fi
    TOTAL=$((TOTAL + 1))
    if python3 -c "
import sys
sys.exit(0 if float('$DIFF_SSIM') <= 0.005 else 1)"; then
      report_pass "M03" "ssim vs ffmpeg (8-frame mean, <=0.005)" \
        "ours=${SSIM} ffmpeg=${F_SSIM} diff=${DIFF_SSIM}"
    else
      report_fail "M03" "ssim vs ffmpeg (8-frame mean, <=0.005)" \
        "ours=${SSIM} ffmpeg=${F_SSIM} diff=${DIFF_SSIM}"
    fi
  else
    TOTAL=$((TOTAL + 1))
    report_fail "M02" "ffmpeg cross-check ran" "result=$CROSS"
    TOTAL=$((TOTAL + 1))
    report_fail "M03" "ffmpeg cross-check ran" "result=$CROSS"
  fi

  TOTAL=$((TOTAL + 1))
  if python3 -c "
import sys
sys.exit(0 if 10.0 <= float('$PSNR') <= 90.0 and 0.0 < float('$SSIM') <= 1.0 else 1)"; then
    report_pass "M04" "metric ranges plausible" "psnr=${PSNR}dB ssim=${SSIM}"
  else
    report_fail "M04" "metric ranges plausible" "psnr=${PSNR}dB ssim=${SSIM}"
  fi

  CSV_REPORT="$WORK/metrics.csv"
  if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out_csv" --scale 2 \
        --ref-dir "$WORK/ref" --engine cpu --report "$CSV_REPORT" --quiet \
        > /dev/null 2>&1; then
    TOTAL=$((TOTAL + 1))
    if head -1 "$CSV_REPORT" | grep -q "ssim_avg,ssim_min,ssim_max"; then
      report_pass "M05" "csv report carries ssim avg/min/max" \
        "$(head -1 "$CSV_REPORT" | awk -F, '{print "col " NF}')"
    else
      report_fail "M05" "csv report carries ssim avg/min/max" "header missing"
    fi
  else
    TOTAL=$((TOTAL + 1))
    report_fail "M05" "csv report carries ssim avg/min/max" "run failed"
  fi
else
  TOTAL=$((TOTAL + 1))
  report_fail "M01" "report metrics psnr+ssim over 8 frames" "run failed"
  for m in M02 M03 M04 M05; do
    TOTAL=$((TOTAL + 1))
    report_fail "$m" "skipped (M01 failed)" "-"
  done
fi

# M06: reference size mismatch must fail with a clear message
TOTAL=$((TOTAL + 1))
mkdir -p "$WORK/ref_bad"
gen_frames "$WORK/ref_bad" 1 80 45
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out_bad" --scale 2 \
      --ref-dir "$WORK/ref_bad" --engine cpu --report "$WORK/m06.json" --quiet \
      > "$WORK/log_M06.txt" 2>&1; then
  report_fail "M06" "reference size mismatch rejected" "exit 0"
else
  if grep -q "reference frame.*must contain frames at the output resolution" "$WORK/log_M06.txt"; then
    report_pass "M06" "reference size mismatch rejected" "explicit size error"
  else
    report_fail "M06" "reference size mismatch rejected" "unclear error"
  fi
fi

# M07: no --ref-dir -> metrics stays null
TOTAL=$((TOTAL + 1))
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/out_none" --scale 2 \
      --engine cpu --report "$WORK/none.json" --quiet \
      > /dev/null 2>&1; then
  if python3 -c "
import json, sys
r = json.load(open('$WORK/none.json'))
sys.exit(0 if r.get('metrics') is None else 1)"; then
    report_pass "M07" "no --ref-dir keeps metrics null" "metrics: null"
  else
    report_fail "M07" "no --ref-dir keeps metrics null" "metrics present"
  fi
else
  report_fail "M07" "no --ref-dir keeps metrics null" "run failed"
fi

# M08: images smaller than one 8x8 window still produce a valid SSIM
TOTAL=$((TOTAL + 1))
mkdir -p "$WORK/tiny"
gen_frames "$WORK/tiny" 1 4 4
if "$BIN" upscale --in-dir "$WORK/tiny" --out-dir "$WORK/tiny_out" --scale 1 \
      --model fast --window 1 --temporal 0 --sharpen 0 \
      --ref-dir "$WORK/tiny" --engine cpu --report "$WORK/tiny.json" --quiet \
      > "$WORK/log_M08.txt" 2>&1 \
    && python3 -c "
import json
m = json.load(open('$WORK/tiny.json'))['metrics']
assert m is not None and m['frames_compared'] == 1, m
assert m['ssim_avg'] > 0.999999, m
assert m['ssim_min'] > 0.999999 and m['ssim_max'] > 0.999999, m
"; then
  report_pass "M08" "ssim handles images below one window" "4x4 frames, ssim=1"
else
  report_fail "M08" "ssim handles images below one window" "FAIL ($(tail -1 "$WORK/log_M08.txt"))"
fi

# M09: dimensions that are not multiples of 8 keep their tail pixels
TOTAL=$((TOTAL + 1))
mkdir -p "$WORK/odd"
gen_frames "$WORK/odd/in" 2 37 23
gen_refs "$WORK/odd/in" "$WORK/odd/ref" 2
if "$BIN" upscale --in-dir "$WORK/odd/in" --out-dir "$WORK/odd/out" --scale 2 \
      --ref-dir "$WORK/odd/ref" --engine cpu --report "$WORK/odd.json" --quiet \
      > "$WORK/log_M09.txt" 2>&1 \
    && python3 -c "
import json
m = json.load(open('$WORK/odd.json'))['metrics']
assert m['frames_compared'] == 2, m
assert 0.0 < m['ssim_min'] <= m['ssim_avg'] <= m['ssim_max'] <= 1.0, m
"; then
  ODD_PSNR=0.0
  ODD_SSIM=0.0
  for i in 0 1; do
    name="f_$(printf '%03d' "$i").ppm"
    p="$(ffmpeg_metric psnr "$WORK/odd/out/$name" "$WORK/odd/ref/$name")"
    s="$(ffmpeg_metric ssim "$WORK/odd/out/$name" "$WORK/odd/ref/$name")"
    ODD_PSNR="$(python3 -c "print($ODD_PSNR + $p)")"
    ODD_SSIM="$(python3 -c "print($ODD_SSIM + $s)")"
  done
  M09_OK="$(python3 - "$WORK/odd.json" "$ODD_PSNR" "$ODD_SSIM" <<'PYEOF'
import json, sys
m = json.load(open(sys.argv[1]))['metrics']
psnr = float(sys.argv[2]) / 2
ssim = float(sys.argv[3]) / 2
ok = abs(m['psnr_avg_db'] - psnr) <= 0.05 and abs(m['ssim_avg'] - ssim) <= 0.02
print('ok' if ok else 'drift psnr=%.6f/%.6f ssim=%.6f/%.6f' % (m['psnr_avg_db'], psnr, m['ssim_avg'], ssim))
PYEOF
)"
  if [ "$M09_OK" = "ok" ]; then
    report_pass "M09" "non-8-multiple frames match ffmpeg" "37x23 -> 74x46 (tail window overlap)"
  else
    report_fail "M09" "non-8-multiple frames match ffmpeg" "$M09_OK"
  fi
else
  report_fail "M09" "non-8-multiple frames match ffmpeg" "FAIL ($(tail -1 "$WORK/log_M09.txt"))"
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-40: PASS  (%d/%d cases: PSNR/SSIM computed with GT and cross-checked against ffmpeg)\033[0m\n' \
    "$PASSED" "$TOTAL"
else
  printf '\033[31mFR-40: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  printf 'failed:\n'
  for f in "${FAIL_LIST[@]}"; do
    printf '  - %s\n' "$f"
  done
  exit 1
fi
