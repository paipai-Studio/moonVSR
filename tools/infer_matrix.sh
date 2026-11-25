#!/usr/bin/env bash
# FR-20 验收：统一推理适配接口（模型加载 / 张量输入 / 推理 / 释放）接入示例模型并跑通端到端
#
# 单帧 PPM 走 infer 命令（trait 生命周期 load -> set_input -> run -> release）：
#   I01 identity 模型 x2：尺寸翻倍且平坦帧逐像素保持
#   I02 fixtures unsharp 模型 x2：16x12 -> 32x24（仓库自带模型文件）
#   I03 identity x4：16x12 -> 64x48（--scale 4 显式一致）
#   I04 一维 9 值 kernel 模型：兼容扁平 kernel 写法
#   I06-I10 负向：--scale 不一致 / 模型缺失 / 非法 JSON / scale 越界 / format 错误 必须明确拒绝
#
#   tools/infer_matrix.sh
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
FIXTURE_MODEL="$ROOT/fixtures/models/sample_unsharp_v1.json"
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

gen_flat_ppm() { # path w h value
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import sys
path, W, H, v = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
data = bytes([v, v, v]) * (W * H)
with open(path, "wb") as f:
    f.write(b"P6\n%d %d\n255\n" % (W, H) + data)
PYEOF
}

gen_model() { # path json
  printf '%s' "$2" > "$1"
}

check_ppm() { # path expect_w expect_h [expect_rgb_expect] -> detail
  python3 - "$@"
}

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-44s %s\n' "case" "request" "detail"
echo "-----------------------------------------------------------------------------------------------"

run_size_case() { # id desc in_w in_h model scale_flag
  local id="$1" desc="$2" w="$3" h="$4" model="$5" scale="$6"
  local in="$WORK/in_$id.ppm" out="$WORK/out_$id.ppm" log="$WORK/log_$id.txt" detail
  TOTAL=$((TOTAL + 1))
  gen_ppm "$in" "$w" "$h"
  local args=(infer --in "$in" --out "$out" --model "$model")
  [ "$scale" != "-" ] && args+=(--scale "$scale")
  if ! "$BIN" "${args[@]}" > "$log" 2>&1; then
    detail="CLI FAIL: $(tail -1 "$log")"
    printf '%-5s %-44s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); return
  fi
  detail="$(python3 "$ROOT/tools/lib/verify_size.py" "$out" $((w * ${model_scale:-2})) $((h * ${model_scale:-2})) 2>&1)"
  if [ $? -eq 0 ]; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-44s %s\n' "$id" "$desc" "$detail"
  else
    printf '%-5s %-44s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail")
  fi
}

run_flat_case() { # id desc w h value model
  local id="$1" desc="$2" w="$3" h="$4" v="$5" model="$6"
  local in="$WORK/flat_$id.ppm" out="$WORK/flat_out_$id.ppm" log="$WORK/log_$id.txt" detail
  TOTAL=$((TOTAL + 1))
  gen_flat_ppm "$in" "$w" "$h" "$v"
  if ! "$BIN" infer --in "$in" --out "$out" --model "$model" > "$log" 2>&1; then
    detail="CLI FAIL: $(tail -1 "$log")"
    printf '%-5s %-44s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); return
  fi
  detail="$(python3 - "$out" $((w * 2)) $((h * 2)) "$v" <<'PYEOF'
import sys, re
path, W, H, v = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
data = open(path, "rb").read()
m = re.match(rb'P6\n(\d+) (\d+)\n255\n', data)
if not m or int(m.group(1)) != W or int(m.group(2)) != H:
    print(f"size mismatch: {m and (int(m.group(1)), int(m.group(2)))} vs {W}x{H}"); sys.exit(1)
px = data[m.end():]
expected = bytes([v, v, v]) * (W * H)
if px != expected:
    diffs = sum(1 for i in range(len(px)) if px[i] != expected[i % len(expected)])
    print(f"flat pixels changed ({diffs} bytes differ)"); sys.exit(1)
print(f"PASS ({W}x{H} flat {v} preserved byte-exact)")
PYEOF
)"
  if [[ "$detail" == PASS* ]]; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-44s %s\n' "$id" "$desc" "$detail"
  else
    printf '%-5s %-44s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail")
  fi
}

run_neg_case() { # id desc expect_msg -- args...
  local id="$1" desc="$2" expect="$3"; shift 3
  local log="$WORK/log_$id.txt"
  TOTAL=$((TOTAL + 1))
  if "$BIN" "$@" > "$log" 2>&1; then
    printf '%-5s %-44s %s\n' "$id" "$desc" "FAIL (accepted)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: accepted")
  elif grep -q "$expect" "$log"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-44s %s\n' "$id" "$desc" "PASS (rejected: $expect)"
  else
    printf '%-5s %-44s %s\n' "$id" "$desc" "FAIL (wrong rejection: $(tail -1 "$log"))"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: wrong rejection")
  fi
}

# 模型文件
IDENT2="$WORK/identity_x2.json"
gen_model "$IDENT2" '{"format":"moonvsr-sample-model/1","name":"identity_x2","scale":2,"kernel":[[0,0,0],[0,1,0],[0,0,0]],"mix":0}'
IDENT4="$WORK/identity_x4.json"
gen_model "$IDENT4" '{"format":"moonvsr-sample-model/1","name":"identity_x4","scale":4,"kernel":[0,0,0,0,1,0,0,0,0],"mix":0.25}'
IDENT2B="$WORK/identity_x2_flat.json"
gen_model "$IDENT2B" '{"format":"moonvsr-sample-model/1","name":"identity_x2b","scale":2,"kernel":[[0,0,0],[0,1,0],[0,0,0]],"mix":1}'

model_scale=2
run_size_case I01 "identity model x2 -> doubled size" 16 12 "$IDENT2" "-"
model_scale=4
run_size_case I03 "identity model x4 --scale 4" 16 12 "$IDENT4" "4"
model_scale=2
run_size_case I02 "fixtures unsharp model x2 (repo model)" 16 12 "$FIXTURE_MODEL" "-"
run_size_case I04 "flat 9-value kernel model x2" 16 12 "$IDENT2B" "-"
run_flat_case I05 "identity model keeps flat frame byte-exact" 16 12 96 "$IDENT2"

IN="$WORK/in_neg.ppm"
gen_ppm "$IN" 16 12
run_neg_case I06 "negative: --scale 3 vs model x2" "does not match the model output" \
  infer --in "$IN" --out "$WORK/n1.ppm" --model "$IDENT2" --scale 3
run_neg_case I07 "negative: missing model file" "cannot read model file" \
  infer --in "$IN" --out "$WORK/n2.ppm" --model "$WORK/missing.json"
BADJSON="$WORK/bad.json"; printf '{not json' > "$BADJSON"
run_neg_case I08 "negative: invalid JSON model" "not valid JSON" \
  infer --in "$IN" --out "$WORK/n3.ppm" --model "$BADJSON"
BADSCALE="$WORK/scale9.json"
gen_model "$BADSCALE" '{"format":"moonvsr-sample-model/1","name":"s9","scale":9,"kernel":[[0,0,0],[0,1,0],[0,0,0]],"mix":0}'
run_neg_case I09 "negative: model scale 9" "scale must be within 1..4" \
  infer --in "$IN" --out "$WORK/n4.ppm" --model "$BADSCALE"
BADFMT="$WORK/fmt.json"
gen_model "$BADFMT" '{"format":"onnx/1","name":"f","scale":2,"kernel":[[0,0,0],[0,1,0],[0,0,0]],"mix":0}'
run_neg_case I10 "negative: unsupported model format" "unsupported model format" \
  infer --in "$IN" --out "$WORK/n5.ppm" --model "$BADFMT"

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-20: PASS  (%d/%d cases: unified inference adapter drives the sample model end-to-end)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-20: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
