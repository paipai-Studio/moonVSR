#!/usr/bin/env bash
# GPU video super-resolution pipeline: ffmpeg -> moonVSR (CUDA) -> ffmpeg
#
# usage:
#   tools/ffmpeg_vsr.sh <input> <output> <scale> [sharpen] [temporal] [options]
#
# options:
#   --audio all|none|<index>[,<index>...]   audio track selection (default: all)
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

shift_count=5
[ $# -lt 5 ] && shift_count=$#
shift "$shift_count"
while [ $# -gt 0 ]; do
  case "$1" in
    --audio) AUDIO="${2:-all}"; shift 2 ;;
    --skip-verify) SKIP_VERIFY=1; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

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

echo "[1/4] decoding $IN (fps=$FPS) ..."
ffmpeg -v error -i "$IN" -vsync 0 -f image2 -c:v ppm "$WORK/in/frame_%06d.ppm"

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
ffmpeg -v error -y -framerate "$FPS" -i "$WORK/out/frame_%06d.ppm" -i "$IN" \
  -map 0:v:0 "${AUDIO_MAP[@]}" -vf "setsar=${SAR}" \
  -c:v libx264 -crf 18 -pix_fmt yuv420p -c:a copy "$OUT"

echo "[4/4] verifying output consistency ..."
if [ "${SKIP_VERIFY:-0}" = "1" ]; then
  echo "skipped (SKIP_VERIFY=1)"
else
  "$ROOT/tools/verify_video.sh" "$IN" "$OUT" "$SCALE" "$AUDIO" || {
    echo "verification failed: $OUT" >&2
    exit 1
  }
fi

echo "done: $OUT"