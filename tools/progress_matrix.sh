#!/usr/bin/env bash
# FR-52 验收：长任务进度百分比 + 剩余时间估计，以及结构化日志
#
#   P01  dir 模式文本进度：百分比、avg、ETA、百分比单调递增到 100%
#   P02  dir 模式结束摘要仍输出
#   P03  raw 模式文本进度：百分比、avg、ETA、raw -> ppm
#   P04  --log-format json：进度事件为结构化 JSON（event/percent/eta_ms）
#   P05  JSON 模式普通运行日志为 level/message 结构
#   P06  JSON 模式错误日志为结构化对象
#   P07  非法 --log-format 明确拒绝
#   P08  --log-format 缺值明确拒绝
#   P09  --log-level error 抑制进度输出
#   P10  --quiet 抑制逐帧进度但保留摘要
#   P11  --help 列出 --log-format
#   P12  --quiet + JSON：无 progress 事件，但有 summary 事件
#   P13  raw + JSON：进度事件结构化且到达 100%
#
#   tools/progress_matrix.sh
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
CLI="$ROOT/moonbit-vsr"
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gen_seq() { # dir count w h
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import os, sys
d, n, W, H = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
os.makedirs(d, exist_ok=True)
for i in range(n):
    data = bytearray()
    for y in range(H):
        for x in range(W):
            data += bytes([(x * 3 + i * 9) % 256, (y * 5 + i * 7) % 256, 120])
    open(os.path.join(d, "f_%03d.ppm" % i), "wb").write(
        b"P6\n%d %d\n255\n" % (W, H) + bytes(data))
PYEOF
}

gen_raw() { # path count w h
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import sys
path, n, W, H = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
data = bytearray()
for i in range(n):
    for y in range(H):
        for x in range(W):
            data += bytes([(x * 7 + i * 3) % 256, (y * 9) % 256, 80])
open(path, "wb").write(bytes(data))
PYEOF
}

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-48s %s\n' "case" "request" "detail"
echo "-------------------------------------------------------------------------------------------------"

report_pass() { PASSED=$((PASSED + 1)); printf '%-5s %-48s %s\n' "$1" "$2" "$3"; }
report_fail() { FAILED=$((FAILED + 1)); FAIL_LIST+=("$1: $3"); printf '%-5s %-48s %s\n' "$1" "$2" "$3"; }

SEQ="$WORK/seq"
gen_seq "$SEQ" 8 64 48
RAWF="$WORK/frames.rgb"
gen_raw "$RAWF" 4 16 12
COMMON="--engine cpu --scale 1 --model fast --sharpen 0 --temporal 0 --window 1"

# P01/P02: text dir progress + summary
TOTAL=$((TOTAL + 1))
LOG="$WORK/p01.txt"
if "$BIN" upscale --in-dir "$SEQ" --out-dir "$WORK/out1" $COMMON > "$LOG" 2>&1 \
    && python3 - "$LOG" <<'PY'
import re, sys
lines = open(sys.argv[1]).read().splitlines()
prog = [l for l in lines if re.match(r"frame \d+/\d+ \(\d+%\)", l)]
assert len(prog) == 8, prog
pct = [int(re.search(r"\((\d+)%\)", l).group(1)) for l in prog]
assert pct == sorted(pct), pct
assert pct[-1] == 100, pct
assert all("avg " in l and "eta " in l for l in prog), prog
assert any(l.startswith("summary : ") for l in lines), lines
PY
then
  report_pass P01 "dir progress: percent + avg + eta" "PASS (monotonic to 100%, summary present)"
else
  report_fail P01 "dir progress: percent + avg + eta" "FAIL ($(tail -1 "$LOG"))"
fi

TOTAL=$((TOTAL + 1))
LOG="$WORK/p02.txt"
if "$BIN" upscale --in-dir "$SEQ" --out-dir "$WORK/out2" $COMMON --quiet > "$LOG" 2>&1 \
    && ! grep -Eq "^frame [0-9]+/" "$LOG" \
    && grep -Fq "summary : " "$LOG"; then
  report_pass P02 "--quiet keeps summary only" "PASS (no per-frame lines)"
else
  report_fail P02 "--quiet keeps summary only" "FAIL"
fi

# P03: raw text progress
TOTAL=$((TOTAL + 1))
LOG="$WORK/p03.txt"
if "$BIN" upscale --in-raw "$RAWF" --raw-format rgb24 --width 16 --height 12 \
      --out-dir "$WORK/out3" $COMMON > "$LOG" 2>&1 \
    && python3 - "$LOG" <<'PY'
import re, sys
lines = open(sys.argv[1]).read().splitlines()
prog = [l for l in lines if re.match(r"frame \d+/\d+ \(\d+%\)", l)]
assert len(prog) == 4, prog
assert int(re.search(r"\((\d+)%\)", prog[-1]).group(1)) == 100
assert all("avg " in l and "eta " in l and "raw -> " in l for l in prog), prog
PY
then
  report_pass P03 "raw progress: percent + eta + sink" "PASS (4/4, raw -> ppm)"
else
  report_fail P03 "raw progress: percent + eta + sink" "FAIL ($(tail -1 "$LOG"))"
fi

# P04/P05: JSON progress + structured runtime logs
TOTAL=$((TOTAL + 1))
LOG="$WORK/p04.txt"
if "$BIN" upscale --in-dir "$SEQ" --out-dir "$WORK/out4" $COMMON \
      --log-format json > "$LOG" 2>&1 \
    && python3 - "$LOG" <<'PY'
import json, sys
lines = [l for l in open(sys.argv[1]).read().splitlines() if l.strip()]
objs = [json.loads(l) for l in lines]
assert all(isinstance(o, dict) for o in objs), objs
prog = [o for o in objs if o.get("event") == "progress"]
assert len(prog) == 8, prog
for key in ("phase", "done", "total", "percent", "frame_ms", "avg_ms", "eta_ms"):
    assert all(key in o for o in prog), key
assert prog[-1]["done"] == 8 and prog[-1]["percent"] == 100.0, prog[-1]
PY
then
  report_pass P04 "json progress events are structured" "PASS (8 events, numeric fields)"
else
  report_fail P04 "json progress events are structured" "FAIL ($(tail -1 "$LOG"))"
fi

TOTAL=$((TOTAL + 1))
LOG="$WORK/p05.txt"
if "$BIN" upscale --in-dir "$SEQ" --out-dir "$WORK/out5" $COMMON \
      --log-format json > "$LOG" 2>&1 \
    && python3 - "$LOG" <<'PY'
import json, sys
objs = [json.loads(l) for l in open(sys.argv[1]).read().splitlines() if l.strip()]
plain = [o for o in objs if "event" not in o]
assert plain, objs
assert all(o.get("level") in ("info", "warn", "debug") for o in plain), plain
assert any("config  :" in o.get("message", "") for o in plain), plain
assert any("summary :" in o.get("message", "") for o in plain), plain
PY
then
  report_pass P05 "json runtime logs have level/message" "PASS (config + summary structured)"
else
  report_fail P05 "json runtime logs have level/message" "FAIL"
fi

# P06: JSON error line
TOTAL=$((TOTAL + 1))
LOG="$WORK/p06.txt"
if "$BIN" frobnicate --log-format json > "$LOG" 2>&1; then
  report_fail P06 "json error is structured" "FAIL (accepted)"
elif python3 - "$LOG" <<'PY'
import json, sys
line = open(sys.argv[1]).read().splitlines()[0]
o = json.loads(line)
assert o.get("level") == "error" and "unknown command" in o.get("message", ""), o
PY
then
  report_pass P06 "json error is structured" "PASS (level=error)"
else
  report_fail P06 "json error is structured" "FAIL (wrong output)"
fi

# P07/P08: log-format validation
TOTAL=$((TOTAL + 1))
LOG="$WORK/p07.txt"
if "$BIN" probe --log-format xml > "$LOG" 2>&1; then
  report_fail P07 "invalid log-format rejected" "FAIL (accepted)"
elif grep -Fq "invalid --log-format" "$LOG"; then
  report_pass P07 "invalid log-format rejected" "PASS (text|json hint)"
else
  report_fail P07 "invalid log-format rejected" "FAIL (wrong rejection)"
fi

TOTAL=$((TOTAL + 1))
LOG="$WORK/p08.txt"
if "$BIN" probe --log-format > "$LOG" 2>&1; then
  report_fail P08 "missing log-format value rejected" "FAIL (accepted)"
elif grep -Fq -- "--log-format requires a value" "$LOG"; then
  report_pass P08 "missing log-format value rejected" "PASS (explicit error)"
else
  report_fail P08 "missing log-format value rejected" "FAIL (wrong rejection)"
fi

# P09: --log-level error suppresses progress
TOTAL=$((TOTAL + 1))
LOG="$WORK/p09.txt"
if "$BIN" upscale --in-dir "$SEQ" --out-dir "$WORK/out9" $COMMON \
      --log-level error > "$LOG" 2>&1 \
    && [ "$(ls "$WORK/out9" | wc -l)" -eq 8 ] \
    && ! grep -Eq "^frame |^summary :|^config  :" "$LOG"; then
  report_pass P09 "error log-level suppresses progress" "PASS (8 frames, no info lines)"
else
  report_fail P09 "error log-level suppresses progress" "FAIL"
fi

# P10: help documents log format
TOTAL=$((TOTAL + 1))
LOG="$WORK/p10.txt"
if "$CLI" --help > "$LOG" 2>&1 && grep -Fq -- "--log-format text|json" "$LOG"; then
  report_pass P10 "help documents log-format" "PASS (text|json)"
else
  report_fail P10 "help documents log-format" "FAIL (missing in help)"
fi

# P11: quiet + JSON -> no progress, but summary event remains
TOTAL=$((TOTAL + 1))
LOG="$WORK/p11.txt"
if "$BIN" upscale --in-dir "$SEQ" --out-dir "$WORK/out11" $COMMON \
      --quiet --log-format json > "$LOG" 2>&1 \
    && ! grep -Fq '"event":"progress"' "$LOG" \
    && python3 - "$LOG" <<'PY'
import json, sys
objs = [json.loads(l) for l in open(sys.argv[1]).read().splitlines() if l.strip()]
assert any("summary :" in o.get("message", "") for o in objs), objs
PY
then
  report_pass P11 "quiet + json keeps summary event" "PASS (no progress event)"
else
  report_fail P11 "quiet + json keeps summary event" "FAIL"
fi

# P12: raw + JSON progress
TOTAL=$((TOTAL + 1))
LOG="$WORK/p12.txt"
if "$BIN" upscale --in-raw "$RAWF" --raw-format rgb24 --width 16 --height 12 \
      --out-dir "$WORK/out12" $COMMON --log-format json > "$LOG" 2>&1 \
    && python3 - "$LOG" <<'PY'
import json, sys
objs = [json.loads(l) for l in open(sys.argv[1]).read().splitlines() if l.strip()]
prog = [o for o in objs if o.get("event") == "progress"]
assert len(prog) == 4, prog
assert prog[-1]["done"] == 4 and prog[-1]["percent"] == 100.0, prog[-1]
assert prog[-1]["phase"] == "raw", prog[-1]
assert "raw -> " in prog[-1]["detail"], prog[-1]
PY
then
  report_pass P12 "raw json progress is structured" "PASS (phase=raw, 4 events)"
else
  report_fail P12 "raw json progress is structured" "FAIL"
fi

echo "-------------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-52: PASS  (%d/%d cases: percent + ETA + structured logs)\033[0m\n' "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-52: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi