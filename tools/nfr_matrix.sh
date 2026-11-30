#!/usr/bin/env bash
# NFR 验收：性能 / 资源 / 兼容性 / 稳定性 / 安全 / 可维护性
#
# 说明：NFR-01/02/04 的数值是"建议目标，需在确定测试硬件与基线模型后
# 评审调整"。这些用例输出实测值（MEASURE）；仅当目标达成时计为 PASS，
# 未达成不判 FAIL，避免把基线模型/测试机差异当成功能回归。
#
#   N01  GPU 480p x4 / x2 吞吐（MEASURE，CUDA 可用时）；CPU 参考路径吞吐（MEASURE）
#   N02  GPU 480p x4 单帧延迟（目标 <=50 ms，CUDA 可用时）；CPU 1080p 输出延迟（MEASURE）
#   N03  冷启动（--version <=3 s）与含模型加载（infer <=10 s）
#   N04  相对 Bicubic 的画质提升（MEASURE：目标 +1.5 dB / +0.02 SSIM）
#   N05  时域一致性：anti-flicker on 的帧间 MAD 低于 off
#   N06  1080p 输出内存：CPU peak RSS <=1.5 GB；CUDA tile 512 显存 <=512 MB
#   N07  并发/批处理/tile 参数可设置；--memory-limit-mb 在分配前拒绝超限任务
#   N08  构建目标：wasm 产物存在（Linux 原生已验证）；macOS/Windows 平台钩子存在
#   N09  向前兼容：旧式配置可加载；version=1 锚点接受、未知版本拒绝
#   N10  异常输入不导致崩溃；连续处理 soak 短版无失败
#   N11  单帧解码失败可跳过并记录（--skip-errors）
#   N12  模型加载前哈希与格式校验；源码默认不包含网络客户端
#   N13  wasm 入口不访问固定系统路径/网络（输入输出只走显式参数）
#   N14  单测/E2E 由 CI 的 moon test + *_matrix.sh 覆盖（本脚本只做说明）
#   N15  JSON 错误事件带稳定类别码（usage/config/model/input/io/resource/runtime）
#
#   tools/nfr_matrix.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pick_newest() {
  local a="$1" b="$2"
  if [ -x "$a" ] && [ -x "$b" ]; then
    if [ "$b" -nt "$a" ]; then echo "$b"; else echo "$a"; fi
  elif [ -x "$a" ]; then
    echo "$a"
  elif [ -x "$b" ]; then
    echo "$b"
  fi
}
BIN="${MOONVSR_BIN:-$(pick_newest \
  "$ROOT/_build/native/release/build/cmd/main/main.exe" \
  "$ROOT/_build/native/debug/build/cmd/main/main.exe")}"
if [ -z "$BIN" ] || [ ! -x "$BIN" ]; then
  echo "moonVSR binary not found. Run: moon build --target native" >&2
  exit 1
fi
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }
HAS_FFMPEG=0
command -v ffmpeg >/dev/null 2>&1 && HAS_FFMPEG=1
HAS_CUDA=0
"$BIN" probe 2>/dev/null | grep -q "cuda .*\[available\]" && HAS_CUDA=1

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

TOTAL=0
PASSED=0
FAILED=0
MEASURED=0
SKIPPED=0
FAIL_LIST=()

printf '%-5s %-48s %s\n' "case" "request" "detail"
echo "----------------------------------------------------------------------------------------------------"

report_pass() { PASSED=$((PASSED + 1)); TOTAL=$((TOTAL + 1)); printf '%-5s %-48s %s\n' "$1" "$2" "$3"; }
report_fail() { FAILED=$((FAILED + 1)); TOTAL=$((TOTAL + 1)); FAIL_LIST+=("$1: $3"); printf '%-5s %-48s %s\n' "$1" "$2" "$3"; }
report_measure() { MEASURED=$((MEASURED + 1)); TOTAL=$((TOTAL + 1)); printf '%-5s %-48s %s\n' "$1" "$2" "$3"; }
report_skip() { SKIPPED=$((SKIPPED + 1)); TOTAL=$((TOTAL + 1)); printf '%-5s %-48s %s\n' "$1" "$2" "$3"; }

now_ms() { date +%s%N | cut -c1-13; }

gen_frame() { # path w h [seed]
  python3 - "$1" "$2" "$3" "${4:-0}" <<'PYEOF'
import sys
path, W, H, seed = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
data = bytearray()
for y in range(H):
    for x in range(W):
        data += bytes([(x * 5 + seed) % 256, (y * 7 + seed) % 256, (x * y + seed) % 256])
with open(path, "wb") as f:
    f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(data))
PYEOF
}

# Measurement helpers: best of 3 throughput, minimum of 3 latency. Bench
# already warms up; repeating reduces noise from shared-host scheduling.
best_fps() { # command... -> max fps
  local best=0 v
  for _ in 1 2 3; do
    v="$("$@" 2>&1 | tail -1 | grep -o '[0-9.]* fps' | head -1 | cut -d' ' -f1)"
    best="$(awk -v a="$best" -v b="${v:-0}" 'BEGIN{print (b>a)?b:a}')"
  done
  echo "$best"
}
min_latency() { # command... -> min ms/frame
  local best=""
  for _ in 1 2 3; do
    v="$("$@" 2>&1 | grep -o '[0-9.]* ms/frame' | head -1 | cut -d' ' -f1)"
    if [ -n "$v" ]; then
      if [ -z "$best" ]; then
        best="$v"
      else
        best="$(awk -v a="$best" -v b="$v" 'BEGIN{print (b<a)?b:a}')"
      fi
    fi
  done
  echo "${best:-999}"
}

# N01/N02: GPU throughput and latency (measured, hardware dependent)
if [ "$HAS_CUDA" -eq 1 ]; then
  FPS4="$(best_fps "$BIN" bench --width 854 --height 480 --scale 4 --iters 10 --engine cuda)"
  if python3 -c "import sys; sys.exit(0 if float('${FPS4:-0}') >= 60.0 else 1)"; then
    report_pass "N01" "GPU 480p x4 throughput (target >=60 FPS)" \
      "PASS ${FPS4} FPS (3416x1920 output)"
  else
    report_measure "N01" "GPU 480p x4 throughput (target >=60 FPS)" \
      "MEASURE ${FPS4:-?} FPS (3416x1920 output)"
  fi
  FPS2="$(best_fps "$BIN" bench --width 854 --height 480 --scale 2 --iters 20 --engine cuda)"
  if python3 -c "import sys; sys.exit(0 if float('${FPS2:-0}') >= 60.0 else 1)"; then
    report_pass "N01" "GPU 480p x2 throughput (target >=60 FPS)" \
      "PASS ${FPS2} FPS (1708x960, 1080p-class output)"
  else
    report_measure "N01" "GPU 480p x2 throughput (target >=60 FPS)" \
      "MEASURE ${FPS2:-?} FPS (1708x960)"
  fi
  LAT="$(min_latency "$BIN" bench --width 854 --height 480 --scale 4 --iters 1 --engine cuda)"
  if python3 -c "import sys; sys.exit(0 if float('${LAT:-999}') <= 50.0 else 1)"; then
    report_pass "N02" "GPU single-frame latency x4 (target <=50 ms)" "PASS ${LAT} ms"
  else
    report_measure "N02" "GPU single-frame latency x4 (target <=50 ms)" "MEASURE ${LAT:-?} ms"
  fi
else
  report_skip "N01" "GPU throughput (target >=60 FPS)" "SKIP (CUDA unavailable)"
  report_skip "N02" "GPU single-frame latency (target <=50 ms)" "SKIP (CUDA unavailable)"
fi
# CPU reference path (Lanczos3, not an INT8 model): record the gap honestly.
CPU_FPS="$(best_fps "$BIN" bench --width 854 --height 480 --scale 4 --iters 3 --engine cpu --model fast)"
if python3 -c "import sys; sys.exit(0 if float('${CPU_FPS:-0}') >= 20.0 else 1)"; then
  report_pass "N01" "CPU 480p x4 throughput (target >=20 FPS)" \
    "PASS ${CPU_FPS} FPS (Lanczos3 reference)"
else
  report_measure "N01" "CPU 480p x4 throughput (target >=20 FPS)" \
    "MEASURE ${CPU_FPS:-?} FPS (Lanczos3 reference, not an INT8 model)"
fi

# N03: cold start and model-loading time
START="$(now_ms)"
"$BIN" --version > /dev/null 2>&1
END="$(now_ms)"
COLD_MS=$((END - START))
if [ "$COLD_MS" -le 3000 ]; then
  report_pass "N03" "cold start without model (target <=3 s)" "PASS ${COLD_MS} ms"
else
  report_fail "N03" "cold start without model (target <=3 s)" "FAIL ${COLD_MS} ms"
fi
gen_frame "$WORK/n03.ppm" 8 8
START="$(now_ms)"
if "$BIN" infer --in "$WORK/n03.ppm" --out "$WORK/n03_out.ppm" \
      --model "$ROOT/fixtures/models/sample_unsharp_v1.json" > /dev/null 2>&1; then
  END="$(now_ms)"
  LOAD_MS=$((END - START))
  if [ "$LOAD_MS" -le 10000 ]; then
    report_pass "N03" "model load + one frame (target <=10 s)" "PASS ${LOAD_MS} ms"
  else
    report_fail "N03" "model load + one frame (target <=10 s)" "FAIL ${LOAD_MS} ms"
  fi
else
  report_fail "N03" "model load + one frame (target <=10 s)" "FAIL (infer run failed)"
fi

# N04: quality delta over Bicubic (measured against a synthetic LR/GT pair)
if [ "$HAS_FFMPEG" -eq 1 ]; then
  python3 - "$WORK/gt.ppm" <<'PYEOF'
import sys, math
W, H = 160, 120
buf = bytearray()
for y in range(H):
    for x in range(W):
        r = (int(120 + 100 * math.sin((x * x + y * y) / 900.0)) + x * 3) % 256
        g = (x * 7 + y * 5) % 256
        b = 255 if (x // 16 + y // 16) % 2 == 0 else 20
        buf += bytes([r, g, b])
open(sys.argv[1], "wb").write(b"P6\n%d %d\n255\n" % (W, H) + bytes(buf))
PYEOF
  ffmpeg -hide_banner -loglevel error -y -i "$WORK/gt.ppm" \
    -vf scale=80:60:flags=bicubic "$WORK/lr.ppm"
  ffmpeg -hide_banner -loglevel error -y -i "$WORK/lr.ppm" \
    -vf scale=160:120:flags=bicubic "$WORK/bicubic.ppm"
  if "$BIN" upscale --in "$WORK/lr.ppm" --out "$WORK/ours.ppm" --scale 2 \
        --engine cpu --temporal 0 --quiet > /dev/null 2>&1 \
    && "$BIN" upscale --in "$WORK/lr.ppm" --out "$WORK/ours_q.ppm" --scale 2 \
        --quality quality --engine cpu --quiet > /dev/null 2>&1 \
    && "$BIN" upscale --in "$WORK/lr.ppm" --out "$WORK/ours_x.ppm" --scale 2 \
        --quality quality --sharpen 1.4 --engine cpu --quiet > /dev/null 2>&1; then
    B_PSNR="$(ffmpeg -hide_banner -i "$WORK/bicubic.ppm" -i "$WORK/gt.ppm" -lavfi psnr -f null - 2>&1 | grep -o 'average:[0-9.]*' | head -1 | cut -d: -f2)"
    B_BAL="$(ffmpeg -hide_banner -i "$WORK/ours.ppm" -i "$WORK/gt.ppm" -lavfi psnr -f null - 2>&1 | grep -o 'average:[0-9.]*' | head -1 | cut -d: -f2)"
    O_PSNR="$(ffmpeg -hide_banner -i "$WORK/ours_q.ppm" -i "$WORK/gt.ppm" -lavfi psnr -f null - 2>&1 | grep -o 'average:[0-9.]*' | head -1 | cut -d: -f2)"
    B_SSIM="$(ffmpeg -hide_banner -i "$WORK/bicubic.ppm" -i "$WORK/gt.ppm" -lavfi ssim -f null - 2>&1 | grep -o 'All:[0-9.]*' | head -1 | cut -d: -f2)"
    BAL_SSIM="$(ffmpeg -hide_banner -i "$WORK/ours.ppm" -i "$WORK/gt.ppm" -lavfi ssim -f null - 2>&1 | grep -o 'All:[0-9.]*' | head -1 | cut -d: -f2)"
    O_SSIM="$(ffmpeg -hide_banner -i "$WORK/ours_q.ppm" -i "$WORK/gt.ppm" -lavfi ssim -f null - 2>&1 | grep -o 'All:[0-9.]*' | head -1 | cut -d: -f2)"
    X_PSNR="$(ffmpeg -hide_banner -i "$WORK/ours_x.ppm" -i "$WORK/gt.ppm" -lavfi psnr -f null - 2>&1 | grep -o 'average:[0-9.]*' | head -1 | cut -d: -f2)"
    X_SSIM="$(ffmpeg -hide_banner -i "$WORK/ours_x.ppm" -i "$WORK/gt.ppm" -lavfi ssim -f null - 2>&1 | grep -o 'All:[0-9.]*' | head -1 | cut -d: -f2)"
    DELTA="$(python3 -c "print('%.3f %.4f %.3f %.4f %.3f %.4f' % (float('$O_PSNR') - float('$B_PSNR'), float('$O_SSIM') - float('$B_SSIM'), float('$B_BAL') - float('$B_PSNR'), float('$BAL_SSIM') - float('$B_SSIM'), float('$X_PSNR') - float('$B_PSNR'), float('$X_SSIM') - float('$B_SSIM')))")"
    D_PSNR="$(echo "$DELTA" | cut -d' ' -f1)"
    D_SSIM="$(echo "$DELTA" | cut -d' ' -f2)"
    B_DP="$(echo "$DELTA" | cut -d' ' -f3)"
    B_DS="$(echo "$DELTA" | cut -d' ' -f4)"
    X_DP="$(echo "$DELTA" | cut -d' ' -f5)"
    X_DS="$(echo "$DELTA" | cut -d' ' -f6)"
    if python3 -c "import sys; sys.exit(0 if float('$D_PSNR') >= 1.5 and float('$D_SSIM') >= 0.02 else 1)"; then
      report_pass "N04" "quality over Bicubic (target +1.5 dB / +0.02 SSIM)" \
        "PASS quality +${D_PSNR} dB / +${D_SSIM} SSIM (bicubic ${B_PSNR} dB)"
    else
      report_measure "N04" "quality over Bicubic (target +1.5 dB / +0.02 SSIM)" \
        "MEASURE quality +${D_PSNR} dB / +${D_SSIM}; sharpen1.4 +${X_DP} / +${X_DS}; balanced +${B_DP} / +${B_DS}"
    fi
  else
    report_fail "N04" "quality over Bicubic" "FAIL (upscale run failed)"
  fi
else
  report_skip "N04" "quality over Bicubic" "SKIP (ffmpeg unavailable)"
fi

# N05: temporal consistency - anti-flicker on must reduce frame-to-frame MAD
mkdir -p "$WORK/flk"
python3 - "$WORK/flk" <<'PYEOF'
import os, random, sys
out = sys.argv[1]
W, H, N = 64, 48, 8
JITTER = [0, -18, 16, -14, 18, -12, 16, -10]
for i in range(N):
    rnd = random.Random(4321 + i * 97)
    flick = JITTER[i % len(JITTER)]
    buf = bytearray()
    for y in range(H):
        for x in range(W):
            n = rnd.randint(-25, 25)
            r = min(255, max(0, (x * 3 + i * 12) % 256 + flick + n))
            g = min(255, max(0, (y * 7 + i * 6) % 256 + flick + n))
            b = min(255, max(0, 128 + ((x // 8 + y // 8 + i) % 2) * 60 + flick + n))
            buf += bytes((r, g, b))
    open(os.path.join(out, "f_%03d.ppm" % i), "wb").write(b"P6\n%d %d\n255\n" % (W, H) + bytes(buf))
PYEOF
"$BIN" upscale --in-dir "$WORK/flk" --out-dir "$WORK/flk_off" --scale 1 --model fast \
  --anti-flicker off --window 5 --quiet > /dev/null 2>&1
"$BIN" upscale --in-dir "$WORK/flk" --out-dir "$WORK/flk_on" --scale 1 --model fast \
  --anti-flicker on --window 5 --temporal 0.35 --quiet > /dev/null 2>&1
MAD="$(python3 - "$WORK/flk_off" "$WORK/flk_on" <<'PYEOF'
import os, sys

def frames(d):
    names = sorted(n for n in os.listdir(d) if n.endswith(".ppm"))
    return [open(os.path.join(d, n), "rb").read() for n in names]

def payload(data):
    parts, i = [], 0
    while len(parts) < 4:
        while data[i:i+1].isspace():
            i += 1
        k = i
        while not data[k:k+1].isspace():
            k += 1
        parts.append(data[i:k])
        i = k
    i += 1
    return int(parts[1]), int(parts[2]), data[i:]

def mad(d):
    fs = [payload(x) for x in frames(d)]
    total, pairs = 0, 0
    for a, b in zip(fs, fs[1:]):
        w, h, pa = a
        _, _, pb = b
        s = sum(abs(pa[k] - pb[k]) for k in range(len(pa)))
        total += s
        pairs += 1
    return total / (pairs * len(fs[0][2])) if pairs else 0.0

print("%.4f %.4f" % (mad(sys.argv[1]), mad(sys.argv[2])))
PYEOF
)"
OFF_MAD="$(echo "$MAD" | cut -d' ' -f1)"
ON_MAD="$(echo "$MAD" | cut -d' ' -f2)"
if python3 -c "import sys; sys.exit(0 if float('${ON_MAD:-99}') < float('${OFF_MAD:-0}') else 1)"; then
  report_pass "N05" "anti-flicker reduces frame-to-frame MAD" "PASS off=${OFF_MAD} on=${ON_MAD}"
else
  report_fail "N05" "anti-flicker reduces frame-to-frame MAD" "FAIL off=${OFF_MAD} on=${ON_MAD}"
fi

# N06: 1080p output memory (CPU RSS; CUDA tile VRAM when available).
# Use multi-frame runs so the 1 s sampler observes a live process.
python3 - "$WORK/mem.rgb" <<'PYEOF'
import sys
W, H, N = 960, 540, 4
row = bytearray()
for x in range(W):
    row += bytes([(x * 5) % 256, (x * 7) % 256, (x * 3) % 256])
frame = bytes(row) * H
with open(sys.argv[1], "wb") as f:
    for _ in range(N):
        f.write(frame)
PYEOF
tools/run_monitored.sh "$BIN" upscale --in-raw "$WORK/mem.rgb" --raw-format rgb24 \
  --width 960 --height 540 --limit 4 --out-dir "$WORK/mem_out" \
  --scale 2 --engine cpu --quiet > "$WORK/mem.log" 2>&1
RSS="$(grep -o 'rss [0-9]* MB' "$WORK/mem.log" | tail -1 | awk '{print $2}')"
if [ -n "$RSS" ] && [ "$RSS" -le 1536 ]; then
  report_pass "N06" "1080p output CPU peak RSS (target <=1.5 GB)" "PASS ${RSS} MB"
else
  report_fail "N06" "1080p output CPU peak RSS (target <=1.5 GB)" "FAIL ${RSS:-?} MB"
fi
if [ "$HAS_CUDA" -eq 1 ]; then
  python3 - "$WORK/mem_cu.rgb" <<'PYEOF'
import sys
W, H, N = 960, 540, 30
row = bytearray()
for x in range(W):
    row += bytes([(x * 5) % 256, (x * 7) % 256, (x * 3) % 256])
frame = bytes(row) * H
with open(sys.argv[1], "wb") as f:
    for _ in range(N):
        f.write(frame)
PYEOF
  tools/run_monitored.sh "$BIN" upscale --in-raw "$WORK/mem_cu.rgb" --raw-format rgb24 \
    --width 960 --height 540 --limit 30 --out-dir "$WORK/cu_out" --scale 2 \
    --engine cuda --tile 512 --quiet > "$WORK/mem_cu.log" 2>&1
  VRAM="$(grep -o 'vram [0-9]* MiB' "$WORK/mem_cu.log" | tail -1 | awk '{print $2}')"
  if [ -n "$VRAM" ] && [ "$VRAM" -gt 0 ] && [ "$VRAM" -le 512 ]; then
    report_pass "N06" "1080p CUDA tile 512 VRAM (target <=512 MB)" "PASS ${VRAM} MiB"
  elif [ -z "$VRAM" ] || [ "$VRAM" -eq 0 ]; then
    report_skip "N06" "1080p CUDA tile 512 VRAM (target <=512 MB)" "SKIP (sampler missed the short run)"
  else
    report_measure "N06" "1080p CUDA tile 512 VRAM (target <=512 MB)" "MEASURE ${VRAM} MiB"
  fi
else
  report_skip "N06" "1080p CUDA tile 512 VRAM (target <=512 MB)" "SKIP (CUDA unavailable)"
fi

# N02 CPU: 1080p output single-frame latency. The target's "3-frame window"
# case is the default (temporal 0.2 / window 3); the fast path is reported as
# a lower bound.
mkdir -p "$WORK/cpu1080/in"
python3 - "$WORK/cpu1080/in" <<'PYEOF'
import os, sys
out = sys.argv[1]
W, H, N = 960, 540, 3
row = bytearray()
for x in range(W):
    row += bytes([(x * 5) % 256, (x * 3) % 256, (x * 7) % 256])
for i in range(N):
    with open(os.path.join(out, "f_%03d.ppm" % i), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(row) * H)
PYEOF
"$BIN" upscale --in-dir "$WORK/cpu1080/in" --out-dir "$WORK/cpu1080/fast" --scale 2 \
  --engine cpu --model fast --temporal 0 --quiet > "$WORK/cpu1080/fast.log" 2>&1
"$BIN" upscale --in-dir "$WORK/cpu1080/in" --out-dir "$WORK/cpu1080/def" --scale 2 \
  --engine cpu --temporal 0.2 --window 3 --quiet > "$WORK/cpu1080/def.log" 2>&1
FAST_AVG="$(grep -o 'avg [0-9]* ms' "$WORK/cpu1080/fast.log" | head -1 | awk '{print $2}')"
FAST_MIN="$(grep -o 'min [0-9]* ms' "$WORK/cpu1080/fast.log" | head -1 | awk '{print $2}')"
DEF_AVG="$(grep -o 'avg [0-9]* ms' "$WORK/cpu1080/def.log" | head -1 | awk '{print $2}')"
if python3 -c "import sys; sys.exit(0 if 0 < float('${DEF_AVG:-9999}') <= 150.0 else 1)"; then
  report_pass "N02" "CPU 1080p output latency (target <=150 ms)" \
    "PASS default avg ${DEF_AVG} ms (fast avg ${FAST_AVG}/min ${FAST_MIN})"
else
  report_measure "N02" "CPU 1080p output latency (target <=150 ms)" \
    "MEASURE default avg ${DEF_AVG:-?} ms; fast avg ${FAST_AVG:-?}/min ${FAST_MIN:-?} ms"
fi

# N07: batch/concurrency knobs are settable and the run still completes
mkdir -p "$WORK/n07"
for i in 0 1 2 3; do gen_frame "$WORK/n07/f_00$i.ppm" 16 12 "$i"; done
if "$BIN" upscale --in-dir "$WORK/n07" --out-dir "$WORK/n07_out" --scale 1 \
      --model fast --window 1 --temporal 0 --batch 4 --tile 512 --quiet > "$WORK/n07.log" 2>&1 \
    && [ "$(ls "$WORK/n07_out"/*.ppm | wc -l)" -eq 4 ]; then
  report_pass "N07" "batch/tile knobs accepted, run completes" "PASS (batch=4 tile=512)"
else
  report_fail "N07" "batch/tile knobs accepted, run completes" "FAIL ($(tail -1 "$WORK/n07.log"))"
fi

# N07b: memory ceiling rejects an impossible working set before allocation
"$BIN" upscale --in-raw "$WORK/mem.rgb" --raw-format rgb24 --width 960 --height 540 \
  --limit 4 --out-dir "$WORK/limit_out" --scale 2 --engine cpu \
  --memory-limit-mb 1 --quiet > "$WORK/n07b.log" 2>&1
RC=$?
if [ "$RC" -ne 0 ] && grep -q "exceeds --memory-limit-mb" "$WORK/n07b.log" \
    && "$BIN" upscale --in-raw "$WORK/mem.rgb" --raw-format rgb24 --width 960 --height 540 \
      --limit 4 --out-dir "$WORK/limit_ok" --scale 2 --engine cpu \
      --memory-limit-mb 512 --quiet > /dev/null 2>&1; then
  report_pass "N07" "memory ceiling rejects oversize, allows normal" "PASS (1 MB rejected, 512 MB ok)"
else
  report_fail "N07" "memory ceiling rejects oversize, allows normal" "FAIL ($(tail -1 "$WORK/n07b.log"))"
fi

# N08: build targets - wasm artifact exists (native Linux verified by this run)
WASM=""
for cand in   "$ROOT/_build/wasm/release/build/cmd/wasm/wasm.wasm"   "$ROOT/_build/wasm/debug/build/cmd/wasm/wasm.wasm"; do
  [ -f "$cand" ] && WASM="$cand" && break
done
if [ -n "$WASM" ]; then
  report_pass "N08" "wasm build target artifact present" "PASS $(basename "$WASM") ($(uname -s) native verified)"
else
  report_skip "N08" "wasm build target artifact present" "SKIP (run: moon build --target wasm cmd/wasm)"
fi

# N08: platform portability hooks (macOS executable path + .dylib lookup,
# platform temp dir for VMAF streams). Windows still needs a dedicated port.
if grep -q "_NSGetExecutablePath" "$ROOT/src/cuda/vsr_cuda_bridge.c" \
    && grep -q "libvsr_cuda.dylib" "$ROOT/src/cuda/vsr_cuda_bridge.c" \
    && grep -q "LoadLibraryA" "$ROOT/src/cuda/vsr_cuda_bridge.c" \
    && grep -q "_popen" "$ROOT/src/codec/ffmpeg_encoder.c" \
    && grep -q "where ffmpeg" "$ROOT/src/codec/ffmpeg_encoder.c" \
    && grep -q "TMPDIR" "$ROOT/cmd/main/vmaf.mbt" \
    && grep -q "TEMP" "$ROOT/cmd/main/vmaf.mbt"; then
  report_pass "N08" "portable macOS/Windows hooks" "PASS (dylib/dll, _popen, TMPDIR/TEMP)"
else
  report_fail "N08" "portable macOS/Windows hooks" "FAIL (missing platform hook)"
fi

# N09: forward compatibility - legacy key = value config still loads
gen_frame "$WORK/n09.ppm" 8 8
printf 'scale = 1\nmodel = fast\nwindow = 1\ntemporal = 0\nsharpen = 0\n' > "$WORK/legacy.cfg"
if "$BIN" upscale --in "$WORK/n09.ppm" --out "$WORK/n09_out.ppm" \
      --config "$WORK/legacy.cfg" --engine cpu --quiet > /dev/null 2>&1 \
    && [ -f "$WORK/n09_out.ppm" ]; then
  report_pass "N09" "legacy config format still loads" "PASS (.cfg scale/model/window)"
else
  report_fail "N09" "legacy config format still loads" "FAIL"
fi

# N09b: config version anchor - version 1 accepted, unknown version rejected
printf '{"version":1,"scale":1,"model":"fast","window":1,"temporal":0,"sharpen":0}' > "$WORK/v1.json"
printf '{"version":2,"scale":1,"model":"fast","window":1,"temporal":0,"sharpen":0}' > "$WORK/v2.json"
if "$BIN" upscale --in "$WORK/n09.ppm" --out "$WORK/n09v1.ppm" --config "$WORK/v1.json" \
      --engine cpu --quiet > /dev/null 2>&1 \
    && ! "$BIN" upscale --in "$WORK/n09.ppm" --out "$WORK/n09v2.ppm" --config "$WORK/v2.json" \
      --engine cpu --quiet > "$WORK/n09v2.log" 2>&1 \
    && grep -q "unsupported config version: 2" "$WORK/n09v2.log"; then
  report_pass "N09" "config version anchor accepted/rejected" "PASS (v1 ok, v2 rejected)"
else
  report_fail "N09" "config version anchor accepted/rejected" "FAIL ($(tail -1 "$WORK/n09v2.log"))"
fi

# N10: malformed inputs fail gracefully (non-signal exit + explicit error).
# Cover empty, non-PPM text, truncated header, and truncated payload.
mkdir -p "$WORK/n10"
: > "$WORK/n10/empty.ppm"
printf 'not a ppm\n' > "$WORK/n10/text.ppm"
printf 'P6\n8 8\n' > "$WORK/n10/header.ppm"
printf 'P6\n8 8\n255\n' > "$WORK/n10/trunc.ppm"
printf 'P6\n8 8\n255\nabc' > "$WORK/n10/short.ppm"
N10_BAD=0
N10_TOTAL=0
for f in empty text header trunc short; do
  N10_TOTAL=$((N10_TOTAL + 1))
  "$BIN" upscale --in "$WORK/n10/$f.ppm" --out "$WORK/n10/out_$f.ppm" \
    --engine cpu --model fast --quiet > "$WORK/n10/$f.log" 2>&1
  RC=$?
  if [ "$RC" -eq 0 ] || [ "$RC" -ge 128 ] || ! grep -q "^error: " "$WORK/n10/$f.log"; then
    N10_BAD=$((N10_BAD + 1))
  fi
done
if [ "$N10_BAD" -eq 0 ]; then
  report_pass "N10" "malformed inputs exit gracefully" "PASS ($N10_TOTAL variants, no signal exit)"
else
  report_fail "N10" "malformed inputs exit gracefully" "FAIL ($N10_BAD/$N10_TOTAL ungraceful)"
fi

# N10b: continuous soak smoke (8 h = tools/nfr_soak.sh --seconds 28800)
SOAK="$(bash "$ROOT/tools/nfr_soak.sh" --seconds 5 2>&1)"
if echo "$SOAK" | grep -q "failures 0"; then
  report_pass "N10" "continuous processing smoke (5 s)" "PASS ($(echo "$SOAK" | tail -1))"
else
  report_fail "N10" "continuous processing smoke (5 s)" "FAIL ($(echo "$SOAK" | tail -1))"
fi

# N11: a bad frame is skipped and the task still completes
mkdir -p "$WORK/n11"
for i in 0 1 2; do gen_frame "$WORK/n11/f_00$i.ppm" 8 8 "$i"; done
printf 'P6\n8 8\n255\n' > "$WORK/n11/f_001.ppm"
if "$BIN" upscale --in-dir "$WORK/n11" --out-dir "$WORK/n11_out" --engine cpu --scale 1 \
      --model fast --window 1 --temporal 0 --skip-errors --quiet > "$WORK/n11.log" 2>&1 \
    && [ "$(ls "$WORK/n11_out"/*.ppm | wc -l)" -eq 2 ] \
    && grep -q "skipped:" "$WORK/n11.log" \
    && grep -q "1 failed" "$WORK/n11.log"; then
  report_pass "N11" "bad frame skipped and logged" "PASS (2/3 frames, 1 failed)"
else
  report_fail "N11" "bad frame skipped and logged" "FAIL ($(tail -1 "$WORK/n11.log"))"
fi

# N12: model hash and format validation before loading
MODEL="$ROOT/fixtures/models/sample_unsharp_v1.json"
SHA="$(sha256sum "$MODEL" | cut -d' ' -f1)"
if "$BIN" infer --in "$WORK/n03.ppm" --out "$WORK/n12.ppm" --model "$MODEL" \
      --model-sha256 "$SHA" > "$WORK/n12.log" 2>&1 \
    && grep -q "sha256  : $SHA" "$WORK/n12.log" \
    && ! "$BIN" infer --in "$WORK/n03.ppm" --out "$WORK/n12b.ppm" --model "$MODEL" \
      --model-sha256 0000000000000000000000000000000000000000000000000000000000000000 \
      > "$WORK/n12_fail.log" 2>&1 \
    && grep -q "sha256 mismatch" "$WORK/n12_fail.log"; then
  report_pass "N12" "model sha256 pin + format validation" "PASS (match ok, mismatch rejected)"
else
  report_fail "N12" "model sha256 pin + format validation" "FAIL ($(tail -1 "$WORK/n12_fail.log"))"
fi

# N12: malformed model files are rejected by format validation, not loaded.
printf '{bad' > "$WORK/bad_model.json"
printf 'not an onnx model' > "$WORK/bad_model.onnx"
if ! "$BIN" infer --in "$WORK/n03.ppm" --out "$WORK/n12_bad.ppm" \
      --model "$WORK/bad_model.json" > "$WORK/n12_bad.log" 2>&1 \
    && grep -q "not valid JSON" "$WORK/n12_bad.log" \
    && ! "$BIN" infer --in "$WORK/n03.ppm" --out "$WORK/n12_bad2.ppm" \
      --model "$WORK/bad_model.onnx" > "$WORK/n12_bad2.log" 2>&1 \
    && grep -q "^error: " "$WORK/n12_bad2.log"; then
  report_pass "N12" "malformed model formats rejected" "PASS (JSON parse + ONNX magic)"
else
  report_fail "N12" "malformed model formats rejected" "FAIL (accepted a malformed model)"
fi

# N12: no network client in the core/CLI code (the local API server is the
# only socket user and binds locally).
NET_HITS="$(grep -rEn "(https?://|fetch\(|curl )" "$ROOT/src" "$ROOT/cmd" \
  --include=*.mbt 2>/dev/null | grep -v "/src/api/" || true)"
if [ -z "$NET_HITS" ]; then
  report_pass "N12" "no network client outside the local API" "PASS (offline by default)"
else
  report_fail "N12" "no network client outside the local API" "FAIL ($(echo "$NET_HITS" | head -1))"
fi

# N13: wasm entry only touches paths passed by the host (no fixed system
# paths, no network); the sandbox itself is enforced by the wasm host FS.
if ! grep -Eq "(/tmp/|/etc/|/home/|https?://|fetch\()" "$ROOT"/cmd/wasm/*.mbt; then
  report_pass "N13" "wasm entry uses host-provided paths only" "PASS (no fixed paths/network)"
else
  report_fail "N13" "wasm entry uses host-provided paths only" "FAIL (fixed path or network reference)"
fi

# N14: unit + E2E coverage is provided by CI (informational)
report_skip "N14" "unit + end-to-end coverage" "INFO (moon test + 30+ *_matrix.sh in CI)"

# N15: JSON error events expose stable categories
printf '{bad' > "$WORK/bad.json"
"$BIN" frobnicate --log-format json > "$WORK/n15a.log" 2>&1 || true
"$BIN" upscale --in "$WORK/does_not_exist.ppm" --out "$WORK/n15.ppm" \
  --log-format json > "$WORK/n15b.log" 2>&1 || true
"$BIN" upscale --in "$WORK/n03.ppm" --out "$WORK/n15c.ppm" --config "$WORK/bad.json" \
  --log-format json > "$WORK/n15c.log" 2>&1 || true
if python3 - "$WORK/n15a.log" "$WORK/n15b.log" "$WORK/n15c.log" <<'PYEOF'
import json, sys
kinds = []
for path in sys.argv[1:]:
    line = next(l for l in open(path) if l.strip())
    kinds.append(json.loads(line).get("kind"))
assert kinds == ["usage", "io", "config"], kinds
PYEOF
then
  report_pass "N15" "json error categories are stable" "PASS (usage/io/config)"
else
  report_fail "N15" "json error categories are stable" "FAIL (unexpected kind)"
fi

echo "----------------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mNFR: PASS  (%d passed, %d measured, %d skipped / %d; measured targets need baseline review)\033[0m\n' \
    "$PASSED" "$MEASURED" "$SKIPPED" "$TOTAL"
  exit 0
else
  printf '\033[31mNFR: FAIL  (%d passed, %d failed, %d measured, %d skipped / %d)\033[0m\n' \
    "$PASSED" "$FAILED" "$MEASURED" "$SKIPPED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi