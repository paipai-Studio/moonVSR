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
#   --window 1|3|5|7                        temporal window size (FR-11, default 3;
#                                           sequence heads shrink the window when history is short)
#   --model default|fast                    operator preset (FR-12; fast = pure Lanczos3)
#   --quality speed|balanced|quality        quality preset template (FR-15; explicit flags win)
#   --anti-flicker on|off                   temporal stability switch (FR-16, default on;
#                                           off = hard temporal=0 unless --temporal explicit)
#   --tile 0|<32..2048>                     tile edge in output pixels (FR-12, 0 = off)
#   --roi x,y,w,h                           region of interest in source pixels (FR-14);
#                                           ROI is super-resolved, rest keeps un-enhanced content
#   --config <file>                         load key = value pipeline config
#   --resume                                continue an interrupted run (FR-17):
#                                           intact output frames are skipped
#   --skip-verify                            skip the output consistency check
#
# HDR (FR-06): HDR10 / HLG inputs are detected and reported explicitly; metadata
# (color tags + mastering display + light level) is preserved via a libx265
# 10-bit re-encode. If libx265 is unavailable the pipeline refuses instead of
# silently downgrading. Dolby Vision / HDR10+ dynamic metadata cannot be
# preserved by re-encode and are reported as such.
#
# examples:
#   tools/ffmpeg_vsr.sh in.mp4 out_2x.mp4 2 0.6 0.2
#   tools/ffmpeg_vsr.sh in.mp4 out_2x.mp4 2 --quality quality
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
# positional [sharpen] [temporal] are optional; values starting with "--" are
# options and must not be swallowed (e.g. "in out 2 --quality speed").
SHARPEN="0.6"
TEMPORAL="0.2"
HAVE_SHARPEN=0
HAVE_TEMPORAL=0
POS_COUNT=3
if [ $# -ge 4 ] && [ "${4:0:2}" != "--" ]; then
  SHARPEN="$4"; HAVE_SHARPEN=1; POS_COUNT=4
  if [ $# -ge 5 ] && [ "${5:0:2}" != "--" ]; then
    TEMPORAL="$5"; HAVE_TEMPORAL=1; POS_COUNT=5
  fi
fi
WINDOW="3"
HAVE_WINDOW=0
MODEL="default"
HAVE_MODEL=0
QUALITY="balanced"
ANTIFLICKER="on"
TILE="0"
ROI=""
CONFIG=""
RESUME=0
AUDIO="all"
START=""
END=""
START_FRAME=""
END_FRAME=""
RANGE_MODE=0

shift "$POS_COUNT"
while [ $# -gt 0 ]; do
  case "$1" in
    --audio) AUDIO="${2:-all}"; shift 2 ;;
    --start) START="$2"; shift 2 ;;
    --end) END="$2"; shift 2 ;;
    --start-frame) START_FRAME="$2"; shift 2 ;;
    --end-frame) END_FRAME="$2"; shift 2 ;;
    --window) WINDOW="$2"; HAVE_WINDOW=1; shift 2 ;;
    --model) MODEL="$2"; HAVE_MODEL=1; shift 2 ;;
    --quality) QUALITY="$2"; shift 2 ;;
    --anti-flicker) ANTIFLICKER="$2"; shift 2 ;;
    --tile) TILE="$2"; shift 2 ;;
    --roi) ROI="$2"; shift 2 ;;
    --config) CONFIG="$2"; shift 2 ;;
    --resume) RESUME=1; shift ;;
    --skip-verify) SKIP_VERIFY=1; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

# FR-15 quality preset templates. Explicit positional/option values override the
# preset entry; the rest comes from the preset (main.exe applies the same
# precedence, see cmd/main/main.mbt quality_preset).
case "$QUALITY" in
  speed)    P_MODEL=fast;    P_SHARPEN=0.0; P_TEMPORAL=0.0;  P_WINDOW=1 ;;
  balanced) P_MODEL=default; P_SHARPEN=0.6; P_TEMPORAL=0.2;  P_WINDOW=3 ;;
  quality)  P_MODEL=default; P_SHARPEN=0.8; P_TEMPORAL=0.35; P_WINDOW=5 ;;
  *) echo "unknown --quality preset: $QUALITY (available: speed, balanced, quality)" >&2; exit 2 ;;
esac

case "$ANTIFLICKER" in
  on|off) ;;
  *) echo "unknown --anti-flicker value: $ANTIFLICKER (available: on, off)" >&2; exit 2 ;;
esac

EFF_MODEL="$P_MODEL"
if [ "$HAVE_MODEL" = 1 ]; then EFF_MODEL="$MODEL"; fi
EFF_SHARPEN="$P_SHARPEN"
if [ "$HAVE_SHARPEN" = 1 ]; then EFF_SHARPEN="$SHARPEN"; fi
EFF_TEMPORAL="$P_TEMPORAL"
if [ "$HAVE_TEMPORAL" = 1 ]; then EFF_TEMPORAL="$TEMPORAL"; fi
# FR-16: off is a hard temporal switch (main.exe zeroes it the same way)
if [ "$ANTIFLICKER" = "off" ] && [ "$HAVE_TEMPORAL" = 0 ]; then EFF_TEMPORAL="0.0"; fi
EFF_WINDOW="$P_WINDOW"
if [ "$HAVE_WINDOW" = 1 ]; then EFF_WINDOW="$WINDOW"; fi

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
# FR-17: the super-resolution frame cache is bound to the output file and
# survives the run so --resume can skip already-rendered frames. Without
# --resume the cache starts empty and is cleaned up on exit. --resume assumes
# the same input (the cache is per-output-file, not per-input).
FRAME_CACHE="${OUT}.frames_cache"
mkdir -p "$FRAME_CACHE/in" "$FRAME_CACHE/out"
if [ "$RESUME" != 1 ]; then
  rm -rf "$FRAME_CACHE/out"
  mkdir -p "$FRAME_CACHE/out"
fi
trap 'rm -rf "$WORK"; if [ "$RESUME" != 1 ]; then rm -rf "$FRAME_CACHE"; fi' EXIT

FPS="$(ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$IN")"
[ -n "$FPS" ] || FPS=25/1
SAR="$(ffprobe -v error -select_streams v:0 -show_entries stream=sample_aspect_ratio -of default=nw=1:nk=1 "$IN" 2>/dev/null | head -1)"
case "$SAR" in ""|"N/A"|"0:1") SAR="1/1" ;; esac
SAR="${SAR/://}"

# --- HDR 元数据识别（FR-06）：HDR10 / HLG / Dolby Vision，明确提示，不静默降级 ---
TRC="$(ffprobe -v error -select_streams v:0 -show_entries stream=color_transfer -of default=nw=1:nk=1 "$IN" 2>/dev/null | head -1)"
PRIM="$(ffprobe -v error -select_streams v:0 -show_entries stream=color_primaries -of default=nw=1:nk=1 "$IN" 2>/dev/null | head -1)"
CSPACE="$(ffprobe -v error -select_streams v:0 -show_entries stream=color_space -of default=nw=1:nk=1 "$IN" 2>/dev/null | head -1)"
VTAG="$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_tag_string -of default=nw=1:nk=1 "$IN" 2>/dev/null | head -1)"
# 首帧 side data：mastering display / light level / HDR10+ / DOVI（扫描前 5 帧）
SRC_SD="$(ffprobe -v error -select_streams v:0 -read_intervals '%+#5' -show_entries frame_side_data_list -of flat "$IN" 2>/dev/null)"
HAS_MD=0
HAS_CLL=0
HAS_HDR10P=0
IS_DV=0
[[ "$SRC_SD" == *'Mastering display metadata'* ]] && HAS_MD=1
[[ "$SRC_SD" == *'Content light level'* ]] && HAS_CLL=1
[[ "$SRC_SD" == *'HDR10+'* ]] && HAS_HDR10P=1
[[ "$SRC_SD" == *'DOVI'* ]] && IS_DV=1
case "$VTAG" in dvh1|dvhe|dva1|dvav) IS_DV=1 ;; esac
HDR_MODE="sdr"
case "$TRC" in
  smpte2084) HDR_MODE="hdr10" ;;
  arib-std-b67) HDR_MODE="hlg" ;;
esac
case "$HDR_MODE" in
  hdr10)
    echo "[hdr] input: HDR10 (transfer=smpte2084 primaries=${PRIM:-bt2020} mastering-display=$([ "$HAS_MD" = 1 ] && echo yes || echo no) light-level=$([ "$HAS_CLL" = 1 ] && echo yes || echo no))"
    ;;
  hlg)
    echo "[hdr] input: HLG (transfer=arib-std-b67 primaries=${PRIM:-bt2020} light-level=$([ "$HAS_CLL" = 1 ] && echo yes || echo no))"
    ;;
  *)
    if [ "$HAS_MD" = "1" ] || [ "$HAS_CLL" = "1" ]; then
      echo "[hdr] WARNING: mastering-display/light-level side data present but transfer='${TRC:-unset}' — 不能按 HDR10/HLG 保留处理，按 SDR 管线执行" >&2
    fi
    echo "[hdr] input: SDR (transfer=${TRC:-unset} primaries=${PRIM:-unset})"
    ;;
esac
if [ "$IS_DV" = "1" ]; then
  echo "[hdr] WARNING: Dolby Vision detected (tag=${VTAG:-?}) — DV RPU 动态元数据无法在重编码中保留，仅保留基础层与色彩标签" >&2
fi
if [ "$HAS_HDR10P" = "1" ]; then
  echo "[hdr] WARNING: HDR10+ dynamic metadata detected — NOT preserved（仅保留 HDR10 静态元数据）" >&2
fi
V_CODEC_ARGS=()
if [ "$HDR_MODE" != "sdr" ]; then
  HAS_X265=0
  ENC_LIST="$(ffmpeg -hide_banner -encoders 2>/dev/null || true)"
  [[ "$ENC_LIST" == *libx265* ]] && HAS_X265=1
  [ "${VSR_FORCE_NO_X265:-0}" = "1" ] && HAS_X265=0
  if [ "$HAS_X265" != "1" ]; then
    echo "[hdr] ERROR: ${HDR_MODE} input but libx265 is unavailable — cannot preserve HDR metadata, refusing silent downgrade (install ffmpeg with libx265)" >&2
    exit 2
  fi
  echo "[hdr] preserve: re-encode with libx265 10-bit; color tags + mastering display + light level carried over"
  echo "[hdr] note: internal upscale is 8-bit; 10-bit source round-trips 10->8->10 bit (curve & tags preserved, pixel precision limited)"
  TRC="${TRC:-$([ "$HDR_MODE" = hdr10 ] && echo smpte2084 || echo arib-std-b67)}"
  PRIM="${PRIM:-bt2020}"
  CSPACE="${CSPACE:-bt2020nc}"
  MD_ARGS=""
  CLL_ARGS=""
  sd_num() {
    echo "$SRC_SD" | awk -v f="$1" -v t="$2" '
      $0 ~ f "=" {
        v = $0; sub("^.*" f "=\"", "", v); sub("\".*$", "", v)
        split(v, r, "/")
        if (r[2] + 0 != 0) printf "%d", r[1] * t / r[2] + 0.5
        exit
      }
    '
  }
  if [ "$HAS_MD" = "1" ]; then
    MD_ARGS="master-display=G($(sd_num green_x 50000),$(sd_num green_y 50000))B($(sd_num blue_x 50000),$(sd_num blue_y 50000))R($(sd_num red_x 50000),$(sd_num red_y 50000))WP($(sd_num white_point_x 50000),$(sd_num white_point_y 50000))L($(sd_num max_luminance 10000),$(sd_num min_luminance 10000))"
    echo "[hdr] mastering display: $MD_ARGS"
  fi
  if [ "$HAS_CLL" = "1" ]; then
    MC="$(echo "$SRC_SD" | awk '/max_content=/ { v = $0; sub(/^.*max_content=/, "", v); gsub(/"/, "", v); print v; exit }')"
    MA="$(echo "$SRC_SD" | awk '/max_average=/ { v = $0; sub(/^.*max_average=/, "", v); gsub(/"/, "", v); print v; exit }')"
    if [ -n "$MC" ] && [ -n "$MA" ]; then
      CLL_ARGS="max-cll=${MC},${MA}"
      echo "[hdr] light level: $CLL_ARGS"
    fi
  fi
  X265_EXTRA="repeat-headers=1"
  [ -n "$MD_ARGS" ] && X265_EXTRA="$MD_ARGS:$X265_EXTRA"
  [ -n "$CLL_ARGS" ] && X265_EXTRA="$CLL_ARGS:$X265_EXTRA"
  V_CODEC_ARGS=(-c:v libx265 -crf 18 -pix_fmt yuv420p10le -color_primaries "$PRIM" -color_trc "$TRC" -colorspace "$CSPACE" -x265-params "$X265_EXTRA")
fi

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
  ffmpeg -v error -y -i "$IN" -vf "select='between(n\\,${SF}\\,${EF})'" -pix_fmt rgb24 -vsync 0 \
    -f image2 -c:v ppm "$FRAME_CACHE/in/frame_%06d.ppm"
else
  ffmpeg -v error -y -i "$IN" -pix_fmt rgb24 -vsync 0 -f image2 -c:v ppm "$FRAME_CACHE/in/frame_%06d.ppm"
fi

echo "[2/4] GPU super-resolution x$SCALE (quality=$QUALITY antiflicker=$ANTIFLICKER sharpen=$EFF_SHARPEN temporal=$EFF_TEMPORAL window=$EFF_WINDOW model=$EFF_MODEL tile=$TILE${ROI:+ roi=$ROI}) ..."
GPU_ARGS=(--scale "$SCALE" --sharpen "$EFF_SHARPEN" --temporal "$EFF_TEMPORAL" --anti-flicker "$ANTIFLICKER" --window "$EFF_WINDOW" --model "$EFF_MODEL" --quality "$QUALITY" --tile "$TILE")
if [ -n "$ROI" ]; then
  GPU_ARGS+=(--roi "$ROI")
fi
if [ -n "$CONFIG" ]; then
  GPU_ARGS+=(--config "$CONFIG")
fi
if [ "$RESUME" = 1 ]; then
  GPU_ARGS+=(--resume)
fi
"$BIN" upscale --in-dir "$FRAME_CACHE/in" --out-dir "$FRAME_CACHE/out" "${GPU_ARGS[@]}"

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
if [ "$HDR_MODE" != "sdr" ]; then
  ffmpeg -v error -y -framerate "$FPS" -i "$FRAME_CACHE/out/frame_%06d.ppm" \
    "${AUDIO_IN_ARGS[@]}" -i "$IN" \
    -map 0:v:0 "${AUDIO_MAP[@]}" -vf "setsar=${SAR}" \
    "${V_CODEC_ARGS[@]}" -c:a copy -strict -2 "$OUT"
else
  ffmpeg -v error -y -framerate "$FPS" -i "$FRAME_CACHE/out/frame_%06d.ppm" \
    "${AUDIO_IN_ARGS[@]}" -i "$IN" \
    -map 0:v:0 "${AUDIO_MAP[@]}" -vf "setsar=${SAR}" \
    -c:v libx264 -crf 18 -pix_fmt yuv420p -c:a copy -strict -2 "$OUT"
fi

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