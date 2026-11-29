#!/usr/bin/env bash
# FR-12 验收：模型选择、参数（尺度/窗口/tile）与流水线绑定，配置可复现，
# 输出包含使用配置摘要
#
#   C01 model=fast 输出 == 显式 sharpen=0 temporal=0（预设绑定生效）
#   C02 --config 文件加载 == 等效显式参数（逐像素一致）
#   C03 tile=64 == tile=0（分块执行数值透明，逐像素一致）
#   C04 奇数尺寸 65x37 tile=32 == tile=0（非整除边界）
#   C05 config-out 复现闭环：首次运行保存配置 -> 再次加载复现（逐像素一致）
#   C06 配置摘要：stdout 含 "config :" 行且字段齐全
#   C07 负向：--model unknown / --tile 16 / config 未知 key 必须被明确拒绝
#   C08 model=fast 与 default 输出不同（模型选择真实影响流水线）
#   C09 视频端到端 --model fast --tile 128（全链路 + verify_video 断言）
#
#   tools/config_matrix.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERIFY_WINDOW="$ROOT/tools/lib/verify_window.py"
BIN="${MOONVSR_BIN:-$ROOT/_build/native/release/build/cmd/main/main.exe}"
if [ ! -x "$BIN" ]; then
  BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"
fi
if [ ! -x "$BIN" ]; then
  echo "moonVSR binary not found. Run: moon build --target native --release" >&2
  exit 1
fi
FIXTURES="$ROOT/fixtures/config"
SAMPLE="$FIXTURES/sample_320x180.mp4"

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

mkdir -p "$FIXTURES"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gen_ppm() { # dir w h n（帧号编码进图案，保证帧间有运动）
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import os
import sys

out, W, H, N = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
os.makedirs(out, exist_ok=True)
for i in range(N):
    buf = bytearray()
    for y in range(H):
        for x in range(W):
            r = (x * 3 + i * 24) % 256
            g = (y * 7 + i * 12) % 256
            b = 128 + ((x // 8 + y // 8 + i) % 2) * 60
            buf += bytes((r, g, b))
    with open(os.path.join(out, f"frame_{i:06d}.ppm"), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(buf))
PYEOF
}

sample_ok() {
  local f="$1" err="$WORK/sample_check.err"
  [ -s "$f" ] || return 1
  ffmpeg -v error -i "$f" -f null - 2>"$err" || return 1
  [ -s "$err" ] && return 1
  return 0
}

if sample_ok "$SAMPLE"; then
  echo "[cache] reuse $SAMPLE" >&2
else
  echo "[gen] 320x180 / 30fps / 2s sample -> $SAMPLE"
  rm -f "$SAMPLE"
  ffmpeg -v error -y -f lavfi -i testsrc2=size=320x180:rate=30 -t 2 \
    -pix_fmt yuv420p -c:v libx264 -crf 18 "$SAMPLE" \
    || { rm -f "$SAMPLE"; echo "failed to generate sample" >&2; exit 1; }
fi

IN="$WORK/in"
gen_ppm "$IN" 64 36 6
IN_ODD="$WORK/in_odd"
gen_ppm "$IN_ODD" 65 37 3

CFG="$WORK/pipeline.cfg"
cat > "$CFG" <<'EOF'
# FR-12 pipeline config
model = default
scale = 2
sharpen = 0.5
temporal = 0.3
window = 5
EOF

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-44s %s\n' "case" "assertion" "detail"
echo "------------------------------------------------------------------------------------------------------"

run_case() { # id desc out_dir extra args...
  local id="$1" desc="$2" out="$3"
  shift 3
  local log="$WORK/log_$id.txt"
  rm -rf "$out"
  if ! "$BIN" upscale --in-dir "$IN" --out-dir "$out" "$@" \
      > "$log" 2>&1; then
    printf '%-5s %-44s %s\n' "$id" "$desc" "CLI FAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: CLI failed"); cp "$log" "$WORK/fail_$id.log"
    return 1
  fi
  return 0
}

cmp_case() { # id desc dir_a dir_b [verify args...]
  local id="$1" desc="$2" dir_a="$3" dir_b="$4"
  shift 4
  local detail
  TOTAL=$((TOTAL + 1))
  if detail="$(python3 "$VERIFY_WINDOW" "$dir_a" "$dir_b" "$@" 2>&1)"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-44s %s\n' "$id" "$desc" "$detail"
  else
    printf '%-5s %-44s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $desc")
  fi
}

# C01: 预设绑定 —— model=fast 等价显式 sharpen=0 temporal=0
run_case C01a "prep: model=fast" "$WORK/out_fast" --model fast --quiet || true
run_case C01b "prep: explicit zeros" "$WORK/out_zero" --sharpen 0 --temporal 0 --quiet || true
cmp_case C01 "model=fast == sharpen=0 temporal=0" "$WORK/out_fast" "$WORK/out_zero"

# C02: --config 文件 == 等效显式参数
run_case C02a "prep: --config file" "$WORK/out_cfg" --config "$CFG" --quiet || true
run_case C02b "prep: explicit equiv" "$WORK/out_expl" --sharpen 0.5 --temporal 0.3 --window 5 --quiet || true
cmp_case C02 "--config == explicit args" "$WORK/out_cfg" "$WORK/out_expl"

# C03: tile 数值透明
run_case C03a "prep: tile=64" "$WORK/out_t64" --sharpen 0.5 --temporal 0.3 --tile 64 --quiet || true
run_case C03b "prep: tile=0" "$WORK/out_t0" --sharpen 0.5 --temporal 0.3 --quiet || true
cmp_case C03 "tile=64 == tile=0" "$WORK/out_t64" "$WORK/out_t0"

# C04: 奇数尺寸 + 非整除 tile
rm -rf "$WORK/out_t32o" "$WORK/out_t0o"
"$BIN" upscale --in-dir "$IN_ODD" --out-dir "$WORK/out_t32o" --sharpen 0.5 --tile 32 --quiet \
  > "$WORK/log_C04a.txt" 2>&1 || true
"$BIN" upscale --in-dir "$IN_ODD" --out-dir "$WORK/out_t0o" --sharpen 0.5 --quiet \
  > "$WORK/log_C04b.txt" 2>&1 || true
cmp_case C04 "odd 65x37 tile=32 == tile=0" "$WORK/out_t32o" "$WORK/out_t0o"

# C05: config-out 复现闭环
run_case C05a "prep: run + --config-out" "$WORK/out_r1" --sharpen 0.5 --temporal 0.3 --window 5 --tile 64 \
  --config-out "$WORK/eff.cfg" --quiet || true
run_case C05b "prep: rerun with saved cfg" "$WORK/out_r2" --config "$WORK/eff.cfg" --quiet || true
cmp_case C05 "config-out reproduces run" "$WORK/out_r1" "$WORK/out_r2"

# C06: 摘要行字段齐全
TOTAL=$((TOTAL + 1))
SUMMARY_OK=1
SUMMARY_LOG="$WORK/log_C06.txt"
"$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_c06" --model fast --tile 48 --config-out "$WORK/eff_c06.cfg" \
  --quiet > "$SUMMARY_LOG" 2>&1
DETAIL=""
for field in 'config  :' 'model=fast' 'scale=2' 'sharpen=0' 'temporal=0' 'window=3' 'tile=48'; do
  if ! grep -q -- "$field" "$SUMMARY_LOG"; then
    SUMMARY_OK=0
    DETAIL="missing: $field"
    break
  fi
done
if [ "$SUMMARY_OK" = "1" ] && grep -q '^engine = ' "$WORK/eff_c06.cfg" && grep -q '^model = fast' "$WORK/eff_c06.cfg"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-44s %s\n' "C06" "summary line + config-out fields" "PASS (config : model/scale/sharpen/temporal/window/tile + engine)"
else
  printf '%-5s %-44s %s\n' "C06" "summary line + config-out fields" "FAIL ${DETAIL}"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("C06: summary/config-out fields missing")
fi

# C07: 负向拒绝
run_neg_case() { # id desc args...
  local id="$1" desc="$2"
  shift 2
  local log="$WORK/log_neg_$id.txt"
  TOTAL=$((TOTAL + 1))
  if "$BIN" upscale --in "$IN/frame_000000.ppm" --out "$WORK/neg_$id.ppm" "$@" \
      > "$log" 2>&1; then
    printf '%-5s %-44s %s\n' "$id" "$desc" "FAIL (accepted)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: accepted")
  elif grep -qE 'unknown model|tile must be|unknown config key' "$log"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-44s %s\n' "$id" "$desc" "PASS (rejected: $(grep -oE 'unknown model.*|tile must be.*|unknown config key.*' "$log" | head -1))"
  else
    printf '%-5s %-44s %s\n' "$id" "$desc" "FAIL (unexpected rejection)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: unexpected rejection message")
  fi
}
run_neg_case C07a "negative: --model unknown" --model bogus
run_neg_case C07b "negative: --tile 16" --tile 16
printf 'bogus = 1\n' > "$WORK/bad.cfg"
run_neg_case C07c "negative: unknown config key" --config "$WORK/bad.cfg"

# C08: 模型选择真实影响输出（fast vs default 必须不同）
run_case C08a "prep: model=default" "$WORK/out_def" --quiet || true
cmp_case C08 "model=fast != default" "$WORK/out_fast" "$WORK/out_def" --expect-diff

# C09: 视频端到端
TOTAL=$((TOTAL + 1))
VLOG="$WORK/log_C09.txt"
if ! "$ROOT/tools/ffmpeg_vsr.sh" "$SAMPLE" "$WORK/out_C09.mp4" 2 0.5 0.3 --model fast --tile 128 > "$VLOG" 2>&1; then
  printf '%-5s %-44s %s\n' "C09" "video end-to-end --model fast --tile 128" "PIPELINE FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("C09: pipeline failed"); cp "$VLOG" "$WORK/fail_C09.log"
else
  DETAIL="$(sed 's/\x1b\[[0-9;]*m//g' "$VLOG" | grep -E '\[PASS\] (resolution|frame count)' | head -2 | tr '\n' ' ' | awk '{$1=$1};1')"
  PASSED=$((PASSED + 1))
  printf '%-5s %-44s %s\n' "C09" "video end-to-end --model fast --tile 128" "${DETAIL:-PASS}"
fi

echo "------------------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-12: PASS  (%d/%d cases: model/tile/config bound to the pipeline, reproducible config, summary printed)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-12: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
