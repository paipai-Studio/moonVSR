#!/usr/bin/env bash
# GPU video super-resolution pipeline: ffmpeg -> moonVSR (WebGPU) -> ffmpeg
#
# usage:
#   tools/ffmpeg_vsr.sh <input.mp4> <output.mp4> <scale> [sharpen] [temporal]
#
# example:
#   tools/ffmpeg_vsr.sh demo_360p.mp4 demo_720p.mp4 2 0.6 0.2
#
# Set SKIP_VERIFY=1 to skip the output consistency check.
set -euo pipefail

if [ $# -lt 3 ]; then
  echo "usage: $0 <input> <output> <scale> [sharpen=0.6] [temporal=0.2]" >&2
  exit 1
fi

IN="$1"
OUT="$2"
SCALE="$3"
SHARPEN="${4:-0.6}"
TEMPORAL="${5:-0.2}"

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

echo "[3/4] encoding $OUT ..."
if ffprobe -v error -select_streams a:0 -show_entries stream=index -of csv=p=0 "$IN" | grep -q .; then
  ffmpeg -v error -y -framerate "$FPS" -i "$WORK/out/frame_%06d.ppm" -i "$IN" \
    -map 0:v:0 -map 1:a:0? -vf "setsar=${SAR}" -c:v libx264 -crf 18 -pix_fmt yuv420p \
    -c:a copy "$OUT"
else
  ffmpeg -v error -y -framerate "$FPS" -i "$WORK/out/frame_%06d.ppm" \
    -vf "setsar=${SAR}" -c:v libx264 -crf 18 -pix_fmt yuv420p "$OUT"
fi

echo "[4/4] verifying output consistency ..."
if [ "${SKIP_VERIFY:-0}" = "1" ]; then
  echo "skipped (SKIP_VERIFY=1)"
else
  "$ROOT/tools/verify_video.sh" "$IN" "$OUT" "$SCALE" || {
    echo "verification failed: $OUT" >&2
    exit 1
  }
fi

echo "done: $OUT"