#!/usr/bin/env bash
# FR-24 验收：CPU/GPU 后端选择；不可用时自动回退并提示
# 验收：回退行为可预期，日志有记录
#
#   B01 probe 报告三个后端状态（cuda/webgpu/cpu），不可用优雅报告，退出码 0
#   B02 --engine cuda 显式选择：device 行记录 cuda，端到端成功
#   B03 --engine webgpu（本机不可用）→ fallback 日志 + 回退 cpu 成功
#   B04 --engine cpu 显式选择：device 行记录 cpu，端到端成功
#   B05 --engine auto 本机选 cuda，无 fallback 行
#   B06 隔离环境 auto：cuda 不可用 → webgpu 不可用 → cpu（完整回退链日志）
#   B07 隔离环境 --engine webgpu → fallback 日志 + 回退 cpu 成功
#   B08 cpu 与 cuda 输出像素一致（max_diff <= 3，回退不改变结果语义）
#   B09 序列模式 cpu 后端端到端（回退在序列路径同样生效）
#   B10 cpu 后端 ROI 模式：尺寸不变 + 输出完整
#   B11 非法 engine 明确拒绝
#   B12 回归：默认（无 --engine）upscale 正常
#
#   tools/backend_matrix.sh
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

gen_ppm() { # path w h seed
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import sys
path, W, H, seed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
data = bytearray()
for y in range(H):
    for x in range(W):
        data += bytes([(x * 255 // W + seed) % 256, (y * 255 // H) % 256, 128])
with open(path, "wb") as f:
    f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(data))
PYEOF
}

ppm_max_diff() { # a.ppm b.ppm -> prints max channel diff ("" on size mismatch)
  python3 - "$1" "$2" <<'PYEOF'
import sys
def read_ppm(p):
    with open(p, "rb") as f:
        data = f.read()
    parts = []
    i = 0
    while len(parts) < 3:
        while data[i:i+1].isspace():
            i += 1
        j = i
        while not data[j:j+1].isspace():
            j += 1
        parts.append(data[i:j])
        i = j
    i += 1
    w, h = int(parts[1]), int(parts[2])
    return w, h, data[i:i + w * h * 3]
w1, h1, a = read_ppm(sys.argv[1])
w2, h2, b = read_ppm(sys.argv[2])
if (w1, h1) != (w2, h2) or len(a) != len(b):
    print("size-mismatch")
else:
    print(max(abs(a[i] - b[i]) for i in range(len(a))))
PYEOF
}

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-46s %s\n' "case" "request" "detail"
echo "-----------------------------------------------------------------------------------------------"

report_pass() { # id desc detail
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "$1" "$2" "$3"
}
report_fail() { # id desc detail
  FAILED=$((FAILED + 1))
  FAIL_LIST+=("$1: $3")
  printf '%-5s %-46s %s\n' "$1" "$2" "$3"
}

# B01: probe reports all three backends gracefully
TOTAL=$((TOTAL + 1))
LOG="$WORK/b01.txt"
if "$BIN" probe > "$LOG" 2>&1; then
  if grep -q '^cuda    :' "$LOG" && grep -q '^webgpu  :' "$LOG" \
     && grep -q '^cpu     : cpu / moonvsr cpu reference (lanczos3)  \[available\]' "$LOG"; then
    report_pass B01 "probe reports cuda/webgpu/cpu status" "PASS ($(wc -l < "$LOG") lines)"
  else
    report_fail B01 "probe reports cuda/webgpu/cpu status" "FAIL (missing backend line)"
  fi
else
  report_fail B01 "probe reports cuda/webgpu/cpu status" "FAIL (exit nonzero)"
fi

IN="$WORK/in.ppm"
gen_ppm "$IN" 16 12 0

# helper: single-frame run with an engine, asserting device/fallback lines
run_engine_case() { # id engine expect_device [expect_fallback]
  local id="$1" engine="$2" expect_dev="$3" expect_fb="${4:-}"
  local out="$WORK/$id.ppm" log="$WORK/log_$id.txt"
  TOTAL=$((TOTAL + 1))
  if "$BIN" upscale --in "$IN" --out "$out" --engine "$engine" > "$log" 2>&1 \
      && grep -q "device  : $expect_dev" "$log"; then
    if [ -n "$expect_fb" ] && ! grep -q "fallback: $expect_fb" "$log"; then
      report_fail "$id" "engine=$engine" "FAIL (missing fallback log)"
      return
    fi
    if [ -n "$expect_fb" ] && grep -q "fallback:" "$log" && ! grep -q "fallback: $expect_fb" "$log"; then
      report_fail "$id" "engine=$engine" "FAIL (unexpected fallback)"
      return
    fi
    report_pass "$id" "engine=$engine" "PASS (device=$expect_dev)"
  else
    report_fail "$id" "engine=$engine" "FAIL ($(tail -1 "$log"))"
  fi
}

# dynamic webgpu availability (llvmpipe presence varies per environment)
WEBGPU_OK=no
"$BIN" probe 2>/dev/null | grep -q '^webgpu  : .*  \[available\]' && WEBGPU_OK=yes

# B02: explicit cuda
run_engine_case B02 "cuda" "cuda /"

# B03: explicit webgpu -> succeeds when an adapter exists (llvmpipe counts),
# otherwise falls back to cpu with a logged fallback line
if [ "$WEBGPU_OK" = "yes" ]; then
  TOTAL=$((TOTAL + 1))
  LOG="$WORK/log_B03.txt"
  if "$BIN" upscale --in "$IN" --out "$WORK/b03.ppm" --engine webgpu > "$LOG" 2>&1 \
      && grep -q '^device  : ' "$LOG" && ! grep -q '^device  : cpu /' "$LOG"; then
    report_pass B03 "engine=webgpu" "PASS (device=$(grep '^device  :' "$LOG" | cut -d: -f2-))"
  else
    report_fail B03 "engine=webgpu" "FAIL ($(tail -1 "$LOG"))"
  fi
else
  run_engine_case B03 "webgpu" "cpu /" "webgpu unavailable (.*), falling back to cpu"
fi

# B04: explicit cpu
run_engine_case B04 "cpu" "cpu /"

# B05: auto picks cuda here, no fallback line
TOTAL=$((TOTAL + 1))
LOG="$WORK/log_B05.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/b05.ppm" --engine auto > "$LOG" 2>&1 \
    && grep -q "device  : cuda /" "$LOG" && ! grep -q "fallback:" "$LOG"; then
  report_pass B05 "engine=auto picks cuda" "PASS (no fallback logged)"
else
  report_fail B05 "engine=auto picks cuda" "FAIL ($(tail -1 "$LOG"))"
fi

# B06/B07: isolated environment with cuda unavailable. The fallback chain is
# asserted dynamically: when webgpu (llvmpipe) is available in the isolated
# env the chain stops at webgpu, otherwise it continues down to cpu; every
# skipped backend is logged either way.
ISO="$WORK/iso"
mkdir -p "$ISO/bin"
cp "$BIN" "$ISO/bin/main.exe"
cp "$IN" "$ISO/in.ppm"
ISO_WGPU=no
(
  cd "$ISO" \
    && VSR_CUDA_LIB=/nonexistent/libvsr_cuda.so \
       ./bin/main.exe probe 2>/dev/null | grep -q '^webgpu  : .*  \[available\]'
) && ISO_WGPU=yes
run_iso_case() { # id engine [expect_cuda_fallback]
  local id="$1" engine="$2" expect_cuda="${3:-no}"
  local log="$WORK/log_$id.txt"
  TOTAL=$((TOTAL + 1))
  (
    cd "$ISO" \
      && VSR_CUDA_LIB=/nonexistent/libvsr_cuda.so \
         ./bin/main.exe upscale --in in.ppm --out "out_$id.ppm" --engine "$engine" \
         > "$log" 2>&1
  )
  # auto walks the whole chain (cuda -> webgpu -> cpu); an explicit engine
  # skips the backends before it, so only its own fallback line is expected
  if [ "$expect_cuda" = "yes" ] && ! grep -q "fallback: cuda unavailable" "$log"; then
    report_fail "$id" "iso engine=$engine full chain" "FAIL (no cuda fallback line)"
    return
  fi
  if [ "$ISO_WGPU" = "yes" ]; then
    # webgpu takes over: the run succeeds on a non-cpu device
    if grep -q '^device  : ' "$log" && ! grep -q '^device  : cpu /' "$log" \
        && ! grep -q 'falling back to cpu' "$log"; then
      report_pass "$id" "iso engine=$engine full chain" "PASS (cuda->webgpu logged)"
    else
      report_fail "$id" "iso engine=$engine full chain" "FAIL ($(tail -1 "$log"))"
    fi
  else
    if grep -q "fallback: webgpu unavailable" "$log" \
        && grep -q "device  : cpu / moonvsr cpu reference (lanczos3)" "$log"; then
      report_pass "$id" "iso engine=$engine full chain" "PASS (webgpu->cpu logged)"
    else
      report_fail "$id" "iso engine=$engine full chain" "FAIL ($(tail -1 "$log"))"
    fi
  fi
}
run_iso_case B06 "auto" "yes"
run_iso_case B07 "webgpu"

# B08: cpu output stays pixel-identical to cuda output (max diff <= 3),
# so a fallback never silently changes the result semantics
TOTAL=$((TOTAL + 1))
if "$BIN" upscale --in "$IN" --out "$WORK/b08_cpu.ppm" --engine cpu > /dev/null 2>&1 \
    && "$BIN" upscale --in "$IN" --out "$WORK/b08_cuda.ppm" --engine cuda > /dev/null 2>&1; then
  DIFF="$(ppm_max_diff "$WORK/b08_cpu.ppm" "$WORK/b08_cuda.ppm")"
  if [ "$DIFF" != "size-mismatch" ] && [ "$DIFF" -le 3 ] 2>/dev/null; then
    report_pass B08 "cpu vs cuda pixel agreement" "PASS (max_diff=$DIFF)"
  else
    report_fail B08 "cpu vs cuda pixel agreement" "FAIL (max_diff=$DIFF)"
  fi
else
  report_fail B08 "cpu vs cuda pixel agreement" "FAIL (run failed)"
fi

# B09: sequence mode through the cpu backend
TOTAL=$((TOTAL + 1))
mkdir -p "$WORK/seq_in" "$WORK/seq_out"
gen_ppm "$WORK/seq_in/f_000.ppm" 12 8 0
gen_ppm "$WORK/seq_in/f_001.ppm" 12 8 20
gen_ppm "$WORK/seq_in/f_002.ppm" 12 8 40
LOG="$WORK/log_B09.txt"
if "$BIN" upscale --in-dir "$WORK/seq_in" --out-dir "$WORK/seq_out" \
      --engine cpu --temporal 0.3 --window 3 > "$LOG" 2>&1 \
   && [ -f "$WORK/seq_out/f_002.ppm" ] \
   && python3 "$ROOT/tools/lib/verify_size.py" "$WORK/seq_out/f_002.ppm" 24 16 > /dev/null 2>&1; then
  report_pass B09 "sequence mode via cpu backend" "PASS (3 frames, temporal on)"
else
  report_fail B09 "sequence mode via cpu backend" "FAIL ($(tail -1 "$LOG"))"
fi

# B10: cpu backend ROI mode keeps the output size
TOTAL=$((TOTAL + 1))
LOG="$WORK/log_B10.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/b10.ppm" --engine cpu \
      --roi 4,3,8,6 --sharpen 0.6 > "$LOG" 2>&1 \
   && grep -q "device  : cpu /" "$LOG" \
   && python3 "$ROOT/tools/lib/verify_size.py" "$WORK/b10.ppm" 32 24 > /dev/null 2>&1; then
  report_pass B10 "cpu backend roi mode" "PASS (32x24 kept)"
else
  report_fail B10 "cpu backend roi mode" "FAIL ($(tail -1 "$LOG"))"
fi

# B11: invalid engine name is rejected explicitly
TOTAL=$((TOTAL + 1))
LOG="$WORK/log_B11.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/b11.ppm" --engine gpu > "$LOG" 2>&1; then
  report_fail B11 "invalid engine rejected" "FAIL (accepted)"
elif grep -q "unknown engine: gpu (available: auto, cuda, webgpu, cpu)" "$LOG"; then
  report_pass B11 "invalid engine rejected" "PASS (explicit error)"
else
  report_fail B11 "invalid engine rejected" "FAIL (wrong rejection: $(tail -1 "$LOG"))"
fi

# B12: regression - default run (no --engine) still works
TOTAL=$((TOTAL + 1))
LOG="$WORK/log_B12.txt"
if "$BIN" upscale --in "$IN" --out "$WORK/b12.ppm" > "$LOG" 2>&1 \
   && python3 "$ROOT/tools/lib/verify_size.py" "$WORK/b12.ppm" 32 24 > /dev/null 2>&1; then
  report_pass B12 "default run regression" "PASS"
else
  report_fail B12 "default run regression" "FAIL ($(tail -1 "$LOG"))"
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-24: PASS  (%d/%d cases: backend selection with predictable, logged fallback)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-24: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
