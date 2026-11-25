#!/usr/bin/env bash
# GPU video super-resolution pipeline: ffmpeg -> moonVSR (CUDA) -> ffmpeg
#
# usage:
#   tools/ffmpeg_vsr.sh <input> <output> <scale> [sharpen] [temporal] [options]
#
# options:
#   --audio all|none|<index>[,<index>...]   audio track selection (default: all)
#   --start <sec> --end <sec>               process a time range (half-open [start,end))
#   --start-frame <n> --end-frame <n>       process a frame range (inclusive, 0-based)
#   --skip-verify                            skip the output consistency check
#
# examples:
#   tools/ffmpeg_vsr.sh in.mp4 out_2x.mp4 2 0.6 0.2
#   tools/ffmpeg_vsr.sh in.mkv out_2x.mp4 4 0.6 0.2 --audio 1
#   tools/ffmpeg_vsr.sh in.mkv out_2x.mp4 4 0.6 0.2 --audio 0,2
#   tools/ffmpeg_vsr.sh in.mp4 out_2x.mp4 2 0.6 0.2 --audio none
set -euo pipefail

if [ $# -lt 3 ]; then
  echo "usage: $0 <input> <output> <scale> [sharpen=0.6] [temporal=0.2] [--audio all|none|0,1] [--skip-verify]" >&2
  exit 1
fi

IN="$1"
OUT="$2"
SCALE="$3"
SHARPEN="${4:-0.6}"
TEMPORAL="${5:-0.2}"
AUDIO="all"
START=""
END=""
START_FRAME=""
END_FRAME=""
RANGE_MODE=0

shift_count=5
[ $# -lt 5 ] && shift_count=$#
shift "$shift_count"
while [ $# -gt 0 ]; do
  case "$1" in
    --audio) AUDIO="${2:-all}"; shift 2 ;;
    --start) START="$2"; shift 2 ;;
    --end) END="$2"; shift 2 ;;
    --start-frame) START_FRAME="$2"; shift 2 ;;
    --end-frame) END_FRAME="$2"; shift 2 ;;
    --skip-verify) SKIP_VERIFY=1; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

for _v in "$START" "$END" "$START_FRAME" "$END_FRAME"; do
  if [ -n "$_v" ] && ! [[ "$_v" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    echo "invalid range value: $_v" >&2
    exit 2
  fi
done
if [ -n "$START" ] || [ -n "$END" ] || [ -n "$START_FRAME" ] || [ -n "$END_FRAME" ]; then
  RANGE_MODE=1
fi

case "$AUDIO" in
  all|none) ;;
  *)
    IFS=',' read -r -a _picks <<< "$AUDIO"
    for _pick in "${_picks[@]}"; do
      if ! [[ "$_pick" =~ ^[0-9]+$ ]]; then
        echo "invalid --audio index: $_pick" >&2
        exit 2
      fi
    done
    ;;
esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${MOONVSR_BIN:-$ROOT/_build/native/release/build/cmd/main/main.exe}"
if [ ! -x "$BIN" ]; then
  BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"
fi
if [ ! -x "$BIN" ]; then
  echo "moonVSR binary not found. Run: moon build --target native --release" >&2
  exit 1
fi

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 1; }
command -v ffprobe >/dev/null || { echo "ffprobe is required" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/in" "$WORK/out"

FPS="$(ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$IN")"
[ -n "$FPS" ] || FPS=25/1
SAR="$(ffprobe -v error -select_streams v:0 -show_entries stream=sample_aspect_ratio -of default=nw=1:nk=1 "$IN" 2>/dev/null | head -1)"
case "$SAR" in ""|"N/A"|"0:1") SAR="1/1" ;; esac
SAR="${SAR/://}"

SF=0
EF=0
COUNT=0
if [ "$RANGE_MODE" = "1" ]; then
  FPS_VALUE="$(awk -v r="$FPS" 'BEGIN {
    split(r, p, "/");
    if (p[2] == "" || p[2] + 0 == 0) printf "%.6f", p[1] + 0;
    else printf "%.6f", (p[1] + 0) / (p[2] + 0);
  }')"
  TOTAL="$(ffprobe -v error -select_streams v:0 -count_frames \
    -show_entries stream=nb_read_frames -of default=nw=1:nk=1 "$IN" 2>/dev/null | head -1)"
  [ -n "$TOTAL" ] || { echo "cannot read frame count for range selection" >&2; exit 2; }

  if [ -n "$START_FRAME" ] || [ -n "$END_FRAME" ]; then
    SF="${START_FRAME:-0}"
    EF="${END_FRAME:-$((TOTAL - 1))}"
  else
    SF="$(awk -v s="${START:-0}" -v f="$FPS_VALUE" 'BEGIN { printf "%d", s * f + 0.5 }')"
    if [ -n "$END" ]; then
      EF="$(awk -v e="$END" -v f="$FPS_VALUE" 'BEGIN { printf "%d", e * f - 0.5 }')"
    else
      EF=$((TOTAL - 1))
    fi
  fi
  [ "$SF" -lt 0 ] && SF=0
  [ "$SF" -gt $((TOTAL - 1)) ] && SF=$((TOTAL - 1))
  [ "$EF" -ge "$TOTAL" ] && EF=$((TOTAL - 1))
  [ "$EF" -lt 0 ] && EF=0
  if [ "$EF" -lt "$SF" ]; then
    echo "empty frame range: start=$SF end=$EF" >&2
    exit 2
  fi
  COUNT=$((EF - SF + 1))
  echo "[range] frames ${SF}..${EF} (${COUNT} frames)"
fi

echo "[1/4] decoding $IN (fps=$FPS) ..."
if [ "$RANGE_MODE" = "1" ]; then
  ffmpeg -v error -y -i "$IN" -vf "select='between(n\\,${SF}\\,${EF})'" -vsync 0 \
    -f image2 -c:v ppm "$WORK/in/frame_%06d.ppm"
else
  ffmpeg -v error -y -i "$IN" -vsync 0 -f image2 -c:v ppm "$WORK/in/frame_%06d.ppm"
fi

echo "[2/4] GPU super-resolution x$SCALE (sharpen=$SHARPEN temporal=$TEMPORAL) ..."
"$BIN" upscale --in-dir "$WORK/in" --out-dir "$WORK/out" \
  --scale "$SCALE" --sharpen "$SHARPEN" --temporal "$TEMPORAL"

echo "[3/4] encoding $OUT (audio=$AUDIO) ..."
AUDIO_MAP=()
case "$AUDIO" in
  none) AUDIO_MAP=() ;;
  all) AUDIO_MAP=(-map "1:a?") ;;
  *)
    IFS=',' read -r -a _picks <<< "$AUDIO"
    for _pick in "${_picks[@]}"; do
      AUDIO_MAP+=(-map "1:a:$_pick")
    done
    ;;
esac
AUDIO_IN_ARGS=()
if [ "$RANGE_MODE" = "1" ] && [ "$AUDIO" != "none" ]; then
  A_SS="$(awk -v s="$SF" -v f="$FPS_VALUE" 'BEGIN { printf "%.6f", s / f }')"
  A_DUR="$(awk -v c="$COUNT" -v f="$FPS_VALUE" 'BEGIN { printf "%.6f", c / f }')"
  AUDIO_IN_ARGS=(-ss "$A_SS" -t "$A_DUR")
fi
ffmpeg -v error -y -framerate "$FPS" -i "$WORK/out/frame_%06d.ppm" \
  "${AUDIO_IN_ARGS[@]}" -i "$IN" \
  -map 0:v:0 "${AUDIO_MAP[@]}" -vf "setsar=${SAR}" \
  -c:v libx264 -crf 18 -pix_fmt yuv420p -c:a copy "$OUT"

echo "[4/4] verifying output consistency ..."
if [ "${SKIP_VERIFY:-0}" = "1" ]; then
  echo "skipped (SKIP_VERIFY=1)"
else
  if [ "$RANGE_MODE" = "1" ]; then
    "$ROOT/tools/verify_video.sh" "$IN" "$OUT" "$SCALE" "$AUDIO" "$COUNT" || {
      echo "verification failed: $OUT" >&2
      exit 1
    }
  else
    "$ROOT/tools/verify_video.sh" "$IN" "$OUT" "$SCALE" "$AUDIO" || {
      echo "verification failed: $OUT" >&2
      exit 1
    }
  fi
fi

echo "done: $OUT"