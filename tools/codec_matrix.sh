#!/usr/bin/env bash
# FR-02 验收：H.264 / H.265(HEVC) / VP9 视频流解码 + 元数据读取正确性
#
# 每种编码生成 1 个 10 秒样本（分辨率/帧率刻意不同），断言：
#   codec / width / height / fps / pix_fmt / frames 与生成参数完全一致，
#   全片解码无错误，8bit 样本再走完整超分管线并通过输出校验。
# 另含 1 个 HEVC 10bit 样本，仅验证 pix_fmt 读取与解码（不参与超分）。
#
#   tools/codec_matrix.sh
#   tools/codec_matrix.sh --decode-only
#   tools/codec_matrix.sh --seconds 3
#   tools/codec_matrix.sh --regen        # 忽略缓存，强制重新生成样本
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SAMPLES="$ROOT/fixtures/codecs"
DURATION=10
DECODE_ONLY=0
REGEN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --decode-only) DECODE_ONLY=1; shift ;;
    --seconds) DURATION="$2"; shift 2 ;;
    --regen) REGEN=1; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v ffprobe >/dev/null || { echo "ffprobe is required" >&2; exit 2; }
BIN="$ROOT/_build/native/release/build/cmd/main/main.exe"
[ -x "$BIN" ] || BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"
PROBE="$ROOT/tools/probe_video.sh"

mkdir -p "$SAMPLES"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
strip_color() { sed 's/\x1b\[[0-9;]*m//g'; }

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

gen() {
  local out="$1"; shift
  ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=${GEN_W}x${GEN_H}:rate=${GEN_FPS}" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -frames:v "$GEN_FRAMES" -t "$DURATION" "$@" "$out"
}

probed() { "$PROBE" "$1" | sed -n "s/^$2=//p"; }

CASE_DETAILS=()

assert_eq() {
  local field="$2" actual="$3" expected="$4"
  if [ "$actual" = "$expected" ]; then
    return 0
  fi
  CASE_DETAILS+=("$field 实际=$actual 期望=$expected")
  return 1
}

decode_check() {
  local f="$1" err="$WORK/d.err"
  if ffmpeg -v error -i "$f" -f null - 2>"$err"; then
    [ -s "$err" ] && { echo "warn"; return; }
    echo "ok"
  else
    echo "FAIL"
  fi
}

sample_matches() { # 全参数校验：与期望生成参数完全一致才允许复用缓存
  local f="$1" want_codec="$2"
  [ -s "$f" ] || return 1
  [ "$(probed "$f" codec)" = "$want_codec" ] || return 1
  [ "$(probed "$f" width)" = "$GEN_W" ] || return 1
  [ "$(probed "$f" height)" = "$GEN_H" ] || return 1
  [ "$(probed "$f" fps)" = "$GEN_FPS" ] || return 1
  [ "$(probed "$f" pix_fmt)" = "$GEN_PIX" ] || return 1
  [ "$(probed "$f" frames)" = "$GEN_FRAMES" ] || return 1
  return 0
}

printf '%-6s %-14s %-24s %-24s %-7s %-8s\n' "codec" "file" "expected (WxH fps pix frames)" "probed" "decode" "upscale"
echo "--------------------------------------------------------------------------------------------------"

run_case() {
  local id="$1" ext="$2" expect_codec="$3"
  shift 3
  local sample="$SAMPLES/sample_${id}.${ext}"
  local case_fail=0
  TOTAL=$((TOTAL + 1))
  CASE_DETAILS=()

  local cached=0
  if [ "$REGEN" = "0" ] && sample_matches "$sample" "$expect_codec"; then
    cached=1
    echo "[cache] reuse $sample" >&2
  else
    rm -f "$sample"
    if ! gen "$sample" "$@"; then
      rm -f "$sample"
      printf '%-6s %-14s %s\n' "$id" "$(basename "$sample")" "GEN FAILED"
      FAILED=$((FAILED + 1)); FAIL_LIST+=("$id:generate"); return
    fi
  fi
  local cache_txt=""
  [ "$cached" = "1" ] && cache_txt="(cached)"

  local p_codec p_w p_h p_fps p_pix p_frames p_dur
  p_codec="$(probed "$sample" codec)"
  p_w="$(probed "$sample" width)"
  p_h="$(probed "$sample" height)"
  p_fps="$(probed "$sample" fps)"
  p_pix="$(probed "$sample" pix_fmt)"
  p_frames="$(probed "$sample" frames)"
  p_dur="$(probed "$sample" duration)"

  assert_eq "$id" codec "$p_codec" "$expect_codec" || case_fail=1
  assert_eq "$id" width "$p_w" "$GEN_W" || case_fail=1
  assert_eq "$id" height "$p_h" "$GEN_H" || case_fail=1
  assert_eq "$id" fps "$p_fps" "$GEN_FPS" || case_fail=1
  assert_eq "$id" pix_fmt "$p_pix" "$GEN_PIX" || case_fail=1
  assert_eq "$id" frames "$p_frames" "$GEN_FRAMES" || case_fail=1

  local dec
  dec="$(decode_check "$sample")"
  [ "$dec" = "ok" ] || case_fail=1

  local up_txt="-"
  if [ "$DECODE_ONLY" = "0" ] && [ "$GEN_PIX" = "yuv420p" ]; then
    local out="$WORK/out_$id.mp4" log="$WORK/pipe_$id.log"
    if "$ROOT/tools/ffmpeg_vsr.sh" "$sample" "$out" 2 0.6 0 > "$log" 2>&1; then
      up_txt="PASS"
    else
      up_txt="FAIL"; case_fail=1
      cp "$log" "$WORK/fail_$id.log" 2>/dev/null || true
    fi
  fi

  if [ "$case_fail" -eq 0 ]; then
    PASSED=$((PASSED + 1))
  else
    FAILED=$((FAILED + 1))
    local detail="-"
    [ "${#CASE_DETAILS[@]}" -gt 0 ] && detail="${CASE_DETAILS[*]}"
    FAIL_LIST+=("$id: $detail")
  fi

  printf '%-6s %-14s %-24s %-24s %-7s %-8s %s\n' \
    "$id" "$(basename "$sample")" \
    "${GEN_W}x${GEN_H} ${GEN_FPS} ${GEN_PIX} ${GEN_FRAMES}f" \
    "${p_w}x${p_h} ${p_fps} ${p_pix} ${p_frames}f" \
    "$dec" "$up_txt" "$cache_txt"
}

echo "[gen+check] ${DURATION}s samples -> $SAMPLES"

GEN_W=320 GEN_H=180 GEN_FPS=30/1 GEN_FRAMES=$((DURATION * 30)) GEN_PIX=yuv420p
run_case h264 mp4 h264 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -b:a 96k

GEN_W=480 GEN_H=270 GEN_FPS=25/1 GEN_FRAMES=$((DURATION * 25)) GEN_PIX=yuv420p
run_case hevc mp4 hevc -c:v libx265 -preset medium -x265-params log-level=none \
  -pix_fmt yuv420p -tag:v hvc1 -c:a aac -b:a 96k

GEN_W=640 GEN_H=360 GEN_FPS=24/1 GEN_FRAMES=$((DURATION * 24)) GEN_PIX=yuv420p
run_case vp9 webm vp9 -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 800k \
  -pix_fmt yuv420p -c:a libopus -b:a 64k

# 10bit 只验证「读取 + 解码」：超分输出固定 8bit，pix_fmt 变化属预期
GEN_W=320 GEN_H=180 GEN_FPS=30/1 GEN_FRAMES=$((DURATION * 30)) GEN_PIX=yuv420p10le
run_case hevc10 mkv hevc -c:v libx265 -preset medium -x265-params log-level=none \
  -pix_fmt yuv420p10le -c:a aac -b:a 96k

echo "--------------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-02: PASS  (%d/%d cases: codec/fps/resolution/pix_fmt read correctly, decode ok)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-02: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi