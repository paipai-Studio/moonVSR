#!/usr/bin/env bash
# FR-22 验收：FP32/FP16/INT8 精度配置；精度切换生效，输出有精度标识
#
# infer 命令走统一适配器接口（sample JSON / ONNX 模型均可配精度）：
#   P01 fp32 端到端：默认与显式一致，日志与 PPM 头均带 precision=fp32 标识
#   P02 fp16 端到端：标识正确，输出与 fp32 有量化级差异（切换生效）
#   P03 int8 端到端：标识正确，输出与 fp32/fp16 均不同
#   P04 三档输出 byte 级互不相同
#   P05 ONNX 模型 + int8：identity 输出量化生效且标识正确
#   P06 省略 --precision 等价 fp32
#   P07 负向：无效精度 fp8 明确拒绝
#   P08 带注释 PPM 仍被 verify_size 正确解析（netpbm 注释兼容性）
#   P09 回归：upscale 主流程不受 --precision 影响
#
#   tools/precision_matrix.sh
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
SAMPLE_MODEL="$ROOT/fixtures/models/sample_unsharp_v1.json"
ONNX_MODEL="$ROOT/fixtures/models/identity_nchw_v1.onnx"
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

run_tag_case() { # id desc model precision [expect_scale_w] [expect_scale_h]
  local id="$1" desc="$2" model="$3" prec="$4" ew="${5:-32}" eh="${6:-24}"
  local in="$WORK/in_$id.ppm" out="$WORK/out_$id.ppm" log="$WORK/log_$id.txt" detail
  TOTAL=$((TOTAL + 1))
  gen_ppm "$in" 16 12
  local args=(infer --in "$in" --out "$out" --model "$model")
  [ "$prec" != "-" ] && args+=(--precision "$prec")
  if ! "$BIN" "${args[@]}" > "$log" 2>&1; then
    detail="CLI FAIL: $(tail -1 "$log")"
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); return
  fi
  local tag; tag="precision=${prec}"
  [ "$prec" = "-" ] && tag="precision=fp32"
  local mode; mode="${prec}"
  [ "$mode" = "-" ] && mode="fp32"
  if ! grep -q "precision: $mode" "$log"; then
    detail="missing log precision line"
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); return
  fi
  if ! head -c 30 "$out" | grep -q "# $tag"; then
    detail="missing ppm header tag"
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); return
  fi
  if detail="$(python3 "$ROOT/tools/lib/verify_size.py" "$out" "$ew" "$eh" 2>&1)"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail [$tag]"
  else
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail")
  fi
}

run_diff_case() { # id desc prec_a prec_b
  local id="$1" desc="$2" pa="$3" pb="$4"
  local in="$WORK/in_diff.ppm" log="$WORK/log_$id.txt" detail
  TOTAL=$((TOTAL + 1))
  gen_ppm "$in" 16 12
  "$BIN" infer --in "$in" --out "$WORK/d_$pa.ppm" --model "$SAMPLE_MODEL" --precision "$pa" > /dev/null 2>&1
  "$BIN" infer --in "$in" --out "$WORK/d_$pb.ppm" --model "$SAMPLE_MODEL" --precision "$pb" > /dev/null 2>&1
  detail="$(python3 - "$WORK/d_$pa.ppm" "$WORK/d_$pb.ppm" <<'PYEOF'
import sys, re
def load(p):
    data = open(p, "rb").read()
    m = re.match(rb'P6\n', data)
    pos = 3
    fields = []
    while len(fields) < 3:
        while data[pos:pos+1].isspace(): pos += 1
        if data[pos:pos+1] == b"#":
            while data[pos:pos+1] != b"\n": pos += 1
            continue
        start = pos
        while not data[pos:pos+1].isspace(): pos += 1
        fields.append(data[start:pos]); pos += 1
    pos += 1
    return data[pos:pos+int(fields[0])*int(fields[1])*3]
a, b = load(sys.argv[1]), load(sys.argv[2])
diffs = sum(1 for i in range(min(len(a), len(b))) if a[i] != b[i])
if diffs == 0:
    print("FAIL (outputs identical - precision switch had no effect)"); sys.exit(1)
print(f"PASS ({diffs}/{len(a)} payload bytes differ)")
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

run_neg_case() { # id desc prec expect
  local id="$1" desc="$2" prec="$3" expect="$4"
  local in="$WORK/in_$id.ppm" log="$WORK/log_$id.txt"
  TOTAL=$((TOTAL + 1))
  gen_ppm "$in" 16 12
  if "$BIN" infer --in "$in" --out "$WORK/n_$id.ppm" --model "$SAMPLE_MODEL" \
      --precision "$prec" > "$log" 2>&1; then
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

run_tag_case P01 "fp32 explicit end-to-end" "$SAMPLE_MODEL" fp32
run_tag_case P02 "fp16 end-to-end" "$SAMPLE_MODEL" fp16
run_tag_case P03 "int8 end-to-end" "$SAMPLE_MODEL" int8
run_diff_case P04a "fp16 output differs from fp32" fp32 fp16
run_diff_case P04b "int8 output differs from fp32" fp32 int8
run_diff_case P04c "int8 output differs from fp16" fp16 int8
run_tag_case P05 "onnx identity + int8 (tagged)" "$ONNX_MODEL" int8 16 12
run_tag_case P06 "omitted --precision defaults to fp32" "$SAMPLE_MODEL" -

run_neg_case P07 "negative: invalid precision fp8" fp8 "invalid precision \"fp8\""

# P08: tagged PPM parses through verify_size (comment-aware reader)
TOTAL=$((TOTAL + 1))
gen_ppm "$WORK/in_p08.ppm" 16 12
if "$BIN" infer --in "$WORK/in_p08.ppm" --out "$WORK/p08.ppm" --model "$SAMPLE_MODEL" \
    --precision fp16 > /dev/null 2>&1 \
   && detail="$(python3 "$ROOT/tools/lib/verify_size.py" "$WORK/p08.ppm" 32 24 2>&1)"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "P08" "tagged ppm parsed by verify_size" "$detail"
else
  detail="verify_size failed on tagged ppm"
  printf '%-5s %-46s %s\n' "P08" "tagged ppm parsed by verify_size" "$detail"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("P08: $detail")
fi

# P09: upscale regression (precision flag does not disturb the main path)
TOTAL=$((TOTAL + 1))
gen_ppm "$WORK/up_in.ppm" 8 6
mkdir -p "$WORK/up_in_dir" && cp "$WORK/up_in.ppm" "$WORK/up_in_dir/f.ppm"
if "$BIN" upscale --in-dir "$WORK/up_in_dir" --out-dir "$WORK/up_out_dir" --scale 2 \
    > "$WORK/log_P09.txt" 2>&1 \
   && python3 "$ROOT/tools/lib/verify_size.py" "$WORK/up_out_dir/f.ppm" 16 12 > /dev/null 2>&1; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "P09" "upscale regression unaffected" "PASS (16x12)"
else
  printf '%-5s %-46s %s\n' "P09" "upscale regression unaffected" "FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("P09: upscale regression")
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-22: PASS  (%d/%d cases: precision modes switch effect + output tagging)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-22: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
