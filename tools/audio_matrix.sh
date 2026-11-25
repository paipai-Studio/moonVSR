#!/usr/bin/env bash
# FR-04 验收：音轨透传 + 多音轨选择 + 音画同步
#
# 生成带 3 条音轨（eng/chi/jpn，不同频率正弦）的 10 秒源，然后：
#   A01 --audio all      透传全部 3 条
#   A02 --audio 1        只保留第 2 条（chi）
#   A03 --audio 0,2      保留 eng + jpn
#   A04 --audio none     移除全部音轨
#   A05 --audio 2,0      反转顺序（jpn 在前）
#
# 每个用例都跑完整超分管线（含视频一致性校验），再用 verify_audio.py 校验：
# 数量、逐轨透传（codec/sample_rate/channels/packets）、语言/标题、音画同步。
#
#   tools/audio_matrix.sh
#   tools/audio_matrix.sh --seconds 3
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SAMPLES="$ROOT/fixtures/audio"
VERIFY_AUDIO="$ROOT/tools/lib/verify_audio.py"
DURATION=10

while [ $# -gt 0 ]; do
  case "$1" in
    --seconds) DURATION="$2"; shift 2 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

mkdir -p "$SAMPLES"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
strip_color() { sed 's/\x1b\[[0-9;]*m//g'; }

SRC="$SAMPLES/sample_3audio.mp4"
FRAMES=$((DURATION * 30))

echo "[gen] ${DURATION}s source with 3 audio tracks -> $SRC"
ffmpeg -v error -y \
  -f lavfi -i "testsrc2=size=320x180:rate=30" \
  -f lavfi -i "sine=frequency=440:sample_rate=48000" \
  -f lavfi -i "sine=frequency=880:sample_rate=48000" \
  -f lavfi -i "sine=frequency=1320:sample_rate=48000" \
  -frames:v "$FRAMES" -t "$DURATION" \
  -map 0:v -map 1:a -map 2:a -map 3:a \
  -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac -b:a 96k \
  -metadata:s:a:0 language=eng -metadata:s:a:0 title="English" \
  -metadata:s:a:1 language=chi -metadata:s:a:1 title="Chinese" \
  -metadata:s:a:2 language=jpn -metadata:s:a:2 title="Japanese" \
  "$SRC"

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-9s %-8s %-14s %-11s %s\n' "case" "selection" "tracks" "langs" "sync" "result"
echo "----------------------------------------------------------------------------"

run_case() {
  local id="$1" sel="$2" expect_tracks="$3" expect_langs="$4"
  local out="$WORK/out_$id.mp4" log="$WORK/pipe_$id.log"
  TOTAL=$((TOTAL + 1))

  if ! "$ROOT/tools/ffmpeg_vsr.sh" "$SRC" "$out" 2 0.6 0 --audio "$sel" > "$log" 2>&1; then
    printf '%-5s %-9s %-8s %-14s %-11s %s\n' "$id" "$sel" "?" "?" "?" "PIPELINE FAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: pipeline (see $log)"); cp "$log" "$WORK/fail_$id.log"; return
  fi

  local tracks
  tracks="$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$out" 2>/dev/null | wc -l | tr -d ' ')"

  local detail rc_auth
  if detail="$(python3 "$VERIFY_AUDIO" "$SRC" "$out" "$sel" 2>&1)"; then
    rc_auth=0
  else
    rc_auth=$?
  fi

  local sync_txt="ok" result_txt="PASS"
  if [ "$rc_auth" -ne 0 ]; then
    sync_txt="-"; result_txt="FAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id($sel): $detail")
  elif [ "$tracks" != "$expect_tracks" ]; then
    sync_txt="-"; result_txt="FAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: tracks=$tracks expected=$expect_tracks")
  else
    PASSED=$((PASSED + 1))
  fi

  local langs="-"
  if [ "$tracks" != "0" ]; then
    langs="$(ffprobe -v error -select_streams a -show_entries stream_tags=language -of csv=p=0 "$out" 2>/dev/null | paste -sd, -)"
  fi

  printf '%-5s %-9s %-8s %-14s %-11s %s\n' "$id" "$sel" "$tracks" "$langs" "$sync_txt" "$result_txt"
  [ -n "$expect_langs" ] && [ "$langs" != "$expect_langs" ] && {
    echo "       warn: langs=$langs expected=$expect_langs"
  }
}

run_case A01 all   3 "eng,chi,jpn"
run_case A02 1     1 "chi"
run_case A03 0,2   2 "eng,jpn"
run_case A04 none  0 "-"
run_case A05 2,0   2 "jpn,eng"

# 负向：越界音轨索引必须被拒绝
echo "----------------------------------------------------------------------------"
TOTAL=$((TOTAL + 1))
if "$ROOT/tools/ffmpeg_vsr.sh" "$SRC" "$WORK/out_bad.mp4" 2 0.6 0 --audio 9 \
    > "$WORK/bad.log" 2>&1; then
  FAILED=$((FAILED + 1))
  FAIL_LIST+=("negative: out-of-range audio index 9 was accepted")
  printf '\033[31m[FAIL]\033[0m A06  out-of-range selection accepted\n'
else
  PASSED=$((PASSED + 1))
  printf '\033[32m[PASS]\033[0m A06  out-of-range selection rejected\n'
fi

if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-04: PASS  (%d/%d cases: passthrough, selection and A/V sync ok)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-04: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi