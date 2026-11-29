#!/usr/bin/env bash
# FR-15 验收：画质档位（速度优先/均衡/画质优先），每档有明确参数模板与说明
#
# 档位模板（--quality，显式 flag / config 条目覆盖 preset 值）：
#   speed    : model=fast    sharpen=0.0 temporal=0.0  window=1 — 纯重采样，最快
#   balanced : model=default sharpen=0.6 temporal=0.2  window=3 — 默认，通用
#   quality  : model=default sharpen=0.8 temporal=0.35 window=5 — 存档级
#
#   Q01 usage 提示 --quality 选项与三档参数模板行
#   Q02 quality 子命令打印三档参数模板与档位说明
#   Q03 speed 档 == 显式等效参数（model=fast sharpen=0 temporal=0 window=1，逐像素一致）
#   Q04 balanced 档 == 显式等效参数（sharpen=0.6 temporal=0.2 window=3，逐像素一致）
#   Q05 quality 档 == 显式等效参数（sharpen=0.8 temporal=0.35 window=5，逐像素一致）
#   Q06 显式 flag 覆盖档位值：--quality speed + 显式参数 == 显式参数输出（档位名仍记录）
#   Q07 config "quality = quality" 键 == --quality quality（逐像素一致）
#   Q08 CLI --quality 覆盖 config 档位（config=speed + CLI=quality == quality 档输出）
#   Q09 档位间输出确实不同（speed vs quality 有像素差）
#   Q10 负向 --quality bogus 必须被明确拒绝
#   Q11 负向 config quality=bogus 必须被明确拒绝
#   Q12 config-out 保存 quality 键且往返复现（逐像素一致）
#   Q13 视频端到端 --quality speed（preset 展开进 [2/4] 行 + verify_video 断言）
#
#   tools/quality_matrix.sh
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
FIXTURES="$ROOT/fixtures/quality"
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

# Q01: usage 提示 --quality 与三档模板行
TOTAL=$((TOTAL + 1))
"$BIN" > "$WORK/log_Q01.txt" 2>&1
Q01_OK=1
Q01_MISS=""
for line in 'quality presets (FR-15)' \
  'speed    : model=fast    sharpen=0.0 temporal=0.0  window=1' \
  'balanced : model=default sharpen=0.6 temporal=0.2  window=3' \
  'quality  : model=default sharpen=0.8 temporal=0.35 window=5'; do
  if ! grep -qF -- "$line" "$WORK/log_Q01.txt"; then
    Q01_OK=0; Q01_MISS="missing: $line"; break
  fi
done
if [ "$Q01_OK" = "1" ]; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-44s %s\n' "Q01" "usage lists --quality presets" "PASS (3 preset template lines in usage)"
else
  printf '%-5s %-44s %s\n' "Q01" "usage lists --quality presets" "FAIL ${Q01_MISS}"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("Q01: usage preset lines missing")
fi

# Q02: quality 子命令打印模板与说明
TOTAL=$((TOTAL + 1))
"$BIN" quality > "$WORK/log_Q02.txt" 2>&1
Q02_OK=1
Q02_MISS=""
for line in 'speed    : model=fast    sharpen=0.0 temporal=0.0  window=1' \
  'balanced : model=default sharpen=0.6 temporal=0.2  window=3' \
  'quality  : model=default sharpen=0.8 temporal=0.35 window=5' \
  'pure Lanczos3 resample' 'archival-grade' 'override any preset value'; do
  if ! grep -qF -- "$line" "$WORK/log_Q02.txt"; then
    Q02_OK=0; Q02_MISS="missing: $line"; break
  fi
done
if [ "$Q02_OK" = "1" ]; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-44s %s\n' "Q02" "quality cmd prints templates + rationale" "PASS (templates + per-preset rationale)"
else
  printf '%-5s %-44s %s\n' "Q02" "quality cmd prints templates + rationale" "FAIL ${Q02_MISS}"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("Q02: quality cmd output incomplete")
fi

# Q03: speed 档 == 显式等效参数
run_case Q03a "prep: --quality speed" "$WORK/out_speed" --quality speed --quiet || true
run_case Q03b "prep: explicit speed equiv" "$WORK/out_sp_expl" --model fast --sharpen 0 --temporal 0 --window 1 --quiet || true
cmp_case Q03 "speed == explicit equiv" "$WORK/out_speed" "$WORK/out_sp_expl"

# Q04: balanced 档 == 显式等效参数
run_case Q04a "prep: --quality balanced" "$WORK/out_bal" --quality balanced --quiet || true
run_case Q04b "prep: explicit balanced equiv" "$WORK/out_bal_expl" --model default --sharpen 0.6 --temporal 0.2 --window 3 --quiet || true
cmp_case Q04 "balanced == explicit equiv" "$WORK/out_bal" "$WORK/out_bal_expl"

# Q05: quality 档 == 显式等效参数（同时保存 config-out 供 Q12 复现）
run_case Q05a "prep: --quality quality + cfg-out" "$WORK/out_qual" --quality quality --config-out "$WORK/eff_q.cfg" --quiet || true
run_case Q05b "prep: explicit quality equiv" "$WORK/out_q_expl" --model default --sharpen 0.8 --temporal 0.35 --window 5 --quiet || true
cmp_case Q05 "quality == explicit equiv" "$WORK/out_qual" "$WORK/out_q_expl"

# Q06: 显式 flag 覆盖档位值（speed 名字仍在，参数被显式值覆盖）
run_case Q06a "prep: speed + explicit overrides" "$WORK/out_cover" \
  --quality speed --model default --sharpen 0.6 --temporal 0.2 --window 3 --quiet || true
cmp_case Q06 "explicit flags override speed preset" "$WORK/out_cover" "$WORK/out_bal_expl"
TOTAL=$((TOTAL + 1))
if grep -q 'quality=speed' "$WORK/log_Q06a.txt"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-44s %s\n' "Q06b" "summary keeps quality=speed tag" "PASS (config : quality=speed recorded)"
else
  printf '%-5s %-44s %s\n' "Q06b" "summary keeps quality=speed tag" "FAIL (summary missing quality=speed)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("Q06b: summary missing quality=speed")
fi

# Q07: config quality 键 == --quality 档位
printf 'quality = quality\n' > "$WORK/q_quality.cfg"
run_case Q07a "prep: config quality = quality" "$WORK/out_cfgq" --config "$WORK/q_quality.cfg" --quiet || true
cmp_case Q07 "config quality key == --quality" "$WORK/out_cfgq" "$WORK/out_q_expl"

# Q08: CLI --quality 覆盖 config 档位
printf 'quality = speed\n' > "$WORK/q_speed.cfg"
run_case Q08a "prep: config=speed + CLI quality" "$WORK/out_over" --config "$WORK/q_speed.cfg" --quality quality --quiet || true
cmp_case Q08 "CLI --quality overrides config" "$WORK/out_over" "$WORK/out_q_expl"
TOTAL=$((TOTAL + 1))
if grep -q 'quality=quality' "$WORK/log_Q08a.txt"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-44s %s\n' "Q08b" "summary shows effective quality=quality" "PASS (CLI wins over config)"
else
  printf '%-5s %-44s %s\n' "Q08b" "summary shows effective quality=quality" "FAIL (summary missing quality=quality)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("Q08b: CLI --quality did not override config")
fi

# Q09: 档位间输出确实不同（speed vs quality）
cmp_case Q09 "speed != quality (preset is effective)" "$WORK/out_speed" "$WORK/out_qual" --expect-diff

# Q10/Q11: 负向拒绝
run_neg_case() { # id desc args...
  local id="$1" desc="$2"
  shift 2
  local log="$WORK/log_neg_$id.txt"
  TOTAL=$((TOTAL + 1))
  if "$BIN" upscale --in "$IN/frame_000000.ppm" --out "$WORK/neg_$id.ppm" "$@" \
      > "$log" 2>&1; then
    printf '%-5s %-44s %s\n' "$id" "$desc" "FAIL (accepted)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: accepted")
  elif grep -qF 'unknown quality preset: bogus (available: speed, balanced, quality)' "$log"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-44s %s\n' "$id" "$desc" "PASS (rejected: unknown quality preset: bogus)"
  else
    printf '%-5s %-44s %s\n' "$id" "$desc" "FAIL (unexpected rejection)"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: unexpected rejection message")
  fi
}
run_neg_case Q10 "negative: --quality bogus" --quality bogus
printf 'quality = bogus\n' > "$WORK/q_bad.cfg"
run_neg_case Q11 "negative: config quality=bogus" --config "$WORK/q_bad.cfg"

# Q12: config-out 保存 quality 键且往返复现
TOTAL=$((TOTAL + 1))
if grep -qF 'quality = quality' "$WORK/eff_q.cfg"; then
  run_case Q12a "prep: rerun with saved cfg" "$WORK/out_round" --config "$WORK/eff_q.cfg" --quiet || true
  if detail="$(python3 "$VERIFY_WINDOW" "$WORK/out_round" "$WORK/out_q_expl" 2>&1)"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-44s %s\n' "Q12" "config-out round-trips quality key" "PASS (quality = quality saved, rerun identical)"
  else
    printf '%-5s %-44s %s\n' "Q12" "config-out round-trips quality key" "FAIL $detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("Q12: config-out rerun diverged")
  fi
else
  printf '%-5s %-44s %s\n' "Q12" "config-out round-trips quality key" "FAIL (config-out missing quality key)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("Q12: config-out missing quality key")
fi

# Q13: 视频端到端 --quality speed（不传位置 sharpen/temporal，让 preset 生效）
TOTAL=$((TOTAL + 1))
VLOG="$WORK/log_Q13.txt"
if ! "$ROOT/tools/ffmpeg_vsr.sh" "$SAMPLE" "$WORK/out_Q13.mp4" 2 --quality speed > "$VLOG" 2>&1; then
  printf '%-5s %-44s %s\n' "Q13" "video end-to-end --quality speed" "PIPELINE FAIL"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("Q13: pipeline failed"); cp "$VLOG" "$WORK/fail_Q13.log"
else
  DETAIL="$(sed 's/\x1b\[[0-9;]*m//g' "$VLOG" | grep -E '\[PASS\] (resolution|frame count)' | head -2 | tr '\n' ' ' | awk '{$1=$1};1')"
  Q13_OK=1
  Q13_MISS=""
  for field in 'quality=speed' 'sharpen=0.0' 'temporal=0.0' 'window=1' 'model=fast'; do
    if ! grep -qF -- "$field" "$VLOG"; then
      Q13_OK=0; Q13_MISS="missing: $field"; break
    fi
  done
  if [ "$Q13_OK" = "1" ]; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-44s %s\n' "Q13" "video end-to-end --quality speed" "${DETAIL:-PASS} (preset expanded)"
  else
    printf '%-5s %-44s %s\n' "Q13" "video end-to-end --quality speed" "FAIL ${Q13_MISS}"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("Q13: preset not expanded into stage log")
  fi
fi

echo "------------------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-15: PASS  (%d/%d cases: speed/balanced/quality presets bound to the pipeline, documented templates, explicit flags and config entries override)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-15: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
