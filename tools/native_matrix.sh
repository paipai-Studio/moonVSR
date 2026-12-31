#!/usr/bin/env bash
# 原生视频路径（moonbit-vsr upscale --in <video>）端到端自检矩阵。
#
# 2026-12-31 验收失败复盘：原生路径此前没有任何矩阵覆盖（audio/container/
# hdr/range 矩阵全部只测 bash 管线或帧序列路径），四类缺陷直到人工验收才
# 暴露——分数帧率被整数截断、--audio-track 默认丢失音轨、HDR10 元数据以
# 非法 ffmpeg 选项拼接导致编码失败、SAR 未写回。本矩阵把验收要点固化为
# 可重复的自检用例：
#
#   N01 分数帧率 + 双音轨 + SAR（NTSC 30000/1001, 9:8）
#   N02 分数帧率（film 24000/1001）
#   N03 HDR10 端到端（10-bit + 元数据逐值一致）
#   N04 HLG 端到端
#   N05 音轨索引选择 --audio-track 1
#   N06 音轨丢弃 --audio-track none
#   N07 音轨多选 --audio-track 0,1
#   N08 帧范围模式（20 帧 + 透传音轨裁剪同步）
#   N09 秒范围模式（约 1s，音轨时长与视频对齐）
#   N10 MKV 容器往返
#   N11 显式 --codec h264 + HDR（明确警告 + 仅色彩标签，不崩溃）
#   N12 显式 --codec h265 + SDR（编码器选择生效）
#   N13 旋转保持（probe 检测 + 按容器写回 + 写后校验不静默丢失）
#
#   tools/native_matrix.sh            # 全部用例，样本缓存于 fixtures/native/
#   tools/native_matrix.sh --regen    # 强制重建样本
#   KEEP=1 tools/native_matrix.sh     # 保留工作目录排查失败
#
# 退出码：0 = 全部通过，1 = 存在失败。
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SAMPLES="$ROOT/fixtures/native"
WORK="$(mktemp -d)"
if [ "${KEEP:-0}" = "1" ]; then trap 'echo "workdir kept: $WORK"' EXIT; else trap 'rm -rf "$WORK"' EXIT; fi

REGEN=0
[ "${1:-}" = "--regen" ] && REGEN=1

# 样本时长（秒）。缓存按内容校验，改值后旧样本自动重建。
SECONDS_PER_SAMPLE="${SECONDS_PER_SAMPLE:-2}"

BIN="$ROOT/moonbit-vsr"
if [ ! -x "$BIN" ]; then
  echo "moonbit-vsr not found; run: moon build --target native" >&2
  exit 2
fi

command -v ffprobe >/dev/null || { echo "ffprobe is required" >&2; exit 2; }
command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

report() { # <case> <detail>
  TOTAL=$((TOTAL + 1))
  printf '%-4s %s\n' "$1" "$2"
  if [[ "$2" == PASS* ]]; then
    PASSED=$((PASSED + 1))
  else
    FAILED=$((FAILED + 1))
    FAIL_LIST+=("$1:$2")
  fi
}

run_up() { # <case> <sample> <out> [extra args...]
  local case="$1" sample="$2" out="$3"
  shift 3
  "$BIN" upscale --in "$sample" --out "$out" --scale 2 "$@" \
    > "$WORK/run_$case.log" 2>&1
}

ok_line() { # <case> <label> [hint]
  report "$1" "PASS  $2"
}

fail_line() { # <case> <label> <log-file>
  report "$1" "FAIL  $2（$3）"
  tail -6 "$3" 2>/dev/null | sed 's/^/      /'
}

# 用例辅助：跑超分 + 校验，任何一步失败都记录并打印失败日志尾部。
# 签名：<case> <label> <sample> <out> [upscale args...] -- <verify cmd...>
case_run() {
  local case="$1" label="$2" sample="$3" out="$4"
  shift 4
  local uargs=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do uargs+=("$1"); shift; done
  shift # 跳过 "--" 分隔符
  local vcmd=("$@")
  if ! run_up "$case" "$sample" "$out" "${uargs[@]}"; then
    fail_line "$case" "$label run" "$WORK/run_$case.log"
    return 1
  fi
  if "${vcmd[@]}" > "$WORK/check_$case.log" 2>&1; then
    ok_line "$case" "$label"
    return 0
  fi
  fail_line "$case" "$label check" "$WORK/check_$case.log"
  return 1
}

# ---------------------------------------------------------------- samples --
ensure_sample() { # <file> [regen cmd...]
  local f="$SAMPLES/$1"
  if [ "$REGEN" = "1" ] || [ ! -s "$f" ]; then
    rm -f "$f"
    shift
    if ! "$@"; then
      echo "[gen] failed to generate $f" >&2
      exit 2
    fi
    echo "[gen] $f"
  else
    echo "[cache] reuse $f"
  fi
}

mkdir -p "$SAMPLES"

ensure_sample sample_ntsc.mp4 \
  ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=320x180:rate=30000/1001" -t "$SECONDS_PER_SAMPLE" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000" -t "$SECONDS_PER_SAMPLE" \
    -f lavfi -i "sine=frequency=550:sample_rate=44100" -t "$SECONDS_PER_SAMPLE" \
    -map 0:v -map 1:a -map 2:a \
    -c:v libx264 -preset veryfast -crf 18 -pix_fmt yuv420p -aspect 2/1 \
    -c:a aac -b:a 128k \
    -metadata:s:a:0 language=eng -metadata:s:a:1 language=chi \
    "$SAMPLES/sample_ntsc.mp4"

ensure_sample sample_film.mp4 \
  ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=320x180:rate=24000/1001" -t "$SECONDS_PER_SAMPLE" \
    -c:v libx264 -preset veryfast -crf 18 -pix_fmt yuv420p \
    -c:a aac -metadata:s:a:0 language=jpn \
    "$SAMPLES/sample_film.mp4"

ensure_sample sample_hdr10.mp4 \
  ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=320x180:rate=30" -t "$SECONDS_PER_SAMPLE" \
    -pix_fmt yuv420p10le -c:v libx265 \
    -x265-params "repeat-headers=1:master-display=G(13250,34500)B(16000,54000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400" \
    -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc \
    "$SAMPLES/sample_hdr10.mp4"

ensure_sample sample_hlg.mp4 \
  ffmpeg -v error -y \
    -f lavfi -i "testsrc2=size=320x180:rate=30" -t "$SECONDS_PER_SAMPLE" \
    -pix_fmt yuv420p10le -c:v libx265 -x265-params "repeat-headers=1:max-cll=300,100" \
    -color_primaries bt2020 -color_trc arib-std-b67 -colorspace bt2020nc \
    "$SAMPLES/sample_hlg.mp4"

if [ "$REGEN" = "1" ] || [ ! -s "$SAMPLES/sample_ntsc.mkv" ]; then
  rm -f "$SAMPLES/sample_ntsc.mkv"
  ffmpeg -v error -y -i "$SAMPLES/sample_ntsc.mp4" -c copy "$SAMPLES/sample_ntsc.mkv" \
    && echo "[gen] $SAMPLES/sample_ntsc.mkv"
fi

# 旋转样本的 metadata 写入按 ffmpeg 能力分支：6.0+ 的 mov muxer 连 -c copy
# 路径也不再响应 legacy rotate/rotation metadata（runner 实测），改用
# -display_rotation 输入选项（把 Display Matrix 写进流 side data 由 copy
# 透传）；4.x/5.x 仅 metadata 路径有效。
FF_HAS_DISPLAY_ROTATION="$(ffmpeg -hide_banner -h full 2>/dev/null | grep -c display_rotation || true)"

if [ "${FF_HAS_DISPLAY_ROTATION:-0}" -ge 1 ]; then
  ensure_sample sample_rot90.mp4 \
    ffmpeg -v error -y -display_rotation 90 -i "$SAMPLES/sample_ntsc.mp4" -c copy \
      "$SAMPLES/sample_rot90.mp4"
else
  ensure_sample sample_rot90.mp4 \
    ffmpeg -v error -y -i "$SAMPLES/sample_ntsc.mp4" -c copy -metadata:s:v:0 rotate=90 \
      "$SAMPLES/sample_rot90.mp4"
fi

# N14 方向样本：红|蓝水平拼接（左红右蓝，方向可判定），再按容器写 rotate=90。
# 专用于校验旋转源的"画面编码方向"——左红右蓝一旦被解码端 autorotate 物理转置
# 或按错误尺寸读帧错乱，左右红蓝差即消失，用例立刻失败。
ensure_sample sample_orient.mp4 \
  ffmpeg -v error -y \
    -f lavfi -i "color=c=red:size=160x180:rate=30:duration=$SECONDS_PER_SAMPLE" \
    -f lavfi -i "color=c=blue:size=160x180:rate=30:duration=$SECONDS_PER_SAMPLE" \
    -filter_complex "[0:v][1:v]hstack=inputs=2" \
    -pix_fmt yuv420p -c:v libx264 \
    "$SAMPLES/sample_orient.mp4"

if [ "${FF_HAS_DISPLAY_ROTATION:-0}" -ge 1 ]; then
  ensure_sample sample_orient_rot90.mp4 \
    ffmpeg -v error -y -display_rotation 90 -i "$SAMPLES/sample_orient.mp4" -c copy \
      "$SAMPLES/sample_orient_rot90.mp4"
else
  ensure_sample sample_orient_rot90.mp4 \
    ffmpeg -v error -y -i "$SAMPLES/sample_orient.mp4" -c copy -metadata:s:v:0 rotate=90 \
      "$SAMPLES/sample_orient_rot90.mp4"
fi

# N15 分数帧率帧号样本：30 帧 30000/1001 fps（film），每帧左上角 12 个黑白
# 块编码帧号（低位在前，规格与 tools/lib/verify_range.py 一致）。metadata
# fps 数值正确不等于帧内容未被 dup/drop——逐帧对号才能锁死分数帧率契约。
if [ "$REGEN" = "1" ] || [ ! -s "$SAMPLES/sample_film_frames.mp4" ]; then
  rm -f "$SAMPLES/sample_film_frames.mp4"
  FWORK="$(mktemp -d)"
  python3 - "$FWORK" 30 <<'PYEOF'
import os, sys

out, N = sys.argv[1], int(sys.argv[2])
W, H = 320, 180
base = bytearray()
for y in range(H):
    for x in range(W):
        base += bytes(((x * 255) // W, (y * 255) // H, 96))
for i in range(N):
    buf = bytearray(base)
    for b in range(12):
        v = 255 if (i >> b) & 1 else 0
        x0 = 8 + b * 10
        for yy in range(8, 16):
            for xx in range(x0, x0 + 8):
                k = (yy * W + xx) * 3
                buf[k] = buf[k + 1] = buf[k + 2] = v
    with open(os.path.join(out, "ref_%06d.ppm" % i), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(buf))
PYEOF
  ffmpeg -v error -y -framerate "30000/1001" -i "$FWORK/ref_%06d.ppm" \
    -vsync 0 -c:v libx264 -crf 0 -pix_fmt yuv420p \
    "$SAMPLES/sample_film_frames.mp4" \
    || { echo "[gen] failed to generate sample_film_frames.mp4" >&2; exit 2; }
  rm -rf "$FWORK"
  echo "[gen] $SAMPLES/sample_film_frames.mp4"
else
  echo "[cache] reuse $SAMPLES/sample_film_frames.mp4"
fi

# ------------------------------------------------------------------ cases --
echo "case  request                         detail"
echo "---------------------------------------------------------------------------"

# N01 分数帧率 + 双音轨透传 + SAR 保持
case_run N01 "ntsc 29.97fps 双音轨 SAR 透传" \
  "$SAMPLES/sample_ntsc.mp4" "$WORK/n01.mp4" -- \
  bash -c "tools/verify_video.sh '$SAMPLES/sample_ntsc.mp4' '$WORK/n01.mp4' 2 all && python3 tools/lib/verify_audio.py '$SAMPLES/sample_ntsc.mp4' '$WORK/n01.mp4' all" \
  || true

# N02 film 分数帧率
case_run N02 "film 23.976fps 帧率保持" \
  "$SAMPLES/sample_film.mp4" "$WORK/n02.mp4" -- \
  tools/verify_video.sh "$SAMPLES/sample_film.mp4" "$WORK/n02.mp4" 2 all \
  || true

# N03 HDR10 端到端
case_run N03 "HDR10 10-bit + 元数据逐值" \
  "$SAMPLES/sample_hdr10.mp4" "$WORK/n03.mp4" -- \
  bash -c "tools/verify_video.sh '$SAMPLES/sample_hdr10.mp4' '$WORK/n03.mp4' 2 all && python3 tools/lib/verify_hdr.py '$SAMPLES/sample_hdr10.mp4' '$WORK/n03.mp4'" \
  || true

# N04 HLG 端到端
case_run N04 "HLG 10-bit + 元数据" \
  "$SAMPLES/sample_hlg.mp4" "$WORK/n04.mp4" -- \
  bash -c "tools/verify_video.sh '$SAMPLES/sample_hlg.mp4' '$WORK/n04.mp4' 2 all && python3 tools/lib/verify_hdr.py '$SAMPLES/sample_hlg.mp4' '$WORK/n04.mp4'" \
  || true

# N05 音轨索引选择
case_run N05 "音轨选择 --audio-track 1" \
  "$SAMPLES/sample_ntsc.mp4" "$WORK/n05.mp4" --audio-track 1 -- \
  python3 tools/lib/verify_audio.py "$SAMPLES/sample_ntsc.mp4" "$WORK/n05.mp4" 1 \
  || true

# N06 音轨丢弃
case_run N06 "音轨丢弃 --audio-track none" \
  "$SAMPLES/sample_ntsc.mp4" "$WORK/n06.mp4" --audio-track none -- \
  python3 tools/lib/verify_audio.py "$SAMPLES/sample_ntsc.mp4" "$WORK/n06.mp4" none \
  || true

# N07 音轨多选
case_run N07 "音轨多选 --audio-track 0,1" \
  "$SAMPLES/sample_ntsc.mp4" "$WORK/n07.mp4" --audio-track 0,1 -- \
  python3 tools/lib/verify_audio.py "$SAMPLES/sample_ntsc.mp4" "$WORK/n07.mp4" 0,1 \
  || true

# N08 帧范围模式（20 帧 + 音轨裁剪同步）
case_run N08 "帧范围 10..29 + 音轨裁剪同步" \
  "$SAMPLES/sample_ntsc.mp4" "$WORK/n08.mp4" --start-frame 10 --end-frame 29 -- \
  tools/verify_video.sh "$SAMPLES/sample_ntsc.mp4" "$WORK/n08.mp4" 2 all 20 \
  || true

# N09 秒范围模式（约 1s；音轨时长与输出视频对齐）
if run_up N09 "$SAMPLES/sample_ntsc.mp4" "$WORK/n09.mp4" --start 0.5 --end 1.5; then
  vdur="$(ffprobe -v error -select_streams v:0 -show_entries stream=duration -of default=nw=1:nk=1 "$WORK/n09.mp4" 2>/dev/null | head -1)"
  adur="$(ffprobe -v error -select_streams a:0 -show_entries stream=duration -of default=nw=1:nk=1 "$WORK/n09.mp4" 2>/dev/null | head -1)"
  if awk -v v="$vdur" -v a="$adur" 'BEGIN { exit (v+0 < 0.9 || v+0 > 1.1 || a+0 < 0.85 || a+0 > 1.15) ? 1 : 0 }'; then
    ok_line N09 "秒范围 0.5..1.5 音画对齐（v=${vdur}s a=${adur}s）"
  else
    echo "N09 duration v=$vdur a=$adur" > "$WORK/check_N09.log"
    fail_line N09 "秒范围 0.5..1.5 音画对齐" "$WORK/check_N09.log"
  fi
else
  fail_line N09 "秒范围 0.5..1.5 run" "$WORK/run_N09.log"
fi

# N10 MKV 容器往返
case_run N10 "MKV 往返（帧率/音轨/SAR）" \
  "$SAMPLES/sample_ntsc.mkv" "$WORK/n10.mkv" -- \
  bash -c "tools/verify_video.sh '$SAMPLES/sample_ntsc.mkv' '$WORK/n10.mkv' 2 all && python3 tools/lib/verify_audio.py '$SAMPLES/sample_ntsc.mkv' '$WORK/n10.mkv' all" \
  || true

# N11 显式 h264 + HDR：不崩溃，输出明确警告且保留色彩标签
if run_up N11 "$SAMPLES/sample_hdr10.mp4" "$WORK/n11.mp4" --codec h264; then
  trc="$(ffprobe -v error -select_streams v:0 -show_entries stream=color_transfer -of default=nw=1:nk=1 "$WORK/n11.mp4" 2>/dev/null | head -1)"
  if grep -q "keeps color tags only" "$WORK/run_N11.log" && [ "$trc" = "smpte2084" ]; then
    ok_line N11 "显式 h264 + HDR 警告 + 色彩标签"
  else
    echo "warn=$(grep -c 'keeps color tags only' "$WORK/run_N11.log") trc=$trc" > "$WORK/check_N11.log"
    fail_line N11 "显式 h264 + HDR 警告 + 色彩标签" "$WORK/check_N11.log"
  fi
else
  fail_line N11 "显式 h264 + HDR run" "$WORK/run_N11.log"
fi

# N12 显式 h265 + SDR：编码器选择生效
if run_up N12 "$SAMPLES/sample_film.mp4" "$WORK/n12.mp4" --codec h265; then
  vcodec="$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_name -of default=nw=1:nk=1 "$WORK/n12.mp4" 2>/dev/null | head -1)"
  if [ "$vcodec" = "hevc" ]; then
    ok_line N12 "显式 h265 + SDR 生效"
  else
    echo "codec=$vcodec" > "$WORK/check_N12.log"
    fail_line N12 "显式 h265 + SDR 生效" "$WORK/check_N12.log"
  fi
else
  fail_line N12 "显式 h265 + SDR run" "$WORK/run_N12.log"
fi

# N13 旋转 metadata 保持：probe 检测源旋转并按容器写回（MP4 rotate= /
# MKV rotation=，本机 muxer 实测有效）；写后校验保证不静默丢失——老版
# muxer 不写 rotation 时必须出现明确的 [rotate] 警告行，二者其一即通过。
rot_of() { # <file> -> Display Matrix rotation（无则 0）
  ffprobe -v error -print_format json -show_streams "$1" 2>/dev/null | python3 -c "
import json, sys
d = json.load(sys.stdin)
st = d['streams'][0]
r = 0
for sd in st.get('side_data_list') or []:
    if 'Display Matrix' in str(sd.get('side_data_type', '')):
        r = int(float(sd.get('rotation', 0) or 0))
if r == 0:
    r = int(float((st.get('tags') or {}).get('ROTATION') or (st.get('tags') or {}).get('rotate') or 0))
print(r)
"
}
if run_up N13 "$SAMPLES/sample_rot90.mp4" "$WORK/n13.mp4"; then
  srot="$(rot_of "$SAMPLES/sample_rot90.mp4")"
  orot="$(rot_of "$WORK/n13.mp4")"
  vcnt="$(ffprobe -v error -select_streams v -show_entries stream=index -of csv=p=0 "$WORK/n13.mp4" 2>/dev/null | grep -c '[0-9]')"
  warns="$(grep -c '\[rotate\]' "$WORK/run_N13.log" 2>/dev/null || true)"
  if [ "${srot:-0}" != "0" ] && [ "${vcnt:-0}" = "1" ] && { [ "$orot" = "$srot" ] || [ "${warns:-0}" -ge 1 ]; }; then
    ok_line N13 "旋转保持（源=${srot}deg 输出=${orot}deg vstreams=${vcnt} 警告=${warns}）"
  else
    echo "src_rot=$srot out_rot=$orot vstreams=$vcnt warns=$warns" > "$WORK/check_N13.log"
    fail_line N13 "旋转保持" "$WORK/check_N13.log"
  fi
else
  fail_line N13 "旋转保持 run" "$WORK/run_N13.log"
fi

# N14 旋转画面方向（竖拍视频核心回归）：解码管道必须 -noautorotate 保持源
# 编码方向。若缺失，ffmpeg 默认 autorotate 按 Display Matrix 物理转置每帧
# （320x180 + rotate=90 → 帧变 180x320），字节数不变不报错，但按 probe 编码
# 分辨率读帧 → 画面全部错乱。检查三点：
#   ① 输出编码宽高与源同构（2x 超分 320x180 → 640x360，不竖向翻转）；
#   ② 输出仍带 rotate=90（显示旋转经 metadata 保持）；
#   ③ 画面左红右蓝保持（用 -noautorotate 解码首帧验证，错乱/转置即失败）。
if run_up N14 "$SAMPLES/sample_orient_rot90.mp4" "$WORK/n14.mp4"; then
  srot="$(rot_of "$SAMPLES/sample_orient_rot90.mp4")"
  # 不用 csv=p=0：ffmpeg 6.x 对多字段 stream 查询会附带尾部逗号（"640,360,"），
  # 导致 4.x 通过的字符串比较在 CI 失败。default+nk 逐行输出跨版本稳定，再拼回 W,H。
  wh="$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of default=nw=1:nk=1 "$WORK/n14.mp4" 2>/dev/null | paste -sd, -)"
  vcnt="$(ffprobe -v error -select_streams v -show_entries stream=index -of csv=p=0 "$WORK/n14.mp4" 2>/dev/null | grep -c '[0-9]')"
  orot="$(rot_of "$WORK/n14.mp4")"
  ffmpeg -v error -noautorotate -i "$WORK/n14.mp4" -frames:v 1 \
    -f rawvideo -pix_fmt rgb24 pipe:1 > "$WORK/n14.raw" 2>/dev/null
  orient="$(python3 - "$WORK/n14.raw" <<'PYEOF'
import sys
data = open(sys.argv[1], 'rb').read()
if len(data) != 640 * 360 * 3:
    print(f'size-mismatch({len(data)})'); raise SystemExit
w, h = 640, 360
def mean(x0, x1):
    n = rs = bs = 0
    for y in range(0, h, 4):
        for x in range(x0, x1, 4):
            o = (y * w + x) * 3
            rs += data[o]; bs += data[o + 2]; n += 1
    return rs / n, bs / n
lr, lb = mean(0, w // 2)
rr, rb = mean(w // 2, w)
verdict = 'ok' if (lr - rr > 60 and rb - lb > 60) else 'sideways-or-garbled'
print(f'left(R={lr:.0f},B={lb:.0f}) right(R={rr:.0f},B={rb:.0f}) {verdict}')
PYEOF
)"
  # 旋转值断言自洽（orot == srot）：-display_rotation（6.x）与 metadata
  # rotate=（4.x/5.x）对 ffprobe 读数等效但语义来源不同，不写死角度值。
  if [ "$wh" = "640,360" ] && [ "$orot" = "$srot" ] && [ "${srot:-0}" != "0" ] && [ "${vcnt:-0}" = "1" ] && echo "$orient" | grep -q ' ok$'; then
    ok_line N14 "旋转画面方向未转置未错乱（$wh rot=$orot vstreams=$vcnt $orient）"
  else
    echo "wh=$wh rot=$orot vstreams=$vcnt orient=$orient" > "$WORK/check_N14.log"
    fail_line N14 "旋转画面方向" "$WORK/check_N14.log"
  fi
else
  fail_line N14 "旋转画面方向 run" "$WORK/run_N14.log"
fi

# N15 分数帧率画面级契约：帧号编码样本（30000/1001）超分后逐帧全序列对号。
# N02 只验 fps 数值，R 系列只验首末帧号——中间帧被 dup/drop/重排时两者都
# 可能假通过；逐帧比对锁死"每一帧都是正确的源帧、无重采样副作用"。
if run_up N15 "$SAMPLES/sample_film_frames.mp4" "$WORK/n15.mp4"; then
  fps="$(ffprobe -v error -show_entries stream=r_frame_rate -print_format csv=p=0 "$WORK/n15.mp4" 2>/dev/null | head -1)"
  frames="$(ffprobe -v error -select_streams v:0 -count_frames -show_entries stream=nb_read_frames -of default=nw=1:nk=1 "$WORK/n15.mp4" 2>/dev/null)"
  seqok="$(python3 - "$WORK/n15.mp4" <<'PYEOF'
import os, subprocess, sys, tempfile

BITS, BLOCK, GAP, X0, Y0 = 12, 8, 2, 8, 8

def read_ppm(path):
    data = open(path, "rb").read()
    pos = 2
    vals = []
    while len(vals) < 3:
        while data[pos:pos+1].isspace():
            pos += 1
        if data[pos:pos+1] == b"#":
            while data[pos:pos+1] not in (b"", b"\n"):
                pos += 1
            continue
        start = pos
        while not data[pos:pos+1].isspace():
            pos += 1
        vals.append(data[start:pos])
    pos += 1
    w, h = int(vals[0]), int(vals[1])
    return w, h, data[pos:pos + w*h*3]

def frame_id(path):
    w, h, px = read_ppm(path)
    val = 0
    for b in range(BITS):
        cx = 2 * (X0 + b * (BLOCK + GAP)) + BLOCK
        cy = 2 * Y0 + BLOCK
        if px[(cy * w + cx) * 3] > 127:
            val |= 1 << b
    return val

video = sys.argv[1]
with tempfile.TemporaryDirectory() as tmp:
    subprocess.run(["ffmpeg", "-v", "error", "-i", video, "-vsync", "0",
                    "-f", "image2", "-c:v", "ppm",
                    os.path.join(tmp, "f_%06d.ppm")], check=True)
    files = sorted(f for f in os.listdir(tmp) if f.endswith(".ppm"))
    got = [frame_id(os.path.join(tmp, f)) for f in files]
expect = list(range(30))
if got == expect:
    print("ok")
else:
    print("mismatch got=%s..len=%d" % (got[:8], len(got)))
PYEOF
)"
  if [ "$fps" = "30000/1001" ] && [ "$frames" = "30" ] && [ "$seqok" = "ok" ]; then
    ok_line N15 "分数帧率帧号逐帧对号（fps=$fps frames=$frames $seqok）"
  else
    echo "fps=$fps frames=$frames seq=$seqok" > "$WORK/check_N15.log"
    fail_line N15 "分数帧率帧号逐帧对号" "$WORK/check_N15.log"
  fi
else
  fail_line N15 "分数帧率帧号逐帧对号 run" "$WORK/run_N15.log"
fi

# ----------------------------------------------------------------- summary --
echo "---------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mNATIVE: PASS  (%d/%d cases: 原生视频路径关键属性保持自检全部通过)\033[0m\n' "$PASSED" "$TOTAL"
  exit 0
fi
printf '\033[31mNATIVE: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
echo "  re-run with KEEP=1 to inspect logs under the kept workdir"
exit 1
