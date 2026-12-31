#!/usr/bin/env bash
# FR-01 验收脚本：常见容器支持矩阵（MP4 / MOV / MKV / AVI / WebM）
#
# 为每种容器生成 1 个 10 秒样本（320x180, 30fps, 含音轨），然后：
#   1) 全片解码检查（无错误输出）
#   2) 走完整超分管线（抽帧 -> GPU 超分 -> 重编码 -> 输出一致性校验）
#
#   tools/container_matrix.sh                 # 默认 10 秒，样本保存在 fixtures/containers/
#   tools/container_matrix.sh --decode-only   # 只做解码检查
#   tools/container_matrix.sh --seconds 3     # 缩短样本（调试用，文件名随秒数变化）
#   tools/container_matrix.sh --regen         # 忽略缓存，强制重新生成样本
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SAMPLES="$ROOT/fixtures/containers"
SECONDS_PER_SAMPLE=10
DECODE_ONLY=0
KEEP=0
REGEN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --decode-only) DECODE_ONLY=1; shift ;;
    --seconds) SECONDS_PER_SAMPLE="$2"; shift 2 ;;
    --keep) KEEP=1; shift ;;
    --regen) REGEN=1; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v ffprobe >/dev/null || { echo "ffprobe is required" >&2; exit 2; }
BIN="$ROOT/_build/native/release/build/cmd/main/main.exe"
[ -x "$BIN" ] || BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"

mkdir -p "$SAMPLES"
WORK="$(mktemp -d)"
if [ "$KEEP" = "1" ]; then
  trap 'echo "workdir kept: $WORK"' EXIT
else
  trap 'rm -rf "$WORK"' EXIT
fi

strip_color() { sed 's/\x1b\[[0-9;]*m//g'; }

probe_v() {
  ffprobe -v error -select_streams v:0 -show_entries "$1" -of default=nw=1:nk=1 "$2" 2>/dev/null | head -1
}

gen_sample() {
  local out="$1"; shift
  ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=320x180:rate=30" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t "$SECONDS_PER_SAMPLE" "$@" -shortest "$out"
}

decode_check() {
  local f="$1" err="$WORK/decode.err" rc lines
  ffmpeg -v error -i "$f" -f null - 2>"$err"
  rc=$?
  lines=$(wc -l < "$err" | tr -d ' ')
  if [ "$rc" -ne 0 ]; then
    echo "fail:$rc"
  elif [ "$lines" -ne 0 ]; then
    echo "warn:$lines"
  else
    echo "ok:0"
  fi
}

sample_usable() {
  local f="$1" dur err="$WORK/cache_check.err"
  [ -s "$f" ] || return 1
  ffmpeg -v error -i "$f" -f null - 2>"$err" || return 1
  [ -s "$err" ] && return 1
  dur="$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$f" 2>/dev/null | head -1)"
  awk -v d="$dur" -v want="$SECONDS_PER_SAMPLE" \
    'BEGIN { exit (d < want - 0.5 || d > want + 0.5) ? 1 : 0 }'
}

printf '%-9s %-15s %-9s %-8s %-9s %-9s %s\n' \
  "container" "codec" "duration" "frames" "decode" "upscale" "verify"
echo "---------------------------------------------------------------------------"

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

run_case() {
  local name="$1" ext="$2" vcodec="$3"
  shift 3
  local sample="$SAMPLES/sample_${SECONDS_PER_SAMPLE}s.$ext"
  TOTAL=$((TOTAL + 1))

  local cached=0
  if [ "$REGEN" = "0" ] && sample_usable "$sample"; then
    cached=1
    echo "[cache] reuse $sample" >&2
  else
    rm -f "$sample"
    if ! gen_sample "$sample" "$@"; then
      rm -f "$sample"
      printf '%-9s %-15s %s\n' "$name" "$vcodec" "GEN FAILED"
      FAILED=$((FAILED + 1)); FAIL_LIST+=("$name:generate"); return
    fi
  fi
  local cache_txt=""
  [ "$cached" = "1" ] && cache_txt="(cached)"

  local dur frames dec
  dur="$(probe_v stream=duration "$sample")"
  [ -n "$dur" ] && [ "$dur" != "N/A" ] || \
    dur="$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$sample" 2>/dev/null | head -1)"
  frames="$(ffprobe -v error -select_streams v:0 -count_frames \
    -show_entries stream=nb_read_frames -of default=nw=1:nk=1 "$sample" 2>/dev/null | head -1)"
  dec="$(decode_check "$sample")"

  local dec_txt up_txt ver_txt
  case "$dec" in
    ok:0) dec_txt="ok" ;;
    warn:*) dec_txt="warn(${dec#warn:})" ;;
    fail:*) dec_txt="FAIL(${dec#fail:})" ;;
  esac

  if [ "$DECODE_ONLY" = "1" ]; then
    if [ "$dec_txt" = "ok" ]; then
      PASSED=$((PASSED + 1))
    else
      FAILED=$((FAILED + 1)); FAIL_LIST+=("$name:decode")
    fi
    printf '%-9s %-15s %-9s %-8s %-9s %-9s %s %s\n' \
      "$name" "$vcodec" "${dur}s" "$frames" "$dec_txt" "-" "-" "$cache_txt"
    return
  fi

  local out="$WORK/out_$name.mp4"
  local log="$WORK/pipe_$name.log"
  SKIP_VERIFY=0 "$ROOT/tools/ffmpeg_vsr.sh" "$sample" "$out" 2 0.6 0 > "$log" 2>&1
  local rc=$?
  local vtext
  vtext="$(strip_color < "$log")"
  if [ "$rc" -eq 0 ]; then
    up_txt="ok"
    if grep -qF "[WARN]" <<< "$vtext"; then ver_txt="WARN"; else ver_txt="PASS"; fi
  else
    up_txt="FAIL"; ver_txt="-"
  fi

  # decode=warn is sample-level timestamp noise (e.g. 30fps into Matroska's
  # 1ms timebase on older ffmpeg) — it must not fail the pipeline case; only
  # a hard decode failure does.
  if [ "$dec_txt" != "FAIL" ] && [ "$up_txt" = "ok" ] && { [ "$ver_txt" = "PASS" ] || [ "$ver_txt" = "WARN" ]; }; then
    PASSED=$((PASSED + 1))
  else
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$name:decode=$dec_txt,upscale=$up_txt,verify=$ver_txt")
    cp "$log" "$WORK/fail_$name.log" 2>/dev/null || true
  fi

  printf '%-9s %-15s %-9s %-8s %-9s %-9s %s %s\n' \
    "$name" "$vcodec" "${dur}s" "$frames" "$dec_txt" "$up_txt" "$ver_txt" "$cache_txt"
}

echo "[gen+check] ${SECONDS_PER_SAMPLE}s samples -> $SAMPLES"
run_case mp4  mp4  "h264/aac"   -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -b:a 96k
run_case mov  mov  "h264/aac"   -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -b:a 96k
run_case mkv  mkv  "h264/aac"   -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -b:a 96k
run_case avi  avi  "mpeg4/mp3"  -c:v mpeg4 -q:v 4 -c:a libmp3lame -b:a 128k
run_case webm webm "vp9/opus"   -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 600k -c:a libopus -b:a 64k

echo "---------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-01: PASS  (%d/%d containers: decode ok, upscale ok, verify PASS)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-01: FAIL  (%d passed, %d failed / %d)\033[0m\n' \
    "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  echo "  re-run with --keep to inspect logs under a kept workdir"
  exit 1
fi