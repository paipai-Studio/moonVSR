#!/usr/bin/env bash
# FR-54 验收：MoonBit SDK 以库形式暴露核心能力，并提供最小可运行示例
#
#   S01  examples/sdk_upscale 构建产物存在（最小可运行示例）
#   S02  单帧端到端：SDK 示例读 PPM → 模型 x2 → 输出尺寸 2 倍、PPM 合法
#   S03  --scale 校验：匹配通过，不匹配明确报错（含两侧尺寸）
#   S04  目录 API：N 帧输入 → N 帧输出，尺寸正确
#   S05  与 CLI infer 像素一致（SDK 复用同一推理核心）
#   S06  ONNX 模型路径（NCHW identity）可用
#   S07  非法 --precision 明确拒绝
#   S08  不存在的模型明确失败
#   S09  缺少参数时打印 usage 并非零退出
#
#   tools/sdk_matrix.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pick_newest() {
  local a="$1" b="$2"
  if [ -x "$a" ] && [ -x "$b" ]; then
    if [ "$b" -nt "$a" ]; then echo "$b"; else echo "$a"; fi
  elif [ -x "$a" ]; then
    echo "$a"
  elif [ -x "$b" ]; then
    echo "$b"
  fi
}

SDK_BIN="${MOONVSR_SDK_BIN:-}"
if [ -z "$SDK_BIN" ]; then
  SDK_BIN="$(pick_newest \
    "$ROOT/_build/native/release/build/examples/sdk_upscale/sdk_upscale.exe" \
    "$ROOT/_build/native/debug/build/examples/sdk_upscale/sdk_upscale.exe")"
fi
BIN="$(pick_newest \
  "$ROOT/_build/native/release/build/cmd/main/main.exe" \
  "$ROOT/_build/native/debug/build/cmd/main/main.exe")"

if [ -z "$SDK_BIN" ] || [ ! -x "$SDK_BIN" ]; then
  echo "sdk example binary not found. Run: moon build --target native" >&2
  exit 1
fi
if [ -z "$BIN" ] || [ ! -x "$BIN" ]; then
  echo "moonVSR binary not found. Run: moon build --target native" >&2
  exit 1
fi
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

MODEL="$ROOT/fixtures/models/sample_unsharp_v1.json"
ONNX="$ROOT/fixtures/models/identity_nchw_v1.onnx"
for f in "$MODEL" "$ONNX"; do
  [ -f "$f" ] || { echo "missing fixture: $f" >&2; exit 2; }
done

gen_frame() { # path w h
  python3 - "$1" "$2" "$3" <<'PYEOF'
import sys
path, W, H = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
data = bytearray()
for y in range(H):
    for x in range(W):
        data += bytes([(x * 40) % 256, (y * 50) % 256, (x * y + 30) % 256])
with open(path, "wb") as f:
    f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(data))
PYEOF
}

ppm_info() { # path -> "w h payload_sha"
  python3 - "$1" <<'PYEOF'
import sys, hashlib
data = open(sys.argv[1], "rb").read()
parts = []
i = 0
while len(parts) < 4:
    while data[i:i+1].isspace():
        i += 1
    if data[i:i+1] == b'#':
        while data[i:i+1] not in (b'\n', b''):
            i += 1
        continue
    k = i
    while not data[k:k+1].isspace():
        k += 1
    parts.append(data[i:k])
    i = k
while data[i:i+1].isspace():
    i += 1
W, H = int(parts[1]), int(parts[2])
payload = data[i:i + W * H * 3]
print("%d %d %s" % (W, H, hashlib.sha256(payload).hexdigest()))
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

gen_frame "$WORK/in.ppm" 6 4

# S01: example binary exists
TOTAL=$((TOTAL + 1))
report_pass "S01" "SDK example binary built" "$(basename "$SDK_BIN")"

# S02: single-frame end to end
TOTAL=$((TOTAL + 1))
LOG="$WORK/s02.txt"
if "$SDK_BIN" --model "$MODEL" --in "$WORK/in.ppm" --out "$WORK/out.ppm" \
      > "$LOG" 2>&1 \
    && grep -q "frame   :" "$LOG" \
    && [ "$(ppm_info "$WORK/out.ppm" | awk '{print $1"x"$2}')" = "12x8" ]; then
  report_pass "S02" "single frame 6x4 -> 12x8" "PASS (2x output, valid PPM)"
else
  report_fail "S02" "single frame 6x4 -> 12x8" "FAIL ($(tail -1 "$LOG"))"
fi

# S03: --scale check passes on match, rejects on mismatch
TOTAL=$((TOTAL + 1))
LOG="$WORK/s03.txt"
if "$SDK_BIN" --model "$MODEL" --in "$WORK/in.ppm" --out "$WORK/out_s2.ppm" \
      --scale 2 > /dev/null 2>&1 \
    && ! "$SDK_BIN" --model "$MODEL" --in "$WORK/in.ppm" --out "$WORK/out_s3.ppm" \
      --scale 3 > "$LOG" 2>&1 \
    && grep -q "does not match scale" "$LOG"; then
  report_pass "S03" "scale check accepts 2, rejects 3" "PASS (explicit mismatch error)"
else
  report_fail "S03" "scale check accepts 2, rejects 3" "FAIL ($(tail -1 "$LOG"))"
fi

# S04: directory API
TOTAL=$((TOTAL + 1))
LOG="$WORK/s04.txt"
mkdir -p "$WORK/frames"
for i in 0 1 2; do
  gen_frame "$WORK/frames/f_00$i.ppm" 6 4
done
if "$SDK_BIN" --model "$MODEL" --in-dir "$WORK/frames" --out-dir "$WORK/outdir" \
      > "$LOG" 2>&1 \
    && grep -q "dir     : 3 frames" "$LOG" \
    && [ "$(ls "$WORK/outdir"/*.ppm | wc -l)" -eq 3 ] \
    && [ "$(ppm_info "$WORK/outdir/f_001.ppm" | awk '{print $1"x"$2}')" = "12x8" ]; then
  report_pass "S04" "directory API 3 frames in -> 3 out" "PASS (12x8 each)"
else
  report_fail "S04" "directory API 3 frames in -> 3 out" "FAIL ($(tail -1 "$LOG"))"
fi

# S05: SDK output is pixel-identical to the CLI infer path
TOTAL=$((TOTAL + 1))
LOG="$WORK/s05.txt"
if "$BIN" infer --in "$WORK/in.ppm" --out "$WORK/cli.ppm" --model "$MODEL" \
      --scale 2 > "$LOG" 2>&1 \
    && [ "$(ppm_info "$WORK/out.ppm")" = "$(ppm_info "$WORK/cli.ppm")" ]; then
  report_pass "S05" "SDK output matches CLI infer pixels" "PASS (same payload sha256)"
else
  report_fail "S05" "SDK output matches CLI infer pixels" "FAIL (sdk=$(ppm_info "$WORK/out.ppm" 2>/dev/null) cli=$(ppm_info "$WORK/cli.ppm" 2>/dev/null))"
fi

# S06: ONNX (NCHW) model through the same SDK session
TOTAL=$((TOTAL + 1))
LOG="$WORK/s06.txt"
if "$SDK_BIN" --model "$ONNX" --in "$WORK/in.ppm" --out "$WORK/onnx.ppm" \
      --scale 1 > "$LOG" 2>&1 \
    && grep -qi "onnx" "$LOG" \
    && [ "$(ppm_info "$WORK/onnx.ppm" | awk '{print $1"x"$2}')" = "6x4" ]; then
  report_pass "S06" "onnx model through SDK session" "PASS (NCHW identity 6x4)"
else
  report_fail "S06" "onnx model through SDK session" "FAIL ($(tail -1 "$LOG"))"
fi

# S07: invalid precision rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/s07.txt"
if "$SDK_BIN" --model "$MODEL" --in "$WORK/in.ppm" --out "$WORK/bad.ppm" \
      --precision nope > "$LOG" 2>&1; then
  report_fail "S07" "invalid precision rejected" "FAIL (accepted)"
elif grep -qi "precision" "$LOG"; then
  report_pass "S07" "invalid precision rejected" "PASS (explicit precision error)"
else
  report_fail "S07" "invalid precision rejected" "FAIL (wrong rejection)"
fi

# S08: missing model fails explicitly
TOTAL=$((TOTAL + 1))
LOG="$WORK/s08.txt"
if "$SDK_BIN" --model "$WORK/nope.json" --in "$WORK/in.ppm" --out "$WORK/nope.ppm" \
      > "$LOG" 2>&1; then
  report_fail "S08" "missing model rejected" "FAIL (accepted)"
elif grep -q "^error: " "$LOG"; then
  report_pass "S08" "missing model rejected" "PASS (explicit error)"
else
  report_fail "S08" "missing model rejected" "FAIL (wrong rejection)"
fi

# S09: missing arguments print usage and exit non-zero
TOTAL=$((TOTAL + 1))
LOG="$WORK/s09.txt"
if "$SDK_BIN" > "$LOG" 2>&1; then
  report_fail "S09" "missing arguments rejected" "FAIL (accepted)"
elif grep -q "usage: sdk_upscale" "$LOG"; then
  report_pass "S09" "missing arguments rejected" "PASS (usage printed)"
else
  report_fail "S09" "missing arguments rejected" "FAIL (wrong rejection)"
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-54: PASS  (%d/%d cases: MoonBit SDK + minimal runnable example)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-54: FAIL  (%d passed, %d failed / %d)\033[0m\n' \
    "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi