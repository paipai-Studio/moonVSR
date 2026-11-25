#!/usr/bin/env bash
# FR-21 验收：ONNX 模型加载（其他格式经适配器扩展）；模型版本号、输入/输出 shape 自动校验
#
# ONNX 单帧走 infer 命令（统一适配器接口，NCHW 布局）：
#   X01 仓库 identity ONNX 模型端到端（版本号+shape 元数据可见）
#   X02 identity ONNX 输出与输入逐像素一致（byte-exact）
#   X03 版本号校验：ir_version=12 拒绝          X04 ir_version=0 拒绝
#   X05 损坏 ONNX（截断）protobuf 解析拒绝
#   X06 输入 shape 校验：声明 C=4 vs RGB 输入拒绝
#   X07 输出 shape 校验：静态输出 [1,C,4,3] vs 6x4 输入拒绝
#   X08 不支持算子（Conv）→ 明确提示需要 runtime 适配器
#   X09 适配器扩展：sample JSON 格式不受影响（FR-20 回归）
#
#   tools/onnx_matrix.sh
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
FIXTURE_MODEL="$ROOT/fixtures/models/identity_nchw_v1.onnx"
SAMPLE_MODEL="$ROOT/fixtures/models/sample_unsharp_v1.json"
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
        data += bytes([x * 255 // W, y * 255 // H, 128])
with open(path, "wb") as f:
    f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(data))
PYEOF
}

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-46s %s\n' "case" "request" "detail"
echo "-----------------------------------------------------------------------------------------------"

run_ok_case() { # id desc model expect_w expect_h [expect_log_grep]
  local id="$1" desc="$2" model="$3" ew="$4" eh="$5" expect="${6:-}"
  local in="$WORK/in_$id.ppm" out="$WORK/out_$id.ppm" log="$WORK/log_$id.txt" detail
  TOTAL=$((TOTAL + 1))
  gen_ppm "$in" 16 12
  if ! "$BIN" infer --in "$in" --out "$out" --model "$model" > "$log" 2>&1; then
    detail="CLI FAIL: $(tail -1 "$log")"
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); return
  fi
  if ! detail="$(python3 "$ROOT/tools/lib/verify_size.py" "$out" "$ew" "$eh" 2>&1)"; then
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); return
  fi
  if [ -n "$expect" ] && ! grep -q "$expect" "$log"; then
    detail="missing log '$expect'"
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); return
  fi
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "$id" "$desc" "$detail (metadata logged)"
}

run_pixel_case() { # id desc model
  local id="$1" desc="$2" model="$3"
  local in="$WORK/pix_$id.ppm" out="$WORK/pix_out_$id.ppm" log="$WORK/log_$id.txt" detail
  TOTAL=$((TOTAL + 1))
  gen_ppm "$in" 16 12
  if ! "$BIN" infer --in "$in" --out "$out" --model "$model" > "$log" 2>&1; then
    detail="CLI FAIL: $(tail -1 "$log")"
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); return
  fi
  detail="$(python3 - "$in" "$out" <<'PYEOF'
import sys, re
def load(p):
    data = open(p, "rb").read()
    m = re.match(rb'P6\n(\d+) (\d+)\n255\n', data)
    return m.group(1), m.group(2), data[m.end():]
w1, h1, px1 = load(sys.argv[1])
w2, h2, px2 = load(sys.argv[2])
if (w1, h1) != (w2, h2):
    print(f"size changed: {w1}x{h1} -> {w2}x{h2}"); sys.exit(1)
if px1 != px2:
    diffs = sum(1 for i in range(len(px1)) if px1[i] != px2[i])
    print(f"pixels changed ({diffs} bytes differ)"); sys.exit(1)
print(f"PASS ({int(w1)}x{int(h1)} identity preserved byte-exact)")
PYEOF
)"
  if [[ "$detail" == PASS* ]]; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
  else
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail")
  fi
}

run_neg_case() { # id desc model expect_msg
  local id="$1" desc="$2" model="$3" expect="$4"
  local in="$WORK/in_$id.ppm" log="$WORK/log_$id.txt"
  TOTAL=$((TOTAL + 1))
  gen_ppm "$in" 16 12
  if "$BIN" infer --in "$in" --out "$WORK/n_$id.ppm" --model "$model" > "$log" 2>&1; then
    printf '%-5s %-46s %s\n' "$id" "$desc" "FAIL (accepted)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: accepted")
  elif grep -q "$expect" "$log"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "$id" "$desc" "PASS (rejected: $expect)"
  else
    printf '%-5s %-46s %s\n' "$id" "$desc" "FAIL (wrong rejection: $(tail -1 "$log"))"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: wrong rejection")
  fi
}

# 模型变体（tools/make_onnx_fixture.py 参数化生成）
GOOD="$WORK/ok.onnx";        python3 "$ROOT/tools/make_onnx_fixture.py" "$GOOD" >/dev/null
NEWER="$WORK/newer.onnx";    python3 "$ROOT/tools/make_onnx_fixture.py" "$NEWER" 12 3 >/dev/null
TOOOLD="$WORK/old.onnx";     python3 "$ROOT/tools/make_onnx_fixture.py" "$TOOOLD" 0 3 >/dev/null
RGBA="$WORK/rgba.onnx";      python3 "$ROOT/tools/make_onnx_fixture.py" "$RGBA" 8 4 >/dev/null
STATIC="$WORK/static.onnx";  python3 "$ROOT/tools/make_onnx_fixture.py" "$STATIC" 8 3 static >/dev/null
CONV="$WORK/conv.onnx";      python3 "$ROOT/tools/make_onnx_fixture.py" "$CONV" 8 3 dynamic Conv >/dev/null
head -c 30 "$GOOD" > "$WORK/trunc.onnx"
TRUNC="$WORK/trunc.onnx"

run_ok_case X01 "repo identity ONNX end-to-end" "$FIXTURE_MODEL" 16 12 "model_version 1"
run_pixel_case X02 "identity ONNX preserves pixels" "$FIXTURE_MODEL"
run_neg_case X03 "negative: ir_version=12 (newer)" "$NEWER" "ir_version 12 is newer than supported"
run_neg_case X04 "negative: ir_version=0 (too old)" "$TOOOLD" "ir_version 0 is too old"
run_neg_case X05 "negative: truncated ONNX protobuf" "$TRUNC" "invalid ONNX protobuf"
run_neg_case X06 "negative: declared C=4 vs RGB input" "$RGBA" "dim 1 declared 4, got 3"
run_neg_case X07 "negative: static output mismatch" "$STATIC" 'output \"upscaled\" dim 2 declared 4, got 12'
run_neg_case X08 "negative: unsupported op Conv" "$CONV" 'op \"Conv\" is not supported'
run_ok_case X09 "adapter extension: sample JSON still works" "$SAMPLE_MODEL" 32 24 ""

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-21: PASS  (%d/%d cases: ONNX load + version/shape auto-validation via unified adapter)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-21: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
