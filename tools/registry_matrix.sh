#!/usr/bin/env bash
# FR-23 验收：模型注册与版本管理（本地模型目录、哈希校验、元数据清单）
# 验收：模型损坏或被篡改时给出明确错误
#
#   G01 register + list：条目含 sha256 元数据
#   G02 verify：完好注册表全部 ok，退出码 0
#   G03 infer --model name@version 经注册表解析端到端成功
#   G04 篡改注册文件（字节翻转）→ infer 明确报 "integrity check failed / tampered"
#   G05 篡改后 verify 检出 tampered，退出码 1
#   G06 损坏（截断）→ infer 明确报错
#   G07 删除注册文件 → verify 标记 missing / infer 报 missing
#   G08 未知模型引用 → "unknown model"
#   G09 重复注册同名同版本但内容不同 → conflict 拒绝
#   G10 幂等注册（同内容）→ 成功
#   G11 清单损坏（非法 JSON）→ 明确错误
#   G12 回归：普通路径 infer 不受影响
#
#   tools/registry_matrix.sh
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

REG="$WORK/reg"
IN="$WORK/in.ppm"
gen_ppm "$IN" 16 12

run_ok_case() { # id desc expect_log
  local id="$1" desc="$2" expect="$3"
  local detail
  local log="$WORK/log_$id.txt"
  TOTAL=$((TOTAL + 1))
  shift 3
  if ! "$BIN" "$@" > "$log" 2>&1; then
    detail="CLI FAIL: $(tail -1 "$log")"
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); return
  fi
  if [ -n "$expect" ] && ! grep -q "$expect" "$log"; then
    detail="missing log '$expect'"
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); return
  fi
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "$id" "$desc" "PASS"
}

run_neg_case() { # id desc expect -- args...
  local id="$1" desc="$2" expect="$3"; shift 3
  local log="$WORK/log_$id.txt"
  TOTAL=$((TOTAL + 1))
  if "$BIN" "$@" > "$log" 2>&1; then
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

# G01: register two models + list
run_ok_case G01 "register + list shows sha256 metadata" "sha256     : " \
  models register --model "$SAMPLE_MODEL" --name sample_unsharp --version 1 --registry "$REG"
"$BIN" models register --model "$ONNX_MODEL" --name identity_nchw --version 1 --registry "$REG" >> "$WORK/log_G01b.txt" 2>&1
if ! grep -q "identity_nchw@1" "$WORK/log_G01b.txt"; then
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1)); FAIL_LIST+=("G01b: second register failed")
  printf '%-5s %-46s %s\n' "G01b" "second register" "FAIL"
fi

# G02: verify clean registry (exit 0)
TOTAL=$((TOTAL + 1))
if "$BIN" models verify --registry "$REG" > "$WORK/log_G02.txt" 2>&1; then
  if grep -q "2 ok, 0 tampered/missing" "$WORK/log_G02.txt"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "G02" "verify clean registry" "PASS (2 ok)"
  else
    printf '%-5s %-46s %s\n' "G02" "verify clean registry" "FAIL (unexpected summary)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("G02: unexpected summary")
  fi
else
  printf '%-5s %-46s %s\n' "G02" "verify clean registry" "FAIL (nonzero exit)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("G02: nonzero exit")
fi

# G03: infer via registry reference
TOTAL=$((TOTAL + 1))
if "$BIN" infer --in "$IN" --out "$WORK/g03.ppm" --model sample_unsharp@1 --registry "$REG" \
    > "$WORK/log_G03.txt" 2>&1 \
   && python3 "$ROOT/tools/lib/verify_size.py" "$WORK/g03.ppm" 32 24 > /dev/null 2>&1; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "G03" "infer via name@version reference" "PASS (32x24)"
else
  detail="$(tail -1 "$WORK/log_G03.txt")"
  printf '%-5s %-46s %s\n' "G03" "infer via name@version reference" "FAIL: $detail"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("G03: $detail")
fi

# G04: tamper a registered file -> explicit integrity error on infer
python3 -c "
import sys
p = sys.argv[1]
data = bytearray(open(p, 'rb').read())
data[40] = (data[40] + 7) % 256
open(p, 'wb').write(bytes(data))
" "$REG/sample_unsharp@1.json"
run_neg_case G04 "tampered file -> integrity error" "integrity check failed" \
  infer --in "$IN" --out "$WORK/g04.ppm" --model sample_unsharp@1 --registry "$REG"

# G05: verify detects the tampered entry, exit code 1
TOTAL=$((TOTAL + 1))
if "$BIN" models verify --registry "$REG" > "$WORK/log_G05.txt" 2>&1; then
  printf '%-5s %-46s %s\n' "G05" "verify flags tampered entry" "FAIL (exit 0)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("G05: exit 0")
elif grep -q "1 ok, 1 tampered/missing" "$WORK/log_G05.txt"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "G05" "verify flags tampered entry" "PASS (1 tampered, exit 1)"
else
  printf '%-5s %-46s %s\n' "G05" "verify flags tampered entry" "FAIL (no summary)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("G05: no summary")
fi

# restore the tampered file from the source fixture
cp "$SAMPLE_MODEL" "$REG/sample_unsharp@1.json"

# G06: corrupted (truncated) file
head -c 30 "$REG/sample_unsharp@1.json" > "$WORK/corrupt.tmp" && mv "$WORK/corrupt.tmp" "$REG/sample_unsharp@1.json"
run_neg_case G06 "corrupted (truncated) file -> integrity error" "integrity check failed" \
  infer --in "$IN" --out "$WORK/g06.ppm" --model sample_unsharp@1 --registry "$REG"
cp "$SAMPLE_MODEL" "$REG/sample_unsharp@1.json"

# G07: registered file removed
rm -f "$REG/sample_unsharp@1.json"
run_neg_case G07 "removed file -> missing error" "model file missing" \
  infer --in "$IN" --out "$WORK/g07.ppm" --model sample_unsharp@1 --registry "$REG"
"$BIN" models register --model "$SAMPLE_MODEL" --name sample_unsharp --version 1 --registry "$REG" > /dev/null 2>&1

# G08: unknown model reference
run_neg_case G08 "unknown model reference" "unknown model nosuch@3" \
  infer --in "$IN" --out "$WORK/g08.ppm" --model nosuch@3 --registry "$REG"

# G09: conflicting re-registration (different bytes, same name/version)
python3 -c "
import sys
src, dst = sys.argv[1], sys.argv[2]
data = bytearray(open(src, 'rb').read())
data[5] = (data[5] + 1) % 256
open(dst, 'wb').write(bytes(data))
" "$SAMPLE_MODEL" "$WORK/other.json"
run_neg_case G09 "conflicting re-registration" "registry conflict" \
  models register --model "$WORK/other.json" --name sample_unsharp --version 1 --registry "$REG"

# G10: idempotent re-registration (same bytes)
run_ok_case G10 "idempotent re-registration (same bytes)" "" \
  models register --model "$SAMPLE_MODEL" --name sample_unsharp --version 1 --registry "$REG"

# G11: corrupted manifest (invalid JSON)
cp "$REG/manifest.json" "$WORK/manifest.bak"
printf '{not json' > "$REG/manifest.json"
run_neg_case G11 "corrupted manifest (invalid JSON)" "not valid JSON" \
  infer --in "$IN" --out "$WORK/g11.ppm" --model sample_unsharp@1 --registry "$REG"
cp "$WORK/manifest.bak" "$REG/manifest.json"

# G12: plain-path infer regression
TOTAL=$((TOTAL + 1))
if "$BIN" infer --in "$IN" --out "$WORK/g12.ppm" --model "$SAMPLE_MODEL" \
    > "$WORK/log_G12.txt" 2>&1 \
   && python3 "$ROOT/tools/lib/verify_size.py" "$WORK/g12.ppm" 32 24 > /dev/null 2>&1; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "G12" "plain-path infer regression" "PASS"
else
  printf '%-5s %-46s %s\n' "G12" "plain-path infer regression" "FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("G12: regression")
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-23: PASS  (%d/%d cases: registry integrity catches corrupted/tampered models)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-23: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
