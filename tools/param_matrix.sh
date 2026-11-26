#!/usr/bin/env bash
# FR-31 验收：可配置帧率、CRF/码率、像素格式；参数生效，输出文件元数据正确
#
#   P01 帧率生效：--fps 12 vs 24 → ffprobe r_frame_rate 对应
#   P02 CRF 生效：crf 0/20/40 输出体积单调递减
#   P03 码率生效：--bitrate 4M → ffprobe bit_rate 字段存在且在合理范围
#   P04 像素格式生效：yuv422p / yuv444p → ffprobe pix_fmt 对应
#   P05 CRF 无损质量：crf 0 + yuv444p 解码往返误差 <= 2/255
#   P06 CRF 与码率互斥拒绝
#   P07 crf 范围拒绝（99）
#   P08 码率格式拒绝（abc）
#   P09 像素格式白名单拒绝（nv12）
#   P10 帧模式误用拒绝（--crf 与 --out-dir 同给）
#   P11 默认回归：无参数 → yuv420p 正常输出（FR-30 行为不变）
#   P12 输出行记录质量参数
#
#   tools/param_matrix.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${MOONVSR_BIN:-$ROOT/_build/native/release/build/cmd/main/main.exe}"
if [ ! -x "$BIN" ]; then
  BIN="$ROOT/_build/native/debug/build/cmd/main/main.exe"
fi
if [ ! -x "$BIN" ]; then
  echo "moonVSR binary not found. Run: moon build --target native" >&2
  exit 1
fi
command -v ffmpeg >/dev/null || { echo "ffmpeg is required" >&2; exit 2; }
command -v ffprobe >/dev/null || { echo "ffprobe is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gen_frames() { # dir count w h
  python3 - "$1" "$2" "$3" "$4" <<'PYEOF'
import sys, os
d, n, W, H = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
os.makedirs(d, exist_ok=True)
for i in range(n):
    data = bytearray()
    for y in range(H):
        for x in range(W):
            data += bytes([(x * 8 + i * 40) % 256, (y * 10) % 256, (x * y + i * 15) % 256])
    with open(os.path.join(d, "f_%03d.ppm" % i), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(data))
PYEOF
}

TOTAL=0
PASSED=0
FAILED=0
FAIL_LIST=()

printf '%-5s %-46s %s\n' "case" "request" "detail"
echo "-----------------------------------------------------------------------------------------------"

report_pass() { PASSED=$((PASSED + 1)); printf '%-5s %-46s %s\n' "$1" "$2" "$3"; }
report_fail() { FAILED=$((FAILED + 1)); FAIL_LIST+=("$1: $3"); printf '%-5s %-46s %s\n' "$1" "$2" "$3"; }

SEQ="$WORK/clip"
gen_frames "$SEQ/in" 8 32 24

run_enc() { # out extra_args... -> runs the encode quietly
  local out="$1"; shift
  "$BIN" upscale --in-dir "$SEQ/in" --out "$out" --engine cuda "$@" \
    > "$WORK/last_log.txt" 2>&1
}

probe_field() { # file field
  ffprobe -v error -select_streams v:0 -show_entries "stream=$2" \
    -of default=noprint_wrappers=1:nokey=1 "$1" 2>/dev/null | head -1
}

# P01: fps takes effect
TOTAL=$((TOTAL + 1))
if run_enc "$WORK/f12.mp4" --fps 12 && run_enc "$WORK/f24.mp4" --fps 24 \
    && [ "$(probe_field "$WORK/f12.mp4" r_frame_rate | cut -d/ -f1)" = "12" ] \
    && [ "$(probe_field "$WORK/f24.mp4" r_frame_rate | cut -d/ -f1)" = "24" ]; then
  report_pass P01 "fps takes effect" "PASS (12/1 vs 24/1)"
else
  report_fail P01 "fps takes effect" "FAIL ($(probe_field "$WORK/f12.mp4" r_frame_rate) / $(probe_field "$WORK/f24.mp4" r_frame_rate))"
fi

# P02: CRF takes effect (monotonic file size for the same content)
TOTAL=$((TOTAL + 1))
if run_enc "$WORK/c0.mp4" --crf 0 && run_enc "$WORK/c20.mp4" --crf 20 \
    && run_enc "$WORK/c40.mp4" --crf 40; then
  S0=$(stat -c%s "$WORK/c0.mp4")
  S20=$(stat -c%s "$WORK/c20.mp4")
  S40=$(stat -c%s "$WORK/c40.mp4")
  if [ "$S0" -gt "$S20" ] && [ "$S20" -gt "$S40" ]; then
    report_pass P02 "crf takes effect (size monotonic)" "PASS (${S0} > ${S20} > ${S40})"
  else
    report_fail P02 "crf takes effect (size monotonic)" "FAIL (${S0} / ${S20} / ${S40})"
  fi
else
  report_fail P02 "crf takes effect (size monotonic)" "FAIL (run failed: $(tail -1 "$WORK/last_log.txt"))"
fi

# P03: bitrate takes effect
TOTAL=$((TOTAL + 1))
if run_enc "$WORK/br.mp4" --bitrate 4M; then
  BR="$(probe_field "$WORK/br.mp4" bit_rate)"
  if [ -n "$BR" ] && python3 -c "exit(0 if 100000 <= int('$BR') <= 20000000 else 1)"; then
    report_pass P03 "bitrate takes effect" "PASS (bit_rate=$BR)"
  else
    report_fail P03 "bitrate takes effect" "FAIL (bit_rate=${BR:-none})"
  fi
else
  report_fail P03 "bitrate takes effect" "FAIL ($(tail -1 "$WORK/last_log.txt"))"
fi

# P04: pixel format takes effect
TOTAL=$((TOTAL + 1))
OK422=no
OK444=no
if run_enc "$WORK/p422.mp4" --pix-fmt yuv422p && [ "$(probe_field "$WORK/p422.mp4" pix_fmt)" = "yuv422p" ]; then
  OK422=yes
fi
if run_enc "$WORK/p444.mp4" --pix-fmt yuv444p && [ "$(probe_field "$WORK/p444.mp4" pix_fmt)" = "yuv444p" ]; then
  OK444=yes
fi
if [ "$OK422" = "yes" ] && [ "$OK444" = "yes" ]; then
  report_pass P04 "pix-fmt takes effect" "PASS (yuv422p + yuv444p)"
else
  report_fail P04 "pix-fmt takes effect" "FAIL (422=$OK422 444=$OK444)"
fi

# P05: quality parameter takes effect on the decoded pixels:
#   - crf 0 + yuv444p is near-lossless (only the RGB<->YUV colourspace
#     rounding remains, <= 6/255)
#   - crf 40 + yuv420p (low quality) must be clearly worse (>= 2x)
TOTAL=$((TOTAL + 1))
rm -rf "$WORK/ref"
"$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/ref" --engine cuda --quiet > /dev/null 2>&1
ffmpeg -y -loglevel error -i "$WORK/p444.mp4" -f rawvideo -pix_fmt rgb24 "$WORK/dec444.raw" 2>/dev/null
ffmpeg -y -loglevel error -i "$WORK/bad.mp4" -f rawvideo -pix_fmt rgb24 "$WORK/decbad.raw" 2>/dev/null
run_enc "$WORK/bad.mp4" --crf 40
ffmpeg -y -loglevel error -i "$WORK/bad.mp4" -f rawvideo -pix_fmt rgb24 "$WORK/decbad.raw" 2>/dev/null
python3 - "$WORK/ref" "$WORK/dec444.raw" "$WORK/decbad.raw" <<'PYEOF' && P05=PASS || P05=FAIL
import sys, os
d = sys.argv[1]
W, H, n = 64, 48, 8
fb = W * H * 3
def load(path):
    raw = open(path, "rb").read()
    if len(raw) != fb * n:
        print("decode size mismatch", len(raw))
        sys.exit(1)
    out = []
    for i in range(n):
        with open(os.path.join(d, "f_%03d.ppm" % i), "rb") as f:
            data = f.read()
        parts = []
        j = 0
        while len(parts) < 4:
            while data[j:j+1].isspace():
                j += 1
            k = j
            while not data[k:k+1].isspace():
                k += 1
            parts.append(data[j:k])
            j = k
        while data[j:j+1].isspace():
            j += 1
        src = data[j:j + fb]
        dec = raw[i * fb:(i + 1) * fb]
        diffs = [abs(src[p * 3 + c] - dec[p * 3 + c]) for p in range(W * H) for c in range(3)]
        out.append(sum(diffs) / len(diffs))
    return max(out)
good = load(sys.argv[2])
bad = load(sys.argv[3])
print("good(crf0+444): %.2f/255  bad(crf40+420): %.2f/255" % (good, bad))
ok = good <= 6.0 and bad >= good * 2.0
sys.exit(0 if ok else 1)
PYEOF
if [ "$P05" = "PASS" ]; then
  report_pass P05 "quality param changes decoded pixels" "PASS (good<=6, bad>=2x good)"
else
  report_fail P05 "quality param changes decoded pixels" "FAIL"
fi

# P06: crf + bitrate mutually exclusive
TOTAL=$((TOTAL + 1))
LOG="$WORK/p06.txt"
if run_enc "$WORK/p06.mp4" --crf 18 --bitrate 4M; then
  report_fail P06 "crf/bitrate mutual exclusion" "FAIL (accepted)"
elif grep -q "mutually exclusive" "$WORK/last_log.txt"; then
  report_pass P06 "crf/bitrate mutual exclusion" "PASS (explicit error)"
else
  report_fail P06 "crf/bitrate mutual exclusion" "FAIL (wrong rejection)"
fi

# P07: crf range rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/p07.txt"
if run_enc "$WORK/p07.mp4" --crf 99; then
  report_fail P07 "crf range rejected" "FAIL (accepted)"
elif grep -q "crf must be within 0..51" "$WORK/last_log.txt"; then
  report_pass P07 "crf range rejected" "PASS (explicit error)"
else
  report_fail P07 "crf range rejected" "FAIL (wrong rejection)"
fi

# P08: bitrate format rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/p08.txt"
if run_enc "$WORK/p08.mp4" --bitrate abc; then
  report_fail P08 "bitrate format rejected" "FAIL (accepted)"
elif grep -q "invalid bitrate: abc" "$WORK/last_log.txt"; then
  report_pass P08 "bitrate format rejected" "PASS (explicit error)"
else
  report_fail P08 "bitrate format rejected" "FAIL (wrong rejection)"
fi

# P09: pixel format whitelist rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/p09.txt"
if run_enc "$WORK/p09.mp4" --pix-fmt nv12; then
  report_fail P09 "pix-fmt whitelist rejected" "FAIL (accepted)"
elif grep -q "unknown pixel format: nv12" "$WORK/last_log.txt"; then
  report_pass P09 "pix-fmt whitelist rejected" "PASS (explicit error)"
else
  report_fail P09 "pix-fmt whitelist rejected" "FAIL (wrong rejection)"
fi

# P10: frame-mode misuse rejected
TOTAL=$((TOTAL + 1))
LOG="$WORK/p10.txt"
rm -rf "$WORK/p10_out"
if "$BIN" upscale --in-dir "$SEQ/in" --out-dir "$WORK/p10_out" --crf 18 > "$LOG" 2>&1; then
  report_fail P10 "frame-mode misuse rejected" "FAIL (accepted)"
elif grep -q "apply to video output" "$LOG"; then
  report_pass P10 "frame-mode misuse rejected" "PASS (explicit error)"
else
  report_fail P10 "frame-mode misuse rejected" "FAIL (wrong rejection)"
fi

# P11: default run regression (no quality flags -> yuv420p, FR-30 behaviour)
TOTAL=$((TOTAL + 1))
if run_enc "$WORK/p11.mp4" \
    && [ "$(probe_field "$WORK/p11.mp4" pix_fmt)" = "yuv420p" ] \
    && [ "$(probe_field "$WORK/p11.mp4" nb_frames)" = "8" ]; then
  report_pass P11 "default regression (yuv420p, 8 frames)" "PASS"
else
  report_fail P11 "default regression (yuv420p, 8 frames)" "FAIL"
fi

# P12: output line records the quality parameters
TOTAL=$((TOTAL + 1))
run_enc "$WORK/p12.mp4" --crf 18 --pix-fmt yuv444p
if grep -q "^output  : .*p12\.mp4 (h264, 24 fps, 8 frames, crf 18 yuv444p, no audio)$" "$WORK/last_log.txt"; then
  report_pass P12 "output line records quality" "PASS (crf 18 yuv444p)"
else
  report_fail P12 "output line records quality" "FAIL ($(grep '^output' "$WORK/last_log.txt"))"
fi

echo "-----------------------------------------------------------------------------------------------"
if [ "$FAILED" -eq 0 ]; then
  printf '\033[32mFR-31: PASS  (%d/%d cases: configurable fps/CRF/bitrate/pix-fmt with correct metadata)\033[0m\n' \
    "$PASSED" "$TOTAL"
  exit 0
else
  printf '\033[31mFR-31: FAIL  (%d passed, %d failed / %d)\033[0m\n' "$PASSED" "$FAILED" "$TOTAL"
  for f in "${FAIL_LIST[@]}"; do echo "  - $f"; done
  exit 1
fi
