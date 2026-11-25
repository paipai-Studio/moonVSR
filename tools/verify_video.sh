#!/usr/bin/env bash
# 超分输出视频一致性校验：确认输出与源视频的「基本要素」一致。
#
#   tools/verify_video.sh <source> <output> [scale] [audio=all|none|0,1] [expected_frames]
#
# 校验项：
#   1. 帧数一致（丢帧/重复帧）
#   2. 帧率一致（r_frame_rate）
#   3. 时长一致（容差 = max(50ms, 1.5 帧)）
#   4. 分辨率 = 源 × scale（并检查偶数，满足 yuv420p）
#   5. 画面宽高比（DAR/SAR）一致
#   6. 音轨数量与时长一致
#   7. 全片可解码且无解码错误
#   8. 像素格式一致（不一致仅告警，不失败）
#   9. HDR 元数据保留（源为 HDR10/HLG 时启用：色彩标签 + mastering display +
#      light level 逐值一致，输出为 10bit；SDR 源跳过，不改变 8 项输出结构）
#
# 退出码：0 = PASS/WARN，1 = FAIL，2 = 参数/文件错误
set -uo pipefail

if [ $# -lt 2 ]; then
  echo "usage: $0 <source> <output> [scale]" >&2
  exit 2
fi

SRC="$1"
OUT="$2"
SCALE_ARG="${3:-}"
AUDIO_SEL="${4:-all}"
EXPECT_FRAMES="${5:-}"

for f in "$SRC" "$OUT"; do
  [ -f "$f" ] || { echo "file not found: $f" >&2; exit 2; }
done
command -v ffprobe >/dev/null || { echo "ffprobe is required" >&2; exit 2; }
command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }

pass=0
fail=0
warn=0

ok() { printf '  \033[32m[PASS]\033[0m %-14s %s\n' "$1" "$2"; pass=$((pass + 1)); }
no() { printf '  \033[31m[FAIL]\033[0m %-14s %s\n' "$1" "$2"; fail=$((fail + 1)); }
wa() { printf '  \033[33m[WARN]\033[0m %-14s %s\n' "$1" "$2"; warn=$((warn + 1)); }

probe_v() {
  ffprobe -v error -select_streams v:0 -show_entries "$1" -of default=nw=1:nk=1 "$2" 2>/dev/null | head -1
}

is_num() { [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]; }

fps_val() {
  awk -v r="$1" 'BEGIN {
    split(r, p, "/");
    if (p[2] == "" || p[2] + 0 == 0) printf "%.6f", p[1] + 0;
    else printf "%.6f", (p[1] + 0) / (p[2] + 0);
  }'
}

cmp_float() {
  awk -v a="$1" -v b="$2" -v tol="$3" 'BEGIN { d = a - b; if (d < 0) d = -d; exit (d <= tol) ? 0 : 1 }'
}

side_data_flat() {
  ffprobe -v error -select_streams v:0 -read_intervals '%+#5' \
    -show_entries frame_side_data_list -of flat "$1" 2>/dev/null
}

has_sd() { [[ "$1" == *"$2"* ]]; }

# 提取 flat 输出中第一组指定类型的 side data 的数值行（key=value）
sd_values() {
  echo "$1" | awk -v t="$2" '
    /side_data_type=/ { if (seen) exit; collect = index($0, t) > 0; if (collect) seen = 1; next }
    collect && /=/ { line = $0; sub(/^.*\./, "", line); print line }
  '
}

# "a/b" rational / 整数 → 归一化浮点后排序
norm_vals() {
  awk '{
    v = $0; sub(/^[^=]*=/, "", v); gsub(/"/, "", v)
    if (v ~ /\//) { split(v, r, "/"); printf "%.4f\n", r[1] / r[2] }
    else printf "%.4f\n", v + 0
  }' | sort
}

cmp_sd() { [ "$(sd_values "$1" "$3" | norm_vals)" = "$(sd_values "$2" "$3" | norm_vals)" ]; }

frame_count() {
  local f="$1" n
  # 以实际可解码帧为准：部分容器（AVI）的 header nb_frames 会多报 1 帧。
  n="$(ffprobe -v error -select_streams v:0 -count_frames \
    -show_entries stream=nb_read_frames -of default=nw=1:nk=1 "$f" 2>/dev/null | head -1)"
  if ! is_num "$n"; then
    n="$(probe_v stream=nb_frames "$f")"
  fi
  echo "$n"
}

# ---------------------------------------------------------------- 读取源要素
SRC_W="$(probe_v stream=width "$SRC")"
SRC_H="$(probe_v stream=height "$SRC")"
SRC_FPS="$(probe_v stream=r_frame_rate "$SRC")"
SRC_DUR="$(probe_v stream=duration "$SRC")"
case "$SRC_DUR" in
  ""|"N/A") SRC_DUR="$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$SRC" 2>/dev/null | head -1)" ;;
esac
SRC_PIX="$(probe_v stream=pix_fmt "$SRC")"
SRC_SAR="$(probe_v stream=sample_aspect_ratio "$SRC")"
SRC_DAR="$(probe_v stream=display_aspect_ratio "$SRC")"
SRC_FRAMES="$(frame_count "$SRC")"

OUT_W="$(probe_v stream=width "$OUT")"
OUT_H="$(probe_v stream=height "$OUT")"
OUT_FPS="$(probe_v stream=r_frame_rate "$OUT")"
OUT_DUR="$(probe_v stream=duration "$OUT")"
case "$OUT_DUR" in
  ""|"N/A") OUT_DUR="$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$OUT" 2>/dev/null | head -1)" ;;
esac
OUT_PIX="$(probe_v stream=pix_fmt "$OUT")"
OUT_SAR="$(probe_v stream=sample_aspect_ratio "$OUT")"
OUT_DAR="$(probe_v stream=display_aspect_ratio "$OUT")"
OUT_FRAMES="$(frame_count "$OUT")"

SRC_TRC="$(probe_v stream=color_transfer "$SRC")"
SRC_PRIM="$(probe_v stream=color_primaries "$SRC")"
SRC_CSPACE="$(probe_v stream=color_space "$SRC")"
OUT_TRC="$(probe_v stream=color_transfer "$OUT")"
OUT_PRIM="$(probe_v stream=color_primaries "$OUT")"
OUT_CSPACE="$(probe_v stream=color_space "$OUT")"
SRC_SD="$(side_data_flat "$SRC")"

for v in "$SRC_W" "$SRC_H" "$OUT_W" "$OUT_H" "$SRC_DUR" "$OUT_DUR"; do
  if ! is_num "$v"; then
    printf '  \033[31m[FAIL]\033[0m %-14s %s\n' "metadata" "无法解析视频流（文件截断或损坏）"
    echo "          src ${SRC_W:-?}x${SRC_H:-?} dur=${SRC_DUR:-?} | out ${OUT_W:-?}x${OUT_H:-?} dur=${OUT_DUR:-?}"
    ffmpeg -v error -i "$OUT" -f null - 2>&1 | head -2 | sed 's/^/          /'
    printf 'result  : \033[31mFAIL\033[0m (元数据不可读)\n'
    exit 2
  fi
done

AUD_SRC_N=$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$SRC" 2>/dev/null | wc -l | tr -d ' ')
AUD_OUT_N=$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$OUT" 2>/dev/null | wc -l | tr -d ' ')
audio_field() {
  ffprobe -v error -select_streams "a:$2" -show_entries "stream=$3" \
    -of default=nw=1:nk=1 "$1" 2>/dev/null | head -1
}

# ---------------------------------------------------------------- 推断缩放
SCALE="$SCALE_ARG"
if [ -z "$SCALE" ]; then
  if [ "$SRC_W" -gt 0 ] 2>/dev/null; then
    ratio_w=$(awk -v a="$OUT_W" -v b="$SRC_W" 'BEGIN { printf "%.4f", a / b }')
    ratio_h=$(awk -v a="$OUT_H" -v b="$SRC_H" 'BEGIN { printf "%.4f", a / b }')
    if cmp_float "$ratio_w" "$ratio_h" 0.001; then
      SCALE=$(awk -v r="$ratio_w" 'BEGIN { printf "%d", (r + 0.5) }')
    fi
  fi
fi

echo "source  : $SRC"
echo "          ${SRC_W}x${SRC_H}  ${SRC_FPS} fps  ${SRC_FRAMES} frames  ${SRC_DUR}s  ${SRC_PIX}  audio=${AUD_SRC_N}"
echo "output  : $OUT"
echo "          ${OUT_W}x${OUT_H}  ${OUT_FPS} fps  ${OUT_FRAMES} frames  ${OUT_DUR}s  ${OUT_PIX}  audio=${AUD_OUT_N}"
echo "checks  :"

# 1. 帧数（范围模式用期望帧数比对）
if [ -n "$EXPECT_FRAMES" ]; then
  if [ "$OUT_FRAMES" = "$EXPECT_FRAMES" ]; then
    ok "frame count" "${OUT_FRAMES} == 期望 ${EXPECT_FRAMES}（范围模式）"
  else
    no "frame count" "${OUT_FRAMES} != 期望 ${EXPECT_FRAMES}（范围模式）"
  fi
elif is_num "$SRC_FRAMES" && is_num "$OUT_FRAMES"; then
  if [ "$SRC_FRAMES" = "$OUT_FRAMES" ]; then
    ok "frame count" "${OUT_FRAMES} == ${SRC_FRAMES}"
  else
    d=$((SRC_FRAMES - OUT_FRAMES))
    [ "$d" -lt 0 ] && d=$((-d))
    no "frame count" "${OUT_FRAMES} != ${SRC_FRAMES} (差 ${d} 帧，疑似丢帧/重复帧)"
  fi
else
  wa "frame count" "无法读取帧数（源=${SRC_FRAMES} 输出=${OUT_FRAMES}）"
fi

# 2. 帧率
if [ -n "$SRC_FPS" ] && [ -n "$OUT_FPS" ]; then
  if [ "$SRC_FPS" = "$OUT_FPS" ]; then
    ok "frame rate" "$OUT_FPS"
  elif cmp_float "$(fps_val "$SRC_FPS")" "$(fps_val "$OUT_FPS")" 0.001; then
    wa "frame rate" "$OUT_FPS ≈ $SRC_FPS（分数表示不同）"
  else
    no "frame rate" "$OUT_FPS != $SRC_FPS"
  fi
else
  wa "frame rate" "无法读取帧率"
fi

# 3. 时长
SRC_FPS_V="$(fps_val "${SRC_FPS:-25/1}")"
TOL=$(awk -v f="$SRC_FPS_V" 'BEGIN { t = 1.5 / f; if (t < 0.05) t = 0.05; printf "%.3f", t }')
if [ -n "$EXPECT_FRAMES" ]; then
  EXPECT_DUR="$(awk -v n="$EXPECT_FRAMES" -v f="$SRC_FPS_V" 'BEGIN { printf "%.6f", n / f }')"
  if cmp_float "$EXPECT_DUR" "$OUT_DUR" "$TOL"; then
    ok "duration" "${OUT_DUR}s ≈ 期望 ${EXPECT_DUR}s（范围模式）"
  else
    no "duration" "${OUT_DUR}s vs 期望 ${EXPECT_DUR}s (超出 ${TOL}s 容差)"
  fi
elif cmp_float "$SRC_DUR" "$OUT_DUR" "$TOL"; then
  DELTA=$(awk -v a="$SRC_DUR" -v b="$OUT_DUR" 'BEGIN { d = a - b; if (d < 0) d = -d; printf "%.3f", d }')
  ok "duration" "${OUT_DUR}s (delta ${DELTA}s <= ${TOL}s)"
else
  no "duration" "${OUT_DUR}s vs ${SRC_DUR}s (超出 ${TOL}s 容差)"
fi

# 4. 分辨率
if [ -n "${SCALE:-}" ] && [ "$SCALE" -ge 1 ] 2>/dev/null; then
  EXP_W=$((SRC_W * SCALE))
  EXP_H=$((SRC_H * SCALE))
  if [ "$OUT_W" = "$EXP_W" ] && [ "$OUT_H" = "$EXP_H" ]; then
    ok "resolution" "${OUT_W}x${OUT_H} == ${SRC_W}x${SRC_H} x${SCALE}"
  else
    no "resolution" "${OUT_W}x${OUT_H} != 期望 ${EXP_W}x${EXP_H}"
  fi
else
  if [ "$OUT_W" -ge "$SRC_W" ] 2>/dev/null && [ "$OUT_H" -ge "$SRC_H" ] 2>/dev/null; then
    wa "resolution" "${OUT_W}x${OUT_H}（未能推断整数倍缩放：${OUT_W}x${OUT_H} vs ${SRC_W}x${SRC_H}）"
  else
    no "resolution" "${OUT_W}x${OUT_H} 小于源 ${SRC_W}x${SRC_H}"
  fi
fi

# 5. 宽高比（容器未写 DAR 时按 宽高*SAR 计算）
dar_ratio() {
  awk -v w="$1" -v h="$2" -v sar="$3" 'BEGIN {
    if (sar == "N/A" || sar == "") { printf "%.6f", w / h; exit }
    split(sar, s, ":");
    if (s[2] == "" || s[2] + 0 == 0) { printf "%.6f", w / h; exit }
    printf "%.6f", (w * (s[1] + 0)) / (h * (s[2] + 0));
  }'
}
SRC_RATIO="$(dar_ratio "$SRC_W" "$SRC_H" "${SRC_SAR:-N/A}")"
OUT_RATIO="$(dar_ratio "$OUT_W" "$OUT_H" "${OUT_SAR:-N/A}")"
if cmp_float "$SRC_RATIO" "$OUT_RATIO" 0.002; then
  ok "aspect ratio" "ratio ${OUT_RATIO} (SAR ${OUT_SAR:-N/A}) ≈ 源 ${SRC_RATIO}"
else
  no "aspect ratio" "ratio ${OUT_RATIO} != 源 ${SRC_RATIO}"
fi

# 6. 音轨（数量按 --audio 选择、透传参数一致、与视频同步）
case "$AUDIO_SEL" in
  all|"")
    EXPECT_N="$AUD_SRC_N"
    SRC_IDX=()
    _i=0
    while [ "$_i" -lt "$AUD_SRC_N" ]; do SRC_IDX+=("$_i"); _i=$((_i + 1)); done
    ;;
  none)
    EXPECT_N=0
    SRC_IDX=()
    ;;
  *)
    IFS=',' read -r -a SRC_IDX <<< "$AUDIO_SEL"
    EXPECT_N=${#SRC_IDX[@]}
    ;;
esac

if [ "$AUD_OUT_N" != "$EXPECT_N" ]; then
  no "audio tracks" "输出 ${AUD_OUT_N} 条 != 期望 ${EXPECT_N} 条（selection=${AUDIO_SEL}）"
elif [ "$EXPECT_N" -eq 0 ]; then
  ok "audio tracks" "无音轨（selection=${AUDIO_SEL}）"
else
  mismatch=""
  _k=0
  for _si in "${SRC_IDX[@]}"; do
    _sc="$(audio_field "$SRC" "$_si" codec_name)"
    _oc="$(audio_field "$OUT" "$_k" codec_name)"
    _ss="$(audio_field "$SRC" "$_si" sample_rate)"
    _os="$(audio_field "$OUT" "$_k" sample_rate)"
    _sh="$(audio_field "$SRC" "$_si" channels)"
    _oh="$(audio_field "$OUT" "$_k" channels)"
    if [ "$_sc" != "$_oc" ] || [ "$_ss" != "$_os" ] || [ "$_sh" != "$_oh" ]; then
      mismatch="轨 ${_k} ${_oc}/${_os}/${_oh} != 源轨 ${_si} ${_sc}/${_ss}/${_sh}"
      break
    fi
    _k=$((_k + 1))
  done
  if [ -n "$mismatch" ]; then
    no "audio tracks" "$mismatch"
  else
    sync_bad=""
    _k=0
    while [ "$_k" -lt "$EXPECT_N" ]; do
      _od="$(audio_field "$OUT" "$_k" duration)"
      is_num "$_od" || _od="$OUT_DUR"
      if ! cmp_float "$_od" "$OUT_DUR" "$TOL"; then
        sync_bad="轨 ${_k} 时长 ${_od}s vs 视频 ${OUT_DUR}s"
        break
      fi
      _k=$((_k + 1))
    done
    if [ -n "$sync_bad" ]; then
      no "audio tracks" "$sync_bad（音画不同步，容差 ${TOL}s）"
    else
      ok "audio tracks" "${EXPECT_N} 条透传且与视频同步（容差 ${TOL}s）"
    fi
  fi
fi

# 7. 解码检查
DEC_ERR="$(mktemp)"
if ffmpeg -v error -i "$OUT" -map 0:v:0 -f null - 2>"$DEC_ERR"; then
  if [ -s "$DEC_ERR" ]; then
    wa "decode" "有告警输出：$(head -1 "$DEC_ERR")"
  else
    ok "decode" "全片解码无错误"
  fi
else
  no "decode" "解码失败：$(head -1 "$DEC_ERR")"
fi
rm -f "$DEC_ERR"

# 8. 像素格式（告警级）
if [ "$SRC_PIX" = "$OUT_PIX" ]; then
  ok "pix_fmt" "$OUT_PIX"
else
  wa "pix_fmt" "$OUT_PIX != $SRC_PIX"
fi

# 9. HDR 元数据保留（源为 HDR10/HLG 时启用；SDR 源跳过，保持 8 项结构）
IS_HDR=0
case "${SRC_TRC:-}" in smpte2084|arib-std-b67) IS_HDR=1 ;; esac
if [ "$IS_HDR" = "1" ]; then
  OUT_SD="$(side_data_flat "$OUT")"
  hdr_bad=""
  [ "${OUT_TRC:-}" != "${SRC_TRC:-}" ] && hdr_bad="transfer ${OUT_TRC:-none} != ${SRC_TRC}"
  [ "${OUT_PRIM:-}" != "${SRC_PRIM:-}" ] && hdr_bad="${hdr_bad:+$hdr_bad; }primaries ${OUT_PRIM:-none} != ${SRC_PRIM}"
  [ "${OUT_CSPACE:-}" != "${SRC_CSPACE:-}" ] && hdr_bad="${hdr_bad:+$hdr_bad; }colorspace ${OUT_CSPACE:-none} != ${SRC_CSPACE}"
  case "${OUT_PIX}" in *10le) ;; *) hdr_bad="${hdr_bad:+$hdr_bad; }pix_fmt ${OUT_PIX} 非 10bit" ;; esac
  MD_BAD=""
  has_sd "$SRC_SD" "Mastering display metadata" && ! cmp_sd "$SRC_SD" "$OUT_SD" "Mastering display metadata" && MD_BAD="mastering display 数值不一致"
  CLL_BAD=""
  has_sd "$SRC_SD" "Content light level" && ! cmp_sd "$SRC_SD" "$OUT_SD" "Content light level" && CLL_BAD="light level 数值不一致"
  if [ -z "$hdr_bad" ] && [ -z "$MD_BAD" ] && [ -z "$CLL_BAD" ]; then
    ok "hdr metadata" "transfer=${OUT_TRC} primaries=${OUT_PRIM:-none} 10bit 输出，mastering/light 逐值一致"
  else
    detail=""
    [ -n "$hdr_bad" ] && detail="$hdr_bad"
    [ -n "$MD_BAD" ] && detail="${detail:+$detail; }$MD_BAD"
    [ -n "$CLL_BAD" ] && detail="${detail:+$detail; }$CLL_BAD"
    no "hdr metadata" "$detail"
  fi
fi

TOTAL=$((pass + fail + warn))
echo "result  : "
if [ "$fail" -eq 0 ]; then
  printf '  \033[32mPASS\033[0m  (%d 项通过, %d 项告警, 0 项失败)\n' "$pass" "$warn"
  exit 0
else
  printf '  \033[31mFAIL\033[0m  (%d 项通过, %d 项告警, %d 项失败 / 共 %d 项)\n' "$pass" "$warn" "$fail" "$TOTAL"
  exit 1
fi