#!/usr/bin/env bash
# FR-50 验收：CLI 工具的完整帮助、输入/输出/模型/倍率/配置/日志级别参数，
# 以及帮助中的示例命令可跑通。
#
#   C01  moonbit-vsr --help 完整列出命令、输入/输出/模型/倍率/配置/日志级别
#   C02  -h / help 与 --help 等价
#   C03  --version 输出版本
#   C04  upscale --help 打印帮助
#   C05  未知命令非零退出并提示
#   C06  --log-level 非法值明确拒绝
#   C07  --log-level 缺值明确拒绝
#   C08  示例命令：--in/--out/--model/--scale/--config/--log-level 跑通
#   C09  --log-level error 抑制运行摘要与进度输出
#   C10  --log-level debug 输出 debug 行
#   C11  --quiet 抑制逐帧进度但保留摘要
#   C12  --config-out 保存生效配置
#
#   tools/cli_matrix.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="$ROOT/moonbit-vsr"
if [ ! -x "$CLI" ]; then
  echo "moonbit-vsr wrapper not executable: $CLI" >&2
  exit 1
fi
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-48s %s\n' "case" "request" "detail"
echo "-------------------------------------------------------------------------------------------------"

report_pass() { PASSED=$((PASSED + 1)); printf '%-5s %-48s %s\n' "$1" "$2" "$3"; }
report_fail() { FAILED=$((FAILED + 1)); FAIL_LIST+=("$1: $3"); printf '%-5s %-48s %s\n' "$1" "$2" "$3"; }

gen_ppm() { # path w h
  python3 - "$1" "$2" "$3" <<'PYEOF'
import sys
path, W, H = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
data = bytearray()
for y in range(H):
    for x in range(W):
        data += bytes([(x * 31) % 256, (y * 47) % 256, 90])
open(path, "wb").write(b"P6\n%d %d\n255\n" % (W, H) + bytes(data))
PYEOF
}

ppm_size() { # path -> "WxH"
  python3 - "$1" <<'PYEOF'
import sys
data = open(sys.argv[1], "rb").read()
parts, i = [], 0
while len(parts) < 4:
    while data[i:i+1].isspace():
        i += 1
    j = i
    while not data[j:j+1].isspace():
        j += 1
    parts.append(data[i:j])
    i = j
print(parts[1].decode() + "x" + parts[2].decode())
PYEOF
}

# C01: complete help
TOTAL=$((TOTAL + 1))
LOG="$WORK/c01.txt"
if "$CLI" --help > "$LOG" 2>&1 \
    && grep -Fq "moonbit-vsr" "$LOG" \
    && grep -Fq "commands:" "$LOG" \
    && for flag in --in --out --model --scale --config --log-level --help; do grep -Fq -- "$flag" "$LOG" || exit 1; done; then
  report_pass C01 "--help lists CLI parameters" "PASS (all required flags)"
else
  report_fail C01 "--help lists CLI parameters" "FAIL (missing flag/help)"
fi

# C02: -h and help aliases
TOTAL=$((TOTAL + 1))
LOG="$WORK/c02.txt"
if "$CLI" -h > "$LOG" 2>&1 && grep -Fq "commands:" "$LOG" \
    && "$CLI" help > "$WORK/c02b.txt" 2>&1 && grep -Fq "commands:" "$WORK/c02b.txt"; then
  report_pass C02 "-h and help aliases" "PASS (usage printed)"
else
  report_fail C02 "-h and help aliases" "FAIL"
fi

# C03: version
TOTAL=$((TOTAL + 1))
LOG="$WORK/c03.txt"
if "$CLI" --version > "$LOG" 2>&1 && grep -Fq "moonbit-vsr 0.1.1" "$LOG"; then
  report_pass C03 "--version prints version" "PASS (moonbit-vsr 0.1.1)"
else
  report_fail C03 "--version prints version" "FAIL"
fi

# C04: upscale --help
TOTAL=$((TOTAL + 1))
LOG="$WORK/c04.txt"
if "$CLI" upscale --help > "$LOG" 2>&1 && grep -Fq "commands:" "$LOG"; then
  report_pass C04 "upscale --help prints usage" "PASS"
else
  report_fail C04 "upscale --help prints usage" "FAIL"
fi

# C05: unknown command fails
TOTAL=$((TOTAL + 1))
LOG="$WORK/c05.txt"
if "$CLI" frobnicate > "$LOG" 2>&1; then
  report_fail C05 "unknown command rejected" "FAIL (accepted)"
elif grep -Fq "unknown command: frobnicate" "$LOG"; then
  report_pass C05 "unknown command rejected" "PASS (non-zero + message)"
else
  report_fail C05 "unknown command rejected" "FAIL (wrong rejection)"
fi

# C06: invalid log level
TOTAL=$((TOTAL + 1))
LOG="$WORK/c06.txt"
if "$CLI" probe --log-level loud > "$LOG" 2>&1; then
  report_fail C06 "invalid log-level rejected" "FAIL (accepted)"
elif grep -Fq "invalid --log-level" "$LOG"; then
  report_pass C06 "invalid log-level rejected" "PASS (explicit error)"
else
  report_fail C06 "invalid log-level rejected" "FAIL (wrong rejection)"
fi

# C07: missing log-level value
TOTAL=$((TOTAL + 1))
LOG="$WORK/c07.txt"
if "$CLI" probe --log-level > "$LOG" 2>&1; then
  report_fail C07 "missing log-level value rejected" "FAIL (accepted)"
elif grep -Fq -- "--log-level requires a value" "$LOG"; then
  report_pass C07 "missing log-level value rejected" "PASS (explicit error)"
else
  report_fail C07 "missing log-level value rejected" "FAIL (wrong rejection)"
fi

# C08: example command with in/out/model/scale/config/log-level
TOTAL=$((TOTAL + 1))
gen_ppm "$WORK/in.ppm" 8 6
cat > "$WORK/pipeline.cfg" <<'EOF'
engine = cpu
scale = 2
sharpen = 0.0
temporal = 0
window = 1
EOF
LOG="$WORK/c08.txt"
if "$CLI" upscale --in "$WORK/in.ppm" --out "$WORK/out.ppm" \
      --model fast --scale 2 --config "$WORK/pipeline.cfg" \
      --config-out "$WORK/effective.cfg" --log-level info > "$LOG" 2>&1 \
    && [ -f "$WORK/out.ppm" ] \
    && [ "$(ppm_size "$WORK/out.ppm")" = "16x12" ] \
    && [ -f "$WORK/effective.cfg" ]; then
  report_pass C08 "example command runs end-to-end" "PASS (8x6 -> 16x12, config saved)"
else
  report_fail C08 "example command runs end-to-end" "FAIL ($(tail -1 "$LOG"))"
fi

# Prepare a small sequence for log-level / quiet cases
mkdir -p "$WORK/seq"
gen_ppm "$WORK/seq/f_000.ppm" 8 6
gen_ppm "$WORK/seq/f_001.ppm" 8 6
COMMON="--engine cpu --scale 1 --model fast --sharpen 0 --temporal 0 --window 1"

# C09: --log-level error suppresses summaries/progress
TOTAL=$((TOTAL + 1))
LOG="$WORK/c09.txt"
if "$CLI" upscale --in-dir "$WORK/seq" --out-dir "$WORK/out9" $COMMON \
      --log-level error > "$LOG" 2>&1 \
    && [ "$(ls "$WORK/out9" | wc -l)" -eq 2 ] \
    && ! grep -Eq "config  :|summary :|frame |device  :|batch   :" "$LOG"; then
  report_pass C09 "--log-level error quiet run" "PASS (2 frames, no info lines)"
else
  report_fail C09 "--log-level error quiet run" "FAIL ($(tail -1 "$LOG"))"
fi

# C10: --log-level debug prints debug line
TOTAL=$((TOTAL + 1))
LOG="$WORK/c10.txt"
if "$CLI" upscale --in "$WORK/in.ppm" --out "$WORK/out10.ppm" $COMMON \
      --log-level debug > "$LOG" 2>&1 \
    && grep -Fq "debug   : command=upscale log-level=debug" "$LOG"; then
  report_pass C10 "--log-level debug prints diagnostics" "PASS (debug line)"
else
  report_fail C10 "--log-level debug prints diagnostics" "FAIL ($(tail -1 "$LOG"))"
fi

# C11: --quiet suppresses per-frame but keeps summary
TOTAL=$((TOTAL + 1))
LOG="$WORK/c11.txt"
if "$CLI" upscale --in-dir "$WORK/seq" --out-dir "$WORK/out11" $COMMON \
      --quiet --log-level info > "$LOG" 2>&1 \
    && ! grep -Eq "frame [0-9]+/" "$LOG" \
    && grep -Fq "summary :" "$LOG"; then
  report_pass C11 "--quiet keeps only summary" "PASS (no per-frame lines)"
else
  report_fail C11 "--quiet keeps only summary" "FAIL"
fi

# C12: --config-out writes the effective config
TOTAL=$((TOTAL + 1))
LOG="$WORK/c12.txt"
if "$CLI" upscale --in "$WORK/in.ppm" --out "$WORK/out12.ppm" \
      --model fast --scale 2 --config "$WORK/pipeline.cfg" \
      --config-out "$WORK/c12.cfg" --log-level info > "$LOG" 2>&1 \
    && grep -Fq "scale = 2" "$WORK/c12.cfg" \
    && grep -Fq "engine = cpu" "$WORK/c12.cfg"; then
  report_pass C12 "--config-out saves effective config" "PASS"
else
  report_fail C12 "--config-out saves effective config" "FAIL"
fi

echo "-------------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-50: PASS  (%d/%d cases: CLI help + parameters + example)\033[0m\n' "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-50: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi