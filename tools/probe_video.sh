#!/usr/bin/env bash
# 规范化读取视频流元数据（FR-02 的读取接口）。
#
#   tools/probe_video.sh <file>           # key=value
#   tools/probe_video.sh <file> --json
#
# 输出字段：codec / width / height / fps / fps_value / pix_fmt /
#           duration / frames / audio
set -uo pipefail

if [ $# -lt 1 ]; then
  echo "usage: $0 <file> [--json]" >&2
  exit 2
fi

FILE="$1"
FORMAT="text"
[ "${2:-}" = "--json" ] && FORMAT="json"

[ -f "$FILE" ] || { echo "file not found: $FILE" >&2; exit 2; }
command -v ffprobe >/dev/null || { echo "ffprobe is required" >&2; exit 2; }

vf() {
  ffprobe -v error -select_streams v:0 -show_entries "$1" -of default=nw=1:nk=1 "$FILE" 2>/dev/null | head -1
}

CODEC="$(vf stream=codec_name)"
WIDTH="$(vf stream=width)"
HEIGHT="$(vf stream=height)"
FPS="$(vf stream=r_frame_rate)"
PIX="$(vf stream=pix_fmt)"
DUR="$(vf stream=duration)"
case "$DUR" in
  ""|"N/A") DUR="$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$FILE" 2>/dev/null | head -1)" ;;
esac
FRAMES="$(ffprobe -v error -select_streams v:0 -count_frames \
  -show_entries stream=nb_read_frames -of default=nw=1:nk=1 "$FILE" 2>/dev/null | head -1)"
[ -n "$FRAMES" ] || FRAMES="$(vf stream=nb_frames)"
AUDIO="$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$FILE" 2>/dev/null | wc -l | tr -d ' ')"

case "$CODEC" in
  ""|"N/A") echo "cannot read video stream metadata: $FILE" >&2; exit 2 ;;
esac

FPS_VALUE="$(awk -v r="$FPS" 'BEGIN {
  split(r, p, "/");
  if (p[2] == "" || p[2] + 0 == 0) printf "%.3f", p[1] + 0;
  else printf "%.3f", (p[1] + 0) / (p[2] + 0);
}')"

if [ "$FORMAT" = "json" ]; then
  cat <<EOF
{
  "file": "$FILE",
  "codec": "$CODEC",
  "width": $WIDTH,
  "height": $HEIGHT,
  "fps": "$FPS",
  "fps_value": $FPS_VALUE,
  "pix_fmt": "$PIX",
  "duration": ${DUR:-0},
  "frames": ${FRAMES:-0},
  "audio_tracks": ${AUDIO:-0}
}
EOF
else
  echo "file=$FILE"
  echo "codec=$CODEC"
  echo "width=$WIDTH"
  echo "height=$HEIGHT"
  echo "fps=$FPS"
  echo "fps_value=$FPS_VALUE"
  echo "pix_fmt=$PIX"
  echo "duration=${DUR:-0}"
  echo "frames=${FRAMES:-0}"
  echo "audio=${AUDIO:-0}"
fi