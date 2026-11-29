#!/usr/bin/env bash
# FR-51 验收：JSON/YAML 配置文件、命令行覆盖优先级与 config-out 闭环
#
#   J01  JSON 扁平配置生效（scale/sharpen/engine/window）
#   J02  YAML 配置（注释、引号、嵌套 pipeline 块）生效
#   J03  显式 CLI --scale 覆盖 JSON 配置
#   J04  配置文件覆盖 quality 预设
#   J05  JSON 嵌套 pipeline 块覆盖顶层同名键
#   J06  非法 JSON 明确拒绝（含来源文件）
#   J07  JSON 非标量值明确拒绝
#   J08  YAML 缩进/行格式错误明确拒绝（含行号）
#   J09  未知配置键明确拒绝
#   J10  config-out .json 可加载复现
#   J11  config-out .yaml 可加载复现
#   J12  旧式 key = value（.cfg）保持兼容
#   J13  --help 列出 JSON/YAML 配置格式
#
#   tools/config_format_matrix.sh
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

ppm_size() { # path -> WxH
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

config_line() { # log -> "config  : ..." line
  grep -m1 "^config  : " "$1" || true
}

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-48s %s\n' "case" "request" "detail"
echo "-------------------------------------------------------------------------------------------------"

report_pass() { PASSED=$((PASSED + 1)); printf '%-5s %-48s %s\n' "$1" "$2" "$3"; }
report_fail() { FAILED=$((FAILED + 1)); FAIL_LIST+=("$1: $3"); printf '%-5s %-48s %s\n' "$1" "$2" "$3"; }

IN="$WORK/in.ppm"
gen_ppm "$IN" 8 6

# J01: flat JSON config
TOTAL=$((TOTAL + 1))
cat > "$WORK/flat.json" <<'EOF'
{"engine":"cpu","scale":2,"sharpen":0.0,"temporal":0,"window":1}
EOF
LOG="$WORK/j01.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j01.ppm" --config "$WORK/flat.json" > "$LOG" 2>&1 \
    && [ "$(ppm_size "$WORK/j01.ppm")" = "16x12" ] \
    && config_line "$LOG" | grep -Fq "scale=2" \
    && config_line "$LOG" | grep -Fq "sharpen=0 "; then
  report_pass J01 "json flat config applied" "PASS (16x12, scale/sharpen from json)"
else
  report_fail J01 "json flat config applied" "FAIL ($(tail -1 "$LOG"))"
fi

# J02: YAML with comments, quotes and nested pipeline
TOTAL=$((TOTAL + 1))
cat > "$WORK/nested.yaml" <<'EOF'
# FR-51 YAML
engine: "cpu"
scale: 2
sharpen: 0.0
temporal: 0
window: 1
pipeline:
  scale: 3
  sharpen: 0.25
EOF
LOG="$WORK/j02.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j02.ppm" --config "$WORK/nested.yaml" > "$LOG" 2>&1 \
    && [ "$(ppm_size "$WORK/j02.ppm")" = "24x18" ] \
    && config_line "$LOG" | grep -Fq "scale=3" \
    && config_line "$LOG" | grep -Fq "sharpen=0.25"; then
  report_pass J02 "yaml config with nested section" "PASS (24x18, nested overrides)"
else
  report_fail J02 "yaml config with nested section" "FAIL ($(tail -1 "$LOG"))"
fi

# J03: CLI --scale overrides config
TOTAL=$((TOTAL + 1))
cat > "$WORK/override.json" <<'EOF'
{"engine":"cpu","scale":3,"sharpen":0.0,"temporal":0,"window":1}
EOF
LOG="$WORK/j03.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j03.ppm" --config "$WORK/override.json" \
      --scale 2 > "$LOG" 2>&1 \
    && [ "$(ppm_size "$WORK/j03.ppm")" = "16x12" ] \
    && config_line "$LOG" | grep -Fq "scale=2"; then
  report_pass J03 "cli flag overrides config" "PASS (scale=2 wins over json scale=3)"
else
  report_fail J03 "cli flag overrides config" "FAIL ($(tail -1 "$LOG"))"
fi

# J04: config overrides quality preset
TOTAL=$((TOTAL + 1))
cat > "$WORK/preset.json" <<'EOF'
{"quality":"speed","engine":"cpu","scale":2,"sharpen":0.5,"temporal":0,"window":1}
EOF
LOG="$WORK/j04.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j04.ppm" --config "$WORK/preset.json" > "$LOG" 2>&1 \
    && config_line "$LOG" | grep -Fq "quality=speed" \
    && config_line "$LOG" | grep -Fq "sharpen=0.5"; then
  report_pass J04 "config overrides quality preset" "PASS (speed preset + sharpen=0.5)"
else
  report_fail J04 "config overrides quality preset" "FAIL ($(tail -1 "$LOG"))"
fi

# J05: JSON nested pipeline overrides top-level
TOTAL=$((TOTAL + 1))
cat > "$WORK/json_nested.json" <<'EOF'
{"engine":"cpu","scale":2,"sharpen":0.0,"temporal":0,"window":1,
 "pipeline":{"scale":3,"sharpen":0.25}}
EOF
LOG="$WORK/j05.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j05.ppm" --config "$WORK/json_nested.json" > "$LOG" 2>&1 \
    && [ "$(ppm_size "$WORK/j05.ppm")" = "24x18" ] \
    && config_line "$LOG" | grep -Fq "scale=3"; then
  report_pass J05 "json nested block overrides top" "PASS (scale=3)"
else
  report_fail J05 "json nested block overrides top" "FAIL ($(tail -1 "$LOG"))"
fi

# J06: invalid JSON rejected with source path
TOTAL=$((TOTAL + 1))
printf '{' > "$WORK/bad.json"
LOG="$WORK/j06.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j06.ppm" --config "$WORK/bad.json" > "$LOG" 2>&1; then
  report_fail J06 "invalid json rejected" "FAIL (accepted)"
elif grep -Fq "invalid JSON config" "$LOG" && grep -Fq "bad.json" "$LOG"; then
  report_pass J06 "invalid json rejected" "PASS (source + parse error)"
else
  report_fail J06 "invalid json rejected" "FAIL (wrong rejection)"
fi

# J07: non-scalar JSON value rejected
TOTAL=$((TOTAL + 1))
printf '{"scale":[2]}' > "$WORK/array.json"
LOG="$WORK/j07.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j07.ppm" --config "$WORK/array.json" > "$LOG" 2>&1; then
  report_fail J07 "json array value rejected" "FAIL (accepted)"
elif grep -Fq "string, number or boolean" "$LOG"; then
  report_pass J07 "json array value rejected" "PASS (explicit type error)"
else
  report_fail J07 "json array value rejected" "FAIL (wrong rejection)"
fi

# J08: YAML indentation error reports a line
TOTAL=$((TOTAL + 1))
printf '  scale: 2\n' > "$WORK/bad.yaml"
LOG="$WORK/j08.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j08.ppm" --config "$WORK/bad.yaml" > "$LOG" 2>&1; then
  report_fail J08 "yaml indent error rejected" "FAIL (accepted)"
elif grep -Fq "bad.yaml:1" "$LOG" && grep -Fq "indented entry requires" "$LOG"; then
  report_pass J08 "yaml indent error rejected" "PASS (line + hint)"
else
  report_fail J08 "yaml indent error rejected" "FAIL (wrong rejection)"
fi

# J09: unknown key rejected
TOTAL=$((TOTAL + 1))
printf '{"bogus":1}' > "$WORK/unknown.json"
LOG="$WORK/j09.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j09.ppm" --config "$WORK/unknown.json" > "$LOG" 2>&1; then
  report_fail J09 "unknown config key rejected" "FAIL (accepted)"
elif grep -Fq "unknown config key: bogus" "$LOG"; then
  report_pass J09 "unknown config key rejected" "PASS (explicit error)"
else
  report_fail J09 "unknown config key rejected" "FAIL (wrong rejection)"
fi

# J10: config-out JSON roundtrip
TOTAL=$((TOTAL + 1))
LOG="$WORK/j10a.txt"
LOG2="$WORK/j10b.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j10a.ppm" --engine cpu --scale 2 \
      --sharpen 0.4 --config-out "$WORK/eff.json" --log-level info > "$LOG" 2>&1 \
    && "$BIN" upscale --in "$IN" --out "$WORK/j10b.ppm" --config "$WORK/eff.json" \
      --log-level info > "$LOG2" 2>&1 \
    && [ "$(config_line "$LOG")" = "$(config_line "$LOG2")" ] \
    && [ "$(ppm_size "$WORK/j10a.ppm")" = "$(ppm_size "$WORK/j10b.ppm")" ]; then
  report_pass J10 "config-out json reloads identically" "PASS (same config + size)"
else
  report_fail J10 "config-out json reloads identically" "FAIL"
fi

# J11: config-out YAML roundtrip
TOTAL=$((TOTAL + 1))
LOG="$WORK/j11a.txt"
LOG2="$WORK/j11b.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j11a.ppm" --engine cpu --scale 2 \
      --sharpen 0.4 --config-out "$WORK/eff.yaml" --log-level info > "$LOG" 2>&1 \
    && "$BIN" upscale --in "$IN" --out "$WORK/j11b.ppm" --config "$WORK/eff.yaml" \
      --log-level info > "$LOG2" 2>&1 \
    && [ "$(config_line "$LOG")" = "$(config_line "$LOG2")" ] \
    && [ "$(ppm_size "$WORK/j11a.ppm")" = "$(ppm_size "$WORK/j11b.ppm")" ]; then
  report_pass J11 "config-out yaml reloads identically" "PASS (same config + size)"
else
  report_fail J11 "config-out yaml reloads identically" "FAIL"
fi

# J12: legacy key=value config remains supported
TOTAL=$((TOTAL + 1))
cat > "$WORK/legacy.cfg" <<'EOF'
# legacy FR-12 config
engine = cpu
scale = 2
sharpen = 0.1
temporal = 0
window = 1
EOF
LOG="$WORK/j12.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/j12.ppm" --config "$WORK/legacy.cfg" > "$LOG" 2>&1 \
    && [ "$(ppm_size "$WORK/j12.ppm")" = "16x12" ] \
    && config_line "$LOG" | grep -Fq "sharpen=0.1"; then
  report_pass J12 "legacy cfg still supported" "PASS (FR-12 compatible)"
else
  report_fail J12 "legacy cfg still supported" "FAIL ($(tail -1 "$LOG"))"
fi

# J13: help documents JSON/YAML formats
TOTAL=$((TOTAL + 1))
LOG="$WORK/j13.txt"
if "$CLI" --help > "$LOG" 2>&1 \
    && grep -Fq ".json" "$LOG" \
    && grep -Fq ".yaml/.yml" "$LOG"; then
  report_pass J13 "help documents config formats" "PASS (.json + .yaml/.yml)"
else
  report_fail J13 "help documents config formats" "FAIL (missing format docs)"
fi

echo "-------------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-51: PASS  (%d/%d cases: JSON/YAML config + priority + roundtrip)\033[0m\n' "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-51: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi