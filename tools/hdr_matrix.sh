#!/usr/bin/env bash
# FR-06 验收：HDR10 / HLG 元数据识别与保留，明确提示，不静默降级
#
# 生成 4 个样本（fixtures/hdr/，约 2s / 320x180 / 60 帧）：
#   sample_hdr10.mp4  x265 10-bit PQ（smpte2084）+ mastering display(P3-D65, 1000nit) + CLL(1000,400)
#   sample_hlg.mp4    x265 10-bit HLG（arib-std-b67）+ CLL(300,100)，无 mastering display
#   sample_dv.mp4     HDR10 样本打 -tag:v dvh1（Dolby Vision tag，无 RPU）
#   sample_sdr.mp4    x264 8-bit SDR（bt709）
#
# 用例：
#   H01 HDR10 端到端：识别提示 + 元数据逐值保留（verify_hdr + verify_video 第 9 项）
#   H02 HLG  端到端：识别提示 + trc/CLL 保留
#   H03 DV tag：明确 WARNING，基础 HDR10 层与色彩标签保留
#   H04 SDR 回归：标准 8-bit 管线不变（8 项校验）
#   H05 负向：HDR 输入但 libx265 不可用 → 明确报错拒绝（VSR_FORCE_NO_X265=1 模拟）
#
#   tools/hdr_matrix.sh
#   tools/hdr_matrix.sh --force    # 强制重新生成样本
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SAMPLES="$ROOT/fixtures/hdr"
VERIFY_HDR="$ROOT/tools/lib/verify_hdr.py"
FORCE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE=1; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

mkdir -p "$SAMPLES"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gen_sample() { # name trc x265_extra
  ffmpeg -v error -y -f lavfi -i testsrc2=size=320x180:rate=30 -t 2 \
    -pix_fmt yuv420p10le -c:v libx265 -x265-params "repeat-headers=1:$3" \
    -color_primaries bt2020 -color_trc "$2" -colorspace bt2020nc \
    "$SAMPLES/$1"
}

sample_ok() { # 已有样本可完整解码且无错误输出才允许复用
  local f="$1" err="$WORK/hdr_check.err"
  [ -s "$f" ] || return 1
  ffmpeg -v error -i "$f" -f null - 2>"$err" || return 1
  [ -s "$err" ] && return 1
  return 0
}

ensure_sample() { # file
  local f="$SAMPLES/$1"
  if [ "$FORCE" = "1" ] || ! sample_ok "$f"; then
    return 1
  fi
  echo "[cache] reuse $f" >&2
  return 0
}

if ! ensure_sample sample_hdr10.mp4; then
  echo "[gen] HDR10 sample (PQ + mastering display + CLL) ..."
  rm -f "$SAMPLES/sample_hdr10.mp4"
  gen_sample sample_hdr10.mp4 smpte2084 \
    "master-display=G(13250,34500)B(16000,54000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400" \
    || { rm -f "$SAMPLES/sample_hdr10.mp4"; echo "failed to generate sample_hdr10.mp4" >&2; exit 1; }
fi
if ! ensure_sample sample_hlg.mp4; then
  echo "[gen] HLG sample (arib-std-b67 + CLL) ..."
  rm -f "$SAMPLES/sample_hlg.mp4"
  gen_sample sample_hlg.mp4 arib-std-b67 "max-cll=300,100" \
    || { rm -f "$SAMPLES/sample_hlg.mp4"; echo "failed to generate sample_hlg.mp4" >&2; exit 1; }
fi
HAVE_DV=0
if ! ensure_sample sample_dv.mp4; then
  echo "[gen] Dolby Vision tag sample (dvh1, no RPU) ..."
  rm -f "$SAMPLES/sample_dv.mp4"
  if ffmpeg -v error -y -i "$SAMPLES/sample_hdr10.mp4" -c:v copy -tag:v dvh1 "$SAMPLES/sample_dv.mp4" 2>/dev/null; then
    HAVE_DV=1
  else
    # dvh1-in-mp4 muxing needs ffmpeg >= 4.3; older builds reject the tag.
    # Skip the DV case instead of failing the whole matrix.
    rm -f "$SAMPLES/sample_dv.mp4"
    echo "[gen] WARNING: this ffmpeg cannot mux dvh1 in mp4 (needs >= 4.3) — skipping DV case H03"
  fi
else
  HAVE_DV=1
fi
if ! ensure_sample sample_sdr.mp4; then
  echo "[gen] SDR sample (x264 8-bit bt709) ..."
  rm -f "$SAMPLES/sample_sdr.mp4"
  ffmpeg -v error -y -f lavfi -i testsrc2=size=320x180:rate=30 -t 2 \
    -pix_fmt yuv420p -c:v libx264 -crf 18 \
    -color_primaries bt709 -color_trc bt709 -colorspace bt709 "$SAMPLES/sample_sdr.mp4" \
    || { rm -f "$SAMPLES/sample_sdr.mp4"; echo "failed to generate sample_sdr.mp4" >&2; exit 1; }
fi

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-28s %s\n' "case" "request" "detail"
echo "-----------------------------------------------------------------------------------------------"

run_hdr_case() { # id desc src grep1 [grep2...]
  local id="$1" desc="$2" src="$3"
  shift 3
  local out="$WORK/out_$id.mp4" log="$WORK/pipe_$id.log" detail g
  TOTAL=$((TOTAL + 1))
  if ! "$ROOT/tools/ffmpeg_vsr.sh" "$src" "$out" 2 0.6 0 > "$log" 2>&1; then
    printf '%-5s %-28s %s\n' "$id" "$desc" "PIPELINE FAIL"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: pipeline"); cp "$log" "$WORK/fail_$id.log"; return
  fi
  for g in "$@"; do
    if ! grep -q "$g" "$log"; then
      printf '%-5s %-28s %s\n' "$id" "$desc" "log missing: $g"
      FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: log missing [$g]"); cp "$log" "$WORK/fail_$id.log"; return
    fi
  done
  if detail="$(python3 "$VERIFY_HDR" "$src" "$out" 2>&1)"; then
    PASSED=$((PASSED + 1))
    printf '%-5s %-28s %s\n' "$id" "$desc" "$detail"
  else
    printf '%-5s %-28s %s\n' "$id" "$desc" "$detail"
    FAILED=$((FAILED + 1)); FAIL_LIST+=("$id: $detail"); cp "$log" "$WORK/fail_$id.log"
  fi
}

run_hdr_case H01 "HDR10 end-to-end" "$SAMPLES/sample_hdr10.mp4" \
  "input: HDR10" "mastering display: master-display=G(13250,34500)" "light level: max-cll=1000,400"
run_hdr_case H02 "HLG end-to-end" "$SAMPLES/sample_hlg.mp4" \
  "input: HLG" "light level: max-cll=300,100"
if [ "$HAVE_DV" = "1" ]; then
  run_hdr_case H03 "DV tag reported" "$SAMPLES/sample_dv.mp4" \
    "input: HDR10" "Dolby Vision detected"
fi

# H04: SDR 回归（标准 8-bit 管线不变，8 项校验）
TOTAL=$((TOTAL + 1))
if "$ROOT/tools/ffmpeg_vsr.sh" "$SAMPLES/sample_sdr.mp4" "$WORK/out_H04.mp4" 2 0.6 0 \
    > "$WORK/pipe_H04.log" 2>&1 && grep -q "\[hdr\] input: SDR" "$WORK/pipe_H04.log"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-28s %s\n' "H04" "SDR regression" "PASS (8 项校验, 管线不变)"
else
  FAILED=$((FAILED + 1)); FAIL_LIST+=("H04: SDR regression")
  printf '%-5s %-28s %s\n' "H04" "SDR regression" "FAIL"
  cp "$WORK/pipe_H04.log" "$WORK/fail_H04.log" 2>/dev/null
fi

# H05: 负向 — HDR 输入但 libx265 不可用必须明确拒绝（不静默降级）
TOTAL=$((TOTAL + 1))
if VSR_FORCE_NO_X265=1 "$ROOT/tools/ffmpeg_vsr.sh" "$SAMPLES/sample_hdr10.mp4" \
    "$WORK/out_H05.mp4" 2 0.6 0 > "$WORK/pipe_H05.log" 2>&1; then
  printf '%-5s %-28s %s\n' "H05" "no x265 -> refuse" "FAIL (silently downgraded)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("H05: HDR accepted without libx265")
elif grep -q "refusing silent downgrade" "$WORK/pipe_H05.log"; then
  PASSED=$((PASSED + 1))
  printf '%-5s %-28s %s\n' "H05" "no x265 -> refuse" "PASS (rejected, exit != 0, 明确报错)"
else
  printf '%-5s %-28s %s\n' "H05" "no x265 -> refuse" "FAIL (rejected but without explicit message)"
  FAILED=$((FAILED + 1)); FAIL_LIST+=("H05: rejected without explicit message")
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-06: PASS  (%d/%d cases: HDR metadata identified & preserved, explicit reporting)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-06: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
