#!/usr/bin/env bash
# FR-26 验收：Wasm 目标下可运行精简模型；短视频片段可在 Wasm 环境完成处理
#
#   WM01 wasm 产物存在且可被 Node 原生 WebAssembly 实例化（exports 含 memory/_start）
#   WM02 无参运行打印 usage（exit 0）
#   WM03 短视频片段（8 帧 32x24 PPM）端到端处理 → 64x48 输出 + summary
#   WM04 wasm 输出与 native infer 命令逐字节一致（同一精简模型代码路径）
#   WM05 --precision int8：PPM 头 precision 标签 + 量化生效（输出不同于 fp32）
#   WM06 非法精度明确拒绝（error + exit 1）
#   WM07 缺 --in-dir 明确拒绝
#   WM08 输出文件名与输入排序一致（8 帧齐全）
#   WM09 处理性能记录在 summary 行（"可完成处理"的日志证据）
#   WM10 回归：native 构建不受 wasm 入口影响（cmd/wasm 双目标编译）
#
#   tools/wasm_matrix.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WASM="${MOONVSR_WASM:-$ROOT/_build/wasm/release/build/cmd/wasm/wasm.wasm}"
BIN="${MOONVSR_BIN:-$ROOT/_build/native/release/build/cmd/main/main.exe}"
if [ ! -x "$BIN" ]; then
  BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"
fi
RUNNER="${MOONVSR_RUNNER:-moonrun}"
if [ -d "${MOON_HOME:-/root/.moon}/bin" ]; then
  export PATH="${MOON_HOME:-/root/.moon}/bin:$PATH"
fi
command -v "$RUNNER" >/dev/null || { echo "$RUNNER not found (moon toolchain runtime)" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }
command -v node >/dev/null || { echo "node is required" >&2; exit 2; }
if [ ! -f "$WASM" ] && [ -z "${MOONVSR_WASM:-}" ]; then
  DEBUG_WASM="$ROOT/_build/wasm/debug/build/cmd/wasm/wasm.wasm"
  if [ -f "$DEBUG_WASM" ]; then
    WASM="$DEBUG_WASM"
    echo "[fallback] using debug wasm artifact: $DEBUG_WASM" >&2
  fi
fi
if [ ! -f "$WASM" ]; then
  echo "wasm artifact not found: $WASM" >&2
  echo "run: moon build --target wasm cmd/wasm" >&2
  exit 1
fi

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

MODEL="$ROOT/fixtures/models/sample_unsharp_v1.json"

# WM01: wasm artifact is a valid module with the expected export surface
# (the runtime imports for fs/async/WASI are provided by moonrun, WM02+)
TOTAL=$((TOTAL + 1))
if node -e "
const fs = require('fs');
const mod = new WebAssembly.Module(fs.readFileSync(process.argv[1]));
const names = WebAssembly.Module.exports(mod).map(e => e.name);
if (!names.includes('memory') || !names.includes('_start')) process.exit(1);
if (WebAssembly.Module.imports(mod).length === 0) process.exit(2);
" "$WASM" 2>/dev/null; then
  report_pass WM01 "wasm module compiles in Node" "PASS (memory + _start exported, runtime imports bound by moonrun)"
else
  report_fail WM01 "wasm module compiles in Node" "FAIL"
fi

# WM02: no-arg run prints usage
TOTAL=$((TOTAL + 1))
LOG="$WORK/wm02.txt"
if "$RUNNER" "$WASM" > "$LOG" 2>&1 && grep -q "FR-26" "$LOG" && grep -q "usage:" "$LOG"; then
  report_pass WM02 "usage without arguments" "PASS (exit 0)"
else
  report_fail WM02 "usage without arguments" "FAIL ($(tail -1 "$LOG"))"
fi

# WM03: short-video clip end to end (8 frames 32x24 -> 64x48)
TOTAL=$((TOTAL + 1))
SEQ="$WORK/clip"
gen_frames "$SEQ/in" 8 32 24
mkdir -p "$SEQ/out"
LOG="$WORK/wm03.txt"
if "$RUNNER" "$WASM" "$MODEL" --in-dir "$SEQ/in" --out-dir "$SEQ/out" > "$LOG" 2>&1 \
    && grep -q '^summary : 8 frames' "$LOG" \
    && [ "$(ls "$SEQ/out" | wc -l)" -eq 8 ] \
    && python3 "$ROOT/tools/lib/verify_size.py" "$SEQ/out/f_007.ppm" 64 48 > /dev/null 2>&1; then
  report_pass WM03 "clip processed under wasm runtime" "PASS (8 frames, 32x24 -> 64x48)"
else
  report_fail WM03 "clip processed under wasm runtime" "FAIL ($(tail -1 "$LOG"))"
fi

# WM04: wasm output is byte-identical to the native infer command
TOTAL=$((TOTAL + 1))
mkdir -p "$WORK/native"
if "$BIN" infer --in "$SEQ/in/f_000.ppm" --out "$WORK/native/f_000.ppm" \
      --model "$MODEL" > /dev/null 2>&1 \
   && cmp -s "$WORK/native/f_000.ppm" "$SEQ/out/f_000.ppm"; then
  report_pass WM04 "wasm output == native infer output" "PASS (byte-identical)"
else
  report_fail WM04 "wasm output == native infer output" "FAIL (differs)"
fi

# WM05: precision int8 tag + quantization effect
TOTAL=$((TOTAL + 1))
mkdir -p "$WORK/out_i8"
LOG="$WORK/wm05.txt"
if "$RUNNER" "$WASM" "$MODEL" --in-dir "$SEQ/in" --out-dir "$WORK/out_i8" \
      --precision int8 > "$LOG" 2>&1 \
    && grep -q 'precision: int8' "$LOG" \
    && head -2 "$WORK/out_i8/f_000.ppm" | grep -q 'precision=int8' \
    && ! cmp -s "$WORK/out_i8/f_000.ppm" "$SEQ/out/f_000.ppm"; then
  report_pass WM05 "precision int8 tag + quantization" "PASS (header tag, output differs)"
else
  report_fail WM05 "precision int8 tag + quantization" "FAIL ($(tail -1 "$LOG"))"
fi

# WM06: invalid precision rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/wm06.txt"
mkdir -p "$WORK/o6"
if "$RUNNER" "$WASM" "$MODEL" --in-dir "$SEQ/in" --out-dir "$WORK/o6" \
      --precision fp8 > "$LOG" 2>&1; then
  report_fail WM06 "invalid precision rejected" "FAIL (accepted)"
elif grep -q 'invalid precision "fp8"' "$LOG"; then
  report_pass WM06 "invalid precision rejected" "PASS (explicit error)"
else
  report_fail WM06 "invalid precision rejected" "FAIL (wrong rejection: $(tail -1 "$LOG"))"
fi

# WM07: missing --in-dir rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/wm07.txt"
if "$RUNNER" "$WASM" "$MODEL" > "$LOG" 2>&1; then
  report_fail WM07 "missing --in-dir rejected" "FAIL (accepted)"
elif grep -q -- '--in-dir is required' "$LOG"; then
  report_pass WM07 "missing --in-dir rejected" "PASS (explicit error)"
else
  report_fail WM07 "missing --in-dir rejected" "FAIL (wrong rejection: $(tail -1 "$LOG"))"
fi

# WM08: output names match the sorted input order (all 8 frames present)
TOTAL=$((TOTAL + 1))
if [ "$(ls "$SEQ/out" | sort | tr '\n' ' ')" = "f_000.ppm f_001.ppm f_002.ppm f_003.ppm f_004.ppm f_005.ppm f_006.ppm f_007.ppm " ]; then
  report_pass WM08 "output names follow sorted input" "PASS (8 frames)"
else
  report_fail WM08 "output names follow sorted input" "FAIL ($(ls "$SEQ/out" | tr '\n' ' '))"
fi

# WM09: performance recorded in the summary line (evidence of completion)
TOTAL=$((TOTAL + 1))
LOG="$WORK/wm03.txt"
MS="$(grep '^summary' "$LOG" | sed -E 's/.*total ([0-9]+) ms.*/\1/')"
if grep -q '^summary : 8 frames | total [0-9]* ms' "$LOG" && [ -n "$MS" ]; then
  report_pass WM09 "processing time recorded" "PASS (8 frames in ${MS} ms)"
else
  report_fail WM09 "processing time recorded" "FAIL (no summary line)"
fi

# WM10: regression - native build still compiles the wasm package for native too
TOTAL=$((TOTAL + 1))
if [ -x "$BIN" ] && "$BIN" upscale --in "$SEQ/in/f_000.ppm" --out "$WORK/wm10.ppm" \
      --engine cpu > /dev/null 2>&1 \
   && python3 "$ROOT/tools/lib/verify_size.py" "$WORK/wm10.ppm" 64 48 > /dev/null 2>&1; then
  report_pass WM10 "native pipeline regression" "PASS (cpu upscale 64x48)"
else
  report_fail WM10 "native pipeline regression" "FAIL"
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-26: PASS  (%d/%d cases: trimmed model runs under a Wasm runtime, clip processed)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-26: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
