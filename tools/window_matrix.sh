#!/usr/bin/env bash
# FR-11 验收：时序窗口参数（1/3/5/7），窗口大小可配置，边界帧有明确收缩策略
#
# 边界策略：因果窗口 = 当前帧 + 前 (window-1)/2 帧；序列头部历史不足时窗口
# 收缩到可用帧数（权重按可用帧重新归一化，不做复制填充），分辨率变化清空历史。
#
#   W01 window=1 + temporal>0 输出与 temporal=0 逐帧一致（窗口 1 = 时序关闭）
#   W02 window=3 首帧 == window=1 首帧（序列头无历史 → 窗口收缩）
#   W03 window=5 与 window=3 前 2 帧一致（两者可用历史相同：0、1 帧）
#   W04 window=5 与 window=7 前 3 帧一致，帧 4 起分叉（窗口 7 满 3 帧历史）
#   W05 window=7 全序列 != 无时序基准（多帧融合真实生效）
#   W06/W07 负向 window=2 / window=4 必须被明确拒绝
#   W08 视频端到端 --window 7（ffmpeg_vsr.sh 全链路 + verify_video 断言）
#
#   tools/window_matrix.sh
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
FIXTURES="$ROOT/fixtures/window"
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

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-38s %s\n' "case" "assertion" "detail"
echo "-----------------------------------------------------------------------------------------------"

run_seq() { # out_dir window temporal
  local out="$1" window="$2" temporal="$3"
  rm -rf "$out"
  "$BIN" upscale --in-dir "$IN" --out-dir "$out" --scale 2 --sharpen 0.5 \
    --temporal "$temporal" --window "$window" --quiet \
    > "$WORK/log_seq_$(basename "$out").txt" 2>&1
}

cmp_case() { # id desc dir_a dir_b [extra verify args...]
  local id="$1" desc="$2" dir_a="$3" dir_b="$4"
  shift 4
  local detail
  TOTAL=$((TOTAL + 1))
  if detail="$(python3 "$VERIFY_WINDOW" "$dir_a" "$dir_b" "$@" 2>&1)"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-38s %s\n' "$id" "$desc" "$detail"
  else
    printf '%-5s %-38s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $desc")
  fi
}

# 基准：temporal=0（纯空间超分）；各窗口序列 temporal=0.4
run_seq "$WORK/out_base" 1 0.0
run_seq "$WORK/out_w1" 1 0.4
run_seq "$WORK/out_w3" 3 0.4
run_seq "$WORK/out_w5" 5 0.4
run_seq "$WORK/out_w7" 7 0.4

cmp_case W01 "window=1 == temporal=0 (off)" "$WORK/out_w1" "$WORK/out_base"
cmp_case W02 "window=3 head frame == window=1" "$WORK/out_w3" "$WORK/out_base" --to 1
cmp_case W03 "window=5 == window=3 (frames 1-2)" "$WORK/out_w5" "$WORK/out_w3" --to 2
cmp_case W04 "window=5 == window=7 (frames 1-3)" "$WORK/out_w7" "$WORK/out_w5" --to 3
cmp_case W05 "window=7 diverges from frame 4" "$WORK/out_w7" "$WORK/out_w5" --from 4 --expect-diff
cmp_case W06 "window=7 != no-temporal base" "$WORK/out_w7" "$WORK/out_base" --expect-diff

run_neg_case() { # id desc window
  local id="$1" desc="$2" window="$3"
  local log="$WORK/log_neg_$id.txt"
  TOTAL=$((TOTAL + 1))
  if "$BIN" upscale --in "$IN/frame_000000.ppm" --out "$WORK/neg_$id.ppm" \
      --scale 2 --window "$window" > "$log" 2>&1; then
    printf '%-5s %-38s %s\n' "$id" "$desc" "FAIL (accepted)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: window=$window accepted")
  elif grep -q "window must be one of 1/3/5/7" "$log"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-38s %s\n' "$id" "$desc" "PASS (rejected: window must be one of 1/3/5/7)"
  else
    printf '%-5s %-38s %s\n' "$id" "$desc" "FAIL (rejected without expected message)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: window=$window unexpected rejection")
  fi
}

run_neg_case W07 "negative: window=2" 2
run_neg_case W08 "negative: window=4" 4

# 视频端到端：--window 7 全链路（抽帧 -> GPU 窗口超分 -> 编码 -> 一致性校验）
run_video_case() { # id desc
  local id="$1" desc="$2"
  local out="$WORK/out_$id.mp4" log="$WORK/log_$id.txt" detail
  TOTAL=$((TOTAL + 1))
  if ! "$ROOT/tools/ffmpeg_vsr.sh" "$SAMPLE" "$out" 2 0.5 0.4 --window 7 > "$log" 2>&1; then
    printf '%-5s %-38s %s\n' "$id" "$desc" "PIPELINE FAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: pipeline failed"); cp "$log" "$WORK/fail_$id.log"; return
  fi
  detail="$(sed 's/\x1b\[[0-9;]*m//g' "$log" | grep -E '\[PASS\] (resolution|frame count)' | head -2 | tr '\n' ' ' | awk '{$1=$1};1')"
  PASSED=$((PASSED + 1))
  printf '%-5s %-38s %s\n' "$id" "$desc" "${detail:-PASS}"
}

run_video_case W09 "video end-to-end --window 7"

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-11: PASS  (%d/%d cases: window 1/3/5/7 configurable, head frames shrink the window, no padding)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-11: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
