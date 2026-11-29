#!/usr/bin/env bash
# FR-17 验收：断点续跑（checkpoint resume），任务中断后从上次进度继续
#
# 开关语义（--resume，无值开关，适用于 --in-dir / --in-raw 路径）：
#   - 完整的输出帧（P6 PPM 头 + 尺寸匹配 + 数据长度完整）被跳过；
#   - 截断/损坏/尺寸不符的残留文件被检测并重新渲染；
#   - 续跑第一个待处理帧前，把之前最后 (window-1)/2 个已完成帧重新喂入
#     处理器（丢弃输出，warm-up 因果历史），保证续跑输出与一次跑完逐像素一致；
#   - 默认（无 --resume）行为不变：全部重写覆盖。
#
#   RS01 usage 提示 --resume 开关与语义
#   RS02 尾部中断续跑 == 一次跑完（时序融合开启，逐像素一致）【核心】
#   RS03 链式中断（每次删最后一帧 ×3 次 resume）== 一次跑完（逐像素一致）
#   RS04 截断残帧被检测并重写 == 一次跑完（逐像素一致）
#   RS05 默认无 --resume：垃圾帧被覆盖 == 一次跑完（逐像素一致）
#   RS06 resume 摘要行（resume  : 3/6 ... continuing from frame 4 + 3 skipped）
#   RS07 全部完成后再次 --resume：nothing to do，输出不变
#   RS08 全新输出目录 --resume == 无 resume 直接跑
#   RS09 raw 路径 resume（--limit 3 中断 → 全量 --resume）== 一次跑完
#   RS10 视频端到端 --resume：第二次运行全跳过 + verify PASS
#
#   tools/resume_matrix.sh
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
FIXTURES="$ROOT/fixtures/resume"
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

gen_raw() { # file w h n（rgb24 运动序列）
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import sys

out, W, H, N = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
buf = bytearray()
for i in range(N):
    for y in range(H):
        for x in range(W):
            buf += bytes(((x * 3 + i * 24) % 256, (y * 7 + i * 12) % 256, 128))
with open(out, "wb") as f:
    f.write(bytes(buf))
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

printf '%-5s %-48s %s\n' "case" "assertion" "detail"
echo "----------------------------------------------------------------------------------------------------------"

run_case() { # id desc out_dir extra args...
  local id="$1" desc="$2" out="$3"
  shift 3
  local log="$WORK/log_$id.txt"
  rm -rf "$out"
  if ! "$BIN" upscale --in-dir "$IN" --out-dir "$out" "$@" \
      > "$log" 2>&1; then
    printf '%-5s %-48s %s\n' "$id" "$desc" "CLI FAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: CLI failed"); cp "$log" "$WORK/fail_$id.log"
    return 1
  fi
  return 0
}

resume_case() { # id desc out_dir extra args...（续跑：保留输出目录不删除）
  local id="$1" desc="$2" out="$3"
  shift 3
  local log="$WORK/log_$id.txt"
  if ! "$BIN" upscale --in-dir "$IN" --out-dir "$out" "$@" \
      > "$log" 2>&1; then
    printf '%-5s %-48s %s\n' "$id" "$desc" "CLI FAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: CLI failed"); cp "$log" "$WORK/fail_$id.log"
    return 1
  fi
  return 0
}

cmp_case() { # id desc dir_a dir_b
  local id="$1" desc="$2" dir_a="$3" dir_b="$4"
  local detail
  TOTAL=$((TOTAL + 1))
  if detail="$(python3 "$VERIFY_WINDOW" "$dir_a" "$dir_b" 2>&1)"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-48s %s\n' "$id" "$desc" "$detail"
  else
    printf '%-5s %-48s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $desc")
  fi
}

# RS01: usage 提示 --resume
TOTAL=$((TOTAL + 1))
"$BIN" > "$WORK/log_RS01.txt" 2>&1
if grep -qF -- '--resume' "$WORK/log_RS01.txt" && \
   grep -qF 'checkpoint resume (FR-17)' "$WORK/log_RS01.txt"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-48s %s\n' "RS01" "usage lists --resume switch" "PASS (option + semantics documented)"
else
  printf '%-5s %-48s %s\n' "RS01" "usage lists --resume switch" "FAIL (usage missing --resume)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("RS01: usage missing --resume")
fi

# 全量基准（时序融合开启）
run_case REF "prep: uninterrupted baseline" "$WORK/out_full" --temporal 0.4 --window 5 --quiet || true

# RS02: 尾部中断续跑 == 一次跑完【核心：warm-up 保证逐像素一致】
run_case RS02a "prep: run then cut last 3 frames" "$WORK/out_part" --temporal 0.4 --window 5 --quiet || true
rm -f "$WORK/out_part/frame_000003.ppm" "$WORK/out_part/frame_000004.ppm" "$WORK/out_part/frame_000005.ppm"
resume_case RS02b "resume after tail interruption" "$WORK/out_part" --temporal 0.4 --window 5 --resume --quiet || true
cmp_case RS02 "tail interruption == uninterrupted" "$WORK/out_part" "$WORK/out_full"

# RS03: 链式中断（每次删最后一帧，3 次 resume）
run_case RS03a "prep: chained interruption run" "$WORK/out_chain" --temporal 0.4 --window 5 --quiet || true
for n in 5 4 3; do
  f="$(printf 'frame_%06d.ppm' "$n")"
  rm -f "$WORK/out_chain/$f"
  "$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_chain" --temporal 0.4 --window 5 --resume --quiet \
    >> "$WORK/log_RS03.txt" 2>&1 || true
done
cmp_case RS03 "chained interruptions == uninterrupted" "$WORK/out_chain" "$WORK/out_full"

# RS04: 截断残帧被检测并重写
run_case RS04a "prep: truncate one output frame" "$WORK/out_trunc" --temporal 0.4 --window 5 --quiet || true
python3 - "$WORK/out_trunc/frame_000002.ppm" <<'PYEOF'
import sys

path = sys.argv[1]
data = open(path, "rb").read()
open(path, "wb").write(data[:200])
PYEOF
resume_case RS04b "resume re-renders truncated frame" "$WORK/out_trunc" --temporal 0.4 --window 5 --resume --quiet || true
cmp_case RS04 "truncated frame detected and re-rendered" "$WORK/out_trunc" "$WORK/out_full"

# RS05: 默认无 --resume 覆盖垃圾帧（行为不变）
run_case RS05a "prep: corrupt one output frame" "$WORK/out_garbage" --temporal 0.4 --window 5 --quiet || true
printf 'bogus not a ppm' > "$WORK/out_garbage/frame_000001.ppm"
run_case RS05b "no --resume rewrites everything" "$WORK/out_garbage" --temporal 0.4 --window 5 --quiet || true
cmp_case RS05 "default overwrites corrupt frames" "$WORK/out_garbage" "$WORK/out_full"

# RS06: resume 摘要行 + skipped 计数（基于 RS02 的续跑日志）
TOTAL=$((TOTAL + 1))
if grep -qF 'resume  : 3/6 frames already done, continuing from frame 4' "$WORK/log_RS02b.txt" && \
   grep -qF '| 3 skipped' "$WORK/log_RS02b.txt"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-48s %s\n' "RS06" "resume summary + skipped count" "PASS (resume line + '3 skipped' in summary)"
else
  printf '%-5s %-48s %s\n' "RS06" "resume summary + skipped count" "FAIL (resume/skipped lines missing)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("RS06: resume summary missing")
fi

# RS07: 全部完成后再次 --resume
resume_case RS07a "resume again over complete output" "$WORK/out_part" --temporal 0.4 --window 5 --resume --quiet || true
if grep -qF 'resume  : all 6 frames already done, nothing to do' "$WORK/log_RS07a.txt"; then
  cmp_case RS07 "all-done rerun keeps output intact" "$WORK/out_part" "$WORK/out_full"
else
  TOTAL=$((TOTAL + 1))
  printf '%-5s %-48s %s\n' "RS07" "all-done rerun keeps output intact" "FAIL (nothing-to-do line missing)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("RS07: nothing-to-do missing")
fi

# RS08: 全新输出目录 --resume == 无 resume
run_case RS08a "resume on a fresh output dir" "$WORK/out_fresh" --temporal 0.4 --window 5 --resume --quiet || true
cmp_case RS08 "fresh dir with --resume == plain run" "$WORK/out_fresh" "$WORK/out_full"

# RS09: raw 路径 resume（--limit 3 中断 → 全量 --resume）
gen_raw "$WORK/frames.rgb24" 32 18 6
run_case RS09a "prep: raw uninterrupted baseline" "$WORK/out_raw_full" \
  --in-raw "$WORK/frames.rgb24" --raw-format rgb24 --width 32 --height 18 --temporal 0.4 --window 5 --quiet || true
run_case RS09b "prep: raw run cut to 3 frames" "$WORK/out_raw" \
  --in-raw "$WORK/frames.rgb24" --raw-format rgb24 --width 32 --height 18 --limit 3 --temporal 0.4 --window 5 --quiet || true
resume_case RS09c "raw resume completes the run" "$WORK/out_raw" \
  --in-raw "$WORK/frames.rgb24" --raw-format rgb24 --width 32 --height 18 --temporal 0.4 --window 5 --resume --quiet || true
cmp_case RS09 "raw interruption == uninterrupted" "$WORK/out_raw" "$WORK/out_raw_full"

# RS10: 视频端到端 --resume（第二次运行全跳过）
TOTAL=$((TOTAL + 1))
VLOG1="$WORK/log_RS10a.txt"
VLOG2="$WORK/log_RS10b.txt"
PIPE_OK=1
"$ROOT/tools/ffmpeg_vsr.sh" "$SAMPLE" "$WORK/out_RS10.mp4" 2 --resume > "$VLOG1" 2>&1 || PIPE_OK=0
"$ROOT/tools/ffmpeg_vsr.sh" "$SAMPLE" "$WORK/out_RS10.mp4" 2 --resume > "$VLOG2" 2>&1 || PIPE_OK=0
DETAIL="$(sed 's/\x1b\[[0-9;]*m//g' "$VLOG2" | grep -E '\[PASS\] (resolution|frame count)' | head -2 | tr '\n' ' ' | awk '{$1=$1};1')"
RESUME_ALL="$(grep -aF 'frames already done, nothing to do' "$VLOG2" | head -1)"
if [ "$PIPE_OK" = "1" ] && [ -n "$RESUME_ALL" ]; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-48s %s\n' "RS10" "video end-to-end --resume skip-all" "${DETAIL:-PASS} (${RESUME_ALL#resume  : })"
else
  printf '%-5s %-48s %s\n' "RS10" "video end-to-end --resume skip-all" "FAIL (pipeline=$PIPE_OK, all-done line: ${RESUME_ALL:-missing})"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("RS10: video resume failed")
fi

echo "----------------------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-17: PASS  (%d/%d cases: interrupted runs resume from the last progress, history warmed up, output pixel-identical to uninterrupted runs)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-17: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
