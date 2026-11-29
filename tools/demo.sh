#!/usr/bin/env bash
# moonVSR 试运行脚本：自动生成合成视频，跑「双线性 / 双三次 / moonVSR」三方对比
#
#   tools/demo.sh            # 默认 320x180 -> 640x360，2 倍
#   tools/demo.sh 4          # 指定 4 倍
set -euo pipefail

SCALE="${1:-2}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${MOONVSR_BIN:-$ROOT/_build/native/release/build/cmd/main/main.exe}"
[ -x "$BIN" ] || BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"

command -v ffmpeg >/dev/null || { echo "需要 ffmpeg" >&2; exit 1; }
if [ ! -x "$BIN" ]; then
  echo "[build] moon build --target native --release"
  (cd "$ROOT" && moon build --target native --release)
  BIN="$ROOT/_build/native/release/build/cmd/main/main.exe"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK"/{gt,lr,bil,bic,ours,ours0}
SRC_W=$((640 / SCALE))
SRC_H=$((360 / SCALE))

echo "[1/5] 生成 640x360 原始帧序列 ..."
ffmpeg -v error -y -f lavfi -i "testsrc2=size=640x360:rate=30" -t 1 \
  -pix_fmt rgb24 "$WORK/gt/frame_%06d.ppm"

echo "[2/5] 降采样到 ${SRC_W}x${SRC_H} 作为低清输入 ..."
ffmpeg -v error -y -i "$WORK/gt/frame_%06d.ppm" \
  -vf "scale=${SRC_W}:${SRC_H}:flags=lanczos" -pix_fmt rgb24 "$WORK/lr/frame_%06d.ppm"

echo "[3/5] 传统缩放对照组（双线性 / 双三次）..."
ffmpeg -v error -y -i "$WORK/lr/frame_%06d.ppm" -vf "scale=640:360:flags=bilinear" \
  -pix_fmt rgb24 "$WORK/bil/frame_%06d.ppm"
ffmpeg -v error -y -i "$WORK/lr/frame_%06d.ppm" -vf "scale=640:360:flags=bicubic" \
  -pix_fmt rgb24 "$WORK/bic/frame_%06d.ppm"

echo "[4/5] moonVSR GPU 超分（${SCALE}x，Lanczos3 + 边缘锐化）..."
"$BIN" probe
"$BIN" upscale --in-dir "$WORK/lr" --out-dir "$WORK/ours" \
  --scale "$SCALE" --sharpen 0.6 --temporal 0.0 | tail -1
"$BIN" upscale --in-dir "$WORK/lr" --out-dir "$WORK/ours0" \
  --scale "$SCALE" --sharpen 0.0 --temporal 0.0 | tail -1

echo "[5/5] 计算 PSNR / SSIM（对比 640x360 原始帧）..."
metric() {
  local dir="$1"
  local ps
  local ss
  ps="$(ffmpeg -hide_banner -i "$dir/frame_%06d.ppm" -i "$WORK/gt/frame_%06d.ppm" \
    -lavfi psnr -f null - 2>&1 | grep -o 'average:[0-9.]*' | head -1)"
  ss="$(ffmpeg -hide_banner -i "$dir/frame_%06d.ppm" -i "$WORK/gt/frame_%06d.ppm" \
    -lavfi ssim -f null - 2>&1 | grep -o 'All:[0-9.]*' | head -1)"
  echo "PSNR $ps  SSIM $ss"
}
printf '  %-10s %s\n' "双线性" "$(metric "$WORK/bil")"
printf '  %-10s %s\n' "双三次" "$(metric "$WORK/bic")"
printf '  %-10s %s\n' "moonVSR" "$(metric "$WORK/ours")"
printf '  %-10s %s\n' "moonVSR(纯Lanczos)" "$(metric "$WORK/ours0")"

OUT="${OUT:-$ROOT/demos/release_demo_${SCALE}x.mp4}"
mkdir -p "$(dirname "$OUT")"
ffmpeg -v error -y -framerate 30 -i "$WORK/ours/frame_%06d.ppm" \
  -c:v libx264 -crf 18 -pix_fmt yuv420p "$OUT"
echo "示例视频: $OUT"