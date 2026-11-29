#!/usr/bin/env bash
# FR-16 验收：时域稳定性控制（anti-flicker 开关），减少帧间闪烁；主观样例可对比
#
# 开关语义（--anti-flicker on|off，默认 on）：off 为硬关闭 —— temporal 强制 0，
# 但显式 --temporal 仍然优先；on 保持 preset/config/flag 提供的时序权重。
# GPU/CUDA 管线零改动：off 即 temporal=0，复用 FR-11 时序窗口机制。
# 优先级：显式 CLI flag > anti-flicker off > config 条目 > quality preset > 内置默认。
#
#   S01 usage 提示 --anti-flicker 开关与说明
#   S02 off == 显式 --temporal 0（其余参数相同，逐像素一致）
#   S03 off 覆盖 quality preset 的 temporal（0.35→0），其余档位参数保留（逐像素一致）
#   S04 off != on（开关真实生效，输出有差异）
#   S05 显式 --temporal 0.2 优先于 off（逐像素一致）
#   S06 on == 不传开关（默认行为不变，逐像素一致）
#   S07 config "antiflicker = off" == --anti-flicker off（逐像素一致）
#   S08 摘要行 antiflicker=off + config-out 回写含 antiflicker 键
#   S09 config-out 往返：off 保存 → 回读复现（逐像素一致）
#   S10/S11 负向 --anti-flicker bogus / config antiflicker=bogus 明确拒绝
#   S12 视频端到端 --anti-flicker off（阶段行显示 + verify_video 断言）
#   S13 主观样例对比：stability_demo.sh 生成 off/on/compare 三样例 + 闪烁度量 on < off
#
#   tools/stability_matrix.sh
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
FIXTURES="$ROOT/fixtures/stability"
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

printf '%-5s %-46s %s\n' "case" "assertion" "detail"
echo "--------------------------------------------------------------------------------------------------------"

run_case() { # id desc out_dir extra args...
  local id="$1" desc="$2" out="$3"
  shift 3
  local log="$WORK/log_$id.txt"
  rm -rf "$out"
  if ! "$BIN" upscale --in-dir "$IN" --out-dir "$out" "$@" \
      > "$log" 2>&1; then
    printf '%-5s %-46s %s\n' "$id" "$desc" "CLI FAIL"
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
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
  else
    printf '%-5s %-46s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $desc")
  fi
}

# S01: usage 提示 --anti-flicker
TOTAL=$((TOTAL + 1))
"$BIN" > "$WORK/log_S01.txt" 2>&1
if grep -qF -- '--anti-flicker on|off' "$WORK/log_S01.txt" && \
   grep -qF 'off is a hard temporal switch' "$WORK/log_S01.txt"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "S01" "usage lists --anti-flicker switch" "PASS (option + off semantics documented)"
else
  printf '%-5s %-46s %s\n' "S01" "usage lists --anti-flicker switch" "FAIL (usage missing --anti-flicker)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("S01: usage missing --anti-flicker")
fi

# S02: off == 显式 --temporal 0（balanced 其余参数）
run_case S02a "prep: --anti-flicker off" "$WORK/out_af_off" --anti-flicker off --quiet || true
run_case S02b "prep: explicit temporal=0" "$WORK/out_t0" --model default --sharpen 0.6 --temporal 0 --window 3 --quiet || true
cmp_case S02 "off == explicit temporal=0" "$WORK/out_af_off" "$WORK/out_t0"

# S03: off 覆盖 quality preset 的 temporal，其余档位参数保留
run_case S03a "prep: quality preset + off" "$WORK/out_q_off" --quality quality --anti-flicker off --quiet || true
run_case S03b "prep: quality template w/ t=0" "$WORK/out_q_t0" --sharpen 0.8 --window 5 --temporal 0 --quiet || true
cmp_case S03 "off zeroes preset temporal only" "$WORK/out_q_off" "$WORK/out_q_t0"

# S04: off != on（quality 档下开关真实生效）
run_case S04a "prep: quality preset + on" "$WORK/out_q_on" --quality quality --quiet || true
cmp_case S04 "off != on (switch is effective)" "$WORK/out_q_off" "$WORK/out_q_on" --expect-diff

# S05: 显式 --temporal 优先于 off
run_case S05a "prep: off + explicit temporal=0.2" "$WORK/out_off_t" --anti-flicker off --temporal 0.2 --quiet || true
run_case S05b "prep: explicit temporal=0.2" "$WORK/out_t2" --model default --sharpen 0.6 --temporal 0.2 --window 3 --quiet || true
cmp_case S05 "explicit --temporal wins over off" "$WORK/out_off_t" "$WORK/out_t2"

# S06: on == 不传开关
run_case S06a "prep: --anti-flicker on" "$WORK/out_af_on" --anti-flicker on --quiet || true
run_case S06b "prep: no switch (default)" "$WORK/out_default" --quiet || true
cmp_case S06 "on == default (no switch)" "$WORK/out_af_on" "$WORK/out_default"

# S07: config antiflicker 键
printf 'antiflicker = off\n' > "$WORK/af_off.cfg"
run_case S07a "prep: config antiflicker=off" "$WORK/out_cfg_off" --config "$WORK/af_off.cfg" --quiet || true
cmp_case S07 "config antiflicker key == --anti-flicker" "$WORK/out_cfg_off" "$WORK/out_af_off"

# S08: 摘要行 + config-out 字段
run_case S08a "prep: off + config-out" "$WORK/out_s08" --anti-flicker off --config-out "$WORK/eff_af.cfg" || true
TOTAL=$((TOTAL + 1))
if grep -q 'antiflicker=off' "$WORK/log_S08a.txt" && grep -q 'antiflicker = off' "$WORK/eff_af.cfg"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-46s %s\n' "S08" "summary + config-out carry antiflicker" "PASS (summary antiflicker=off + cfg key)"
else
  printf '%-5s %-46s %s\n' "S08" "summary + config-out carry antiflicker" "FAIL (summary or cfg-out missing antiflicker)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("S08: summary/config-out missing antiflicker")
fi

# S09: config-out 往返复现
run_case S09a "prep: rerun with saved cfg" "$WORK/out_round" --config "$WORK/eff_af.cfg" --quiet || true
cmp_case S09 "config-out round-trips antiflicker" "$WORK/out_round" "$WORK/out_af_off"

# S10/S11: 负向拒绝
run_neg_case() { # id desc args...
  local id="$1" desc="$2"
  shift 2
  local log="$WORK/log_neg_$id.txt"
  TOTAL=$((TOTAL + 1))
  if "$BIN" upscale --in "$IN/frame_000000.ppm" --out "$WORK/neg_$id.ppm" "$@" \
      > "$log" 2>&1; then
    printf '%-5s %-46s %s\n' "$id" "$desc" "FAIL (accepted)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: accepted")
  elif grep -qF 'unknown anti-flicker value: bogus (available: on, off)' "$log"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "$id" "$desc" "PASS (rejected: unknown anti-flicker value: bogus)"
  else
    printf '%-5s %-46s %s\n' "$id" "$desc" "FAIL (unexpected rejection)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: unexpected rejection message")
  fi
}
run_neg_case S10 "negative: --anti-flicker bogus" --anti-flicker bogus
printf 'antiflicker = bogus\n' > "$WORK/af_bad.cfg"
run_neg_case S11 "negative: config antiflicker=bogus" --config "$WORK/af_bad.cfg"

# S12: 视频端到端 --anti-flicker off
TOTAL=$((TOTAL + 1))
VLOG="$WORK/log_S12.txt"
if ! "$ROOT/tools/ffmpeg_vsr.sh" "$SAMPLE" "$WORK/out_S12.mp4" 2 --anti-flicker off > "$VLOG" 2>&1; then
  printf '%-5s %-46s %s\n' "S12" "video end-to-end --anti-flicker off" "PIPELINE FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("S12: pipeline failed"); cp "$VLOG" "$WORK/fail_S12.log"
else
  DETAIL="$(sed 's/\x1b\[[0-9;]*m//g' "$VLOG" | grep -E '\[PASS\] (resolution|frame count)' | head -2 | tr '\n' ' ' | awk '{$1=$1};1')"
  if grep -qF 'antiflicker=off' "$VLOG" && grep -qF 'temporal=0.0' "$VLOG"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "S12" "video end-to-end --anti-flicker off" "${DETAIL:-PASS} (stage line shows off)"
  else
    printf '%-5s %-46s %s\n' "S12" "video end-to-end --anti-flicker off" "FAIL (stage line missing antiflicker=off/temporal=0.0)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("S12: stage line missing antiflicker fields")
  fi
fi

# S13: 主观样例对比（stability_demo.sh：off/on/compare 三样例 + 度量 on < off）
TOTAL=$((TOTAL + 1))
DLOG="$WORK/log_S13.txt"
if "$ROOT/tools/stability_demo.sh" > "$DLOG" 2>&1; then
  METRIC="$(grep -a 'metric :' "$DLOG" | sed 's/\x1b\[[0-9;]*m//g' | head -1)"
  if [ -f "$ROOT/demos/release_demo_stability_compare.mp4" ]; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-46s %s\n' "S13" "subjective samples + flicker metric" "PASS (${METRIC#metric : })"
  else
    printf '%-5s %-46s %s\n' "S13" "subjective samples + flicker metric" "FAIL (compare.mp4 missing)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("S13: compare.mp4 missing")
  fi
else
  printf '%-5s %-46s %s\n' "S13" "subjective samples + flicker metric" "DEMO FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("S13: stability_demo.sh failed"); cp "$DLOG" "$WORK/fail_S13.log"
fi

echo "--------------------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-16: PASS  (%d/%d cases: anti-flicker switch bound to the pipeline, off zeroes temporal unless explicit, subjective samples comparable)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-16: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
