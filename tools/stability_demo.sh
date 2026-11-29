#!/usr/bin/env bash
# FR-16 主观样例：时域稳定性开关（anti-flicker off vs on）可对比输出
#
# 生成带帧间亮度抖动 + 噪声闪烁 + 运动的合成序列，分别以开关关闭/开启超分：
#   demos/release_demo_stability_off.mp4      anti-flicker off（temporal=0，闪烁保留）
#   demos/release_demo_stability_on.mp4       anti-flicker on（temporal=0.35 window=5，帧间平滑）
#   demos/release_demo_stability_compare.mp4  并排对比（左 off / 右 on）
#
# 同时打印帧间 MAD 闪烁度量（相邻帧平均绝对差），on 应显著低于 off：
# 运动贡献两组相同，MAD 差值即时域稳定的闪烁抑制效果。
#
# usage: tools/stability_demo.sh     # mp4 输出到 demos/（已 gitignore）
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERIFY_FLICKER="$ROOT/tools/lib/verify_flicker.py"
BIN="${MOONVSR_BIN:-$ROOT/_build/native/release/build/cmd/main/main.exe}"
if [ ! -x "$BIN" ]; then
  BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"
fi
if [ ! -x "$BIN" ]; then
  echo "moonVSR binary not found. Run: moon build --target native --release" >&2
  exit 1
fi

command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
IN="$WORK/in"
mkdir -p "$IN"

gen_flicker_ppm() { # dir w h n（亮度抖动 + 噪声 + 运动，确定性可复现）
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import os
import random
import sys

out, W, H, N = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
os.makedirs(out, exist_ok=True)
JITTER = [0, -18, 16, -14, 18, -12, 16, -10]
for i in range(N):
    rnd = random.Random(4321 + i * 97)
    flick = JITTER[i % len(JITTER)]
    buf = bytearray()
    for y in range(H):
        for x in range(W):
            noise = rnd.randint(-25, 25)
            r = min(255, max(0, (x * 3 + i * 12) % 256 + flick + noise))
            g = min(255, max(0, (y * 7 + i * 6) % 256 + flick + noise))
            b = min(255, max(0, 128 + ((x // 8 + y // 8 + i) % 2) * 60 + flick + noise))
            buf += bytes((r, g, b))
    with open(os.path.join(out, f"frame_{i:06d}.ppm"), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(buf))
PYEOF
}

gen_flicker_ppm "$IN" 160 90 8
echo "[1/3] super-resolving with anti-flicker off (temporal=0) ..."
"$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_off" --scale 2 --anti-flicker off --quiet
echo "[2/3] super-resolving with anti-flicker on (temporal=0.6 window=7) ..."
"$BIN" upscale --in-dir "$IN" --out-dir "$WORK/out_on" --scale 2 --anti-flicker on --temporal 0.6 --window 7 --quiet

echo "[3/3] flicker metric (frame-to-frame mean MAD) ..."
if detail="$(python3 "$VERIFY_FLICKER" "$WORK/out_on" "$WORK/out_off" 2>&1)"; then
  echo "metric : $detail"
else
  echo "metric : $detail"
  echo "FAIL: anti-flicker on did not reduce inter-frame flicker" >&2
  exit 1
fi

mkdir -p "$ROOT/demos"
ffmpeg -v error -y -framerate 30 -i "$WORK/out_off/frame_%06d.ppm" \
  -c:v libx264 -crf 18 -pix_fmt yuv420p "$ROOT/demos/release_demo_stability_off.mp4"
ffmpeg -v error -y -framerate 30 -i "$WORK/out_on/frame_%06d.ppm" \
  -c:v libx264 -crf 18 -pix_fmt yuv420p "$ROOT/demos/release_demo_stability_on.mp4"
ffmpeg -v error -y \
  -framerate 30 -i "$WORK/out_off/frame_%06d.ppm" \
  -framerate 30 -i "$WORK/out_on/frame_%06d.ppm" \
  -filter_complex "[0:v][1:v]hstack=inputs=2" \
  -c:v libx264 -crf 18 -pix_fmt yuv420p "$ROOT/demos/release_demo_stability_compare.mp4"

echo "samples (see demos/):"
echo "  left  = anti-flicker off  (temporal=0, flicker preserved)"
echo "  right = anti-flicker on   (temporal=0.6 window=7, stabilized)"
echo "  demos/release_demo_stability_compare.mp4"
echo "FR-16 demo: PASS"
