#!/usr/bin/env bash
# moonVSR 测试案例集：构造正常/异常视频，断言输出一致性校验的行为。
#
#   tools/test_cases.sh                # 视频校验用例（V01-V08）+ 端到端（E01）
#   tools/test_cases.sh --with-unit    # 额外运行 moon test（U01）
#   tools/test_cases.sh --keep         # 保留临时文件便于排查
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WITH_UNIT=0
KEEP=0
for a in "$@"; do
  case "$a" in
    --with-unit) WITH_UNIT=1 ;;
    --keep) KEEP=1 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v ffprobe >/dev/null || { echo "ffprobe is required" >&2; exit 2; }

WORK="$(mktemp -d)"
cleanup() { [ "$KEEP" = "1" ] && echo "kept: $WORK" || rm -rf "$WORK"; }
trap cleanup EXIT

BIN="$ROOT/_build/native/release/build/cmd/main/main.exe"
[ -x "$BIN" ] || BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"
[ -x "$BIN" ] || { echo "binary not found, run: moon build --target native --release" >&2; exit 2; }

VERIFY="$ROOT/tools/verify_video.sh"
PASS=0
FAIL=0
LOG="$WORK/case.log"

strip_color() { sed 's/\x1b\[[0-9;]*m//g'; }

record() {
  local id="$1" name="$2" ok="$3" detail="$4"
  if [ "$ok" = "1" ]; then
    printf '  \033[32m[PASS]\033[0m %-4s %-34s %s\n' "$id" "$name" "$detail"
    PASS=$((PASS + 1))
  else
    printf '  \033[31m[FAIL]\033[0m %-4s %-34s %s\n' "$id" "$name" "$detail"
    FAIL=$((FAIL + 1))
  fi
}

# 断言：退出码 + 日志中必须出现的关键字（关键字为空则只校验退出码）
expect() {
  local id="$1" name="$2" want_rc="$3" pattern="$4" src="$5" out="$6" scale="$7"
  local args=("$src" "$out")
  [ -n "$scale" ] && args+=("$scale")
  "$VERIFY" "${args[@]}" > "$LOG" 2>&1
  local rc=$?
  local text
  text="$(strip_color < "$LOG")"
  if [ "$rc" != "$want_rc" ]; then
    cp "$LOG" "$WORK/fail_$id.log"
    record "$id" "$name" 0 "exit=$rc (expect $want_rc), log: fail_$id.log"
    return
  fi
  if [ -n "$pattern" ] && ! grep -qF -- "$pattern" <<< "$text"; then
    cp "$LOG" "$WORK/fail_$id.log"
    record "$id" "$name" 0 "exit=$rc 但缺少关键字 '$pattern', log: fail_$id.log"
    return
  fi
  local verdict
  verdict="$(grep -E '^(  )?(PASS|FAIL)  \(' <<< "$text" | head -1 | tr -s ' ')"
  record "$id" "$name" 1 "exit=$rc  $verdict"
}

echo "=== moonVSR test cases ==="
echo "[setup] generating fixtures ..."

# 源：1s / 30fps / 320x180 / 带音轨
ffmpeg -v error -y \
  -f lavfi -i "testsrc2=size=320x180:rate=30" \
  -f lavfi -i "sine=frequency=440:sample_rate=48000" \
  -t 1 -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest "$WORK/src.mp4"

# 参考输出：走真实超分管线（跳过其内部校验，由用例逐项检查）
SKIP_VERIFY=1 "$ROOT/tools/ffmpeg_vsr.sh" "$WORK/src.mp4" "$WORK/good.mp4" 2 0.6 0 >/dev/null 2>&1
if [ ! -s "$WORK/good.mp4" ]; then
  echo "failed to build reference output (pipeline error)" >&2
  exit 2
fi

# 异常样本
ffmpeg -v error -y -i "$WORK/good.mp4" -frames:v 29 -c:v libx264 -pix_fmt yuv420p -c:a copy "$WORK/bad_frames.mp4"
ffmpeg -v error -y -i "$WORK/good.mp4" -vf scale=640:362 -c:v libx264 -pix_fmt yuv420p -c:a copy "$WORK/bad_res.mp4"
ffmpeg -v error -y -i "$WORK/good.mp4" -vf scale=320:180 -c:v libx264 -pix_fmt yuv420p -c:a copy "$WORK/bad_small.mp4"
ffmpeg -v error -y -i "$WORK/good.mp4" -r 25 -c:v libx264 -pix_fmt yuv420p -c:a copy "$WORK/bad_fps.mp4"
ffmpeg -v error -y -i "$WORK/good.mp4" -an -c:v copy "$WORK/bad_audio.mp4"
head -c 20000 "$WORK/good.mp4" > "$WORK/bad_trunc.mp4"

echo "[run] video consistency cases"
expect V01 "正常输出（含音轨）"        0 "PASS  ("       "$WORK/src.mp4"  "$WORK/good.mp4"      2
expect V02 "少 1 帧"                   1 "frame count"   "$WORK/src.mp4"  "$WORK/bad_frames.mp4" 2
expect V03 "分辨率偏 2px"              1 "resolution"    "$WORK/src.mp4"  "$WORK/bad_res.mp4"   2
expect V04 "输出未放大（scale 不符）"  1 "resolution"    "$WORK/src.mp4"  "$WORK/bad_small.mp4" 2
expect V05 "帧率被改成 25"             1 "frame rate"    "$WORK/src.mp4"  "$WORK/bad_fps.mp4"   2
expect V06 "音轨丢失"                  1 "audio tracks"  "$WORK/src.mp4"  "$WORK/bad_audio.mp4" 2
expect V07 "文件截断（moov 缺失）"     2 "metadata"      "$WORK/src.mp4"  "$WORK/bad_trunc.mp4" 2
expect V08 "不传 scale 自动推断"       0 "PASS  ("       "$WORK/src.mp4"  "$WORK/good.mp4"      ""

echo "[run] end-to-end pipeline"
"$ROOT/tools/ffmpeg_vsr.sh" "$WORK/src.mp4" "$WORK/e2e.mp4" 2 0.6 0 > "$LOG" 2>&1
rc=$?
text="$(strip_color < "$LOG")"
if [ "$rc" = "0" ] && grep -qF "PASS  (" <<< "$text"; then
  detail="$(grep -oE 'PASS  \([^)]*\)' <<< "$text" | head -1)"
  record E01 "管线端到端（含自动校验）" 1 "exit=0  $detail"
else
  cp "$LOG" "$WORK/fail_E01.log"
  record E01 "管线端到端（含自动校验）" 0 "exit=$rc, log: fail_E01.log"
fi

if [ "$WITH_UNIT" = "1" ]; then
  echo "[run] unit tests (moon test)"
  export PATH="$HOME/.moon/bin:$PATH"
  if command -v moon >/dev/null; then
    ( cd "$ROOT" && moon test --target native ) > "$LOG" 2>&1
    rc=$?
    text="$(grep -E 'Total tests' "$LOG" | tail -1)"
    if [ "$rc" = "0" ]; then
      record U01 "MoonBit 单元测试" 1 "$text"
    else
      cp "$LOG" "$WORK/fail_U01.log"
      record U01 "MoonBit 单元测试" 0 "exit=$rc  $(grep -E 'failed' "$LOG" | tail -1)"
    fi
  else
    record U01 "MoonBit 单元测试" 0 "moon 不在 PATH"
  fi
fi

TOTAL=$((PASS + FAIL))
echo "----------------------------------------"
if [ "$FAIL" -eq 0 ]; then
  printf '\033[32mSUMMARY: %d/%d cases passed\033[0m\n' "$PASS" "$TOTAL"
  exit 0
else
  printf '\033[31mSUMMARY: %d passed, %d failed (total %d)\033[0m\n' "$PASS" "$FAIL" "$TOTAL"
  exit 1
fi