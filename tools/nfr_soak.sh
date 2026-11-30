#!/usr/bin/env bash
# NFR-10: continuous processing soak. Repeats a short sequence job until the
# requested duration elapses and fails on the first non-zero run.
#
#   tools/nfr_soak.sh [--seconds N]      # default 60; 8 h = 28800
#
# The CI smoke run uses a few seconds; the 8-hour target needs a dedicated
# machine/time budget:
#   tools/nfr_soak.sh --seconds 28800
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SECONDS_ARG=60
while [ $# -gt 0 ]; do
  case "$1" in
    --seconds)
      [ $# -ge 2 ] || { echo "soak: --seconds requires a value" >&2; exit 2; }
      SECONDS_ARG="$2"
      shift 2
      ;;
    -h|--help)
      echo "usage: $0 [--seconds N]"
      exit 0
      ;;
    *)
      echo "soak: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done
case "$SECONDS_ARG" in
  ''|*[!0-9]*) echo "soak: --seconds must be a positive integer" >&2; exit 2 ;;
esac
[ "$SECONDS_ARG" -ge 1 ] || { echo "soak: --seconds must be >= 1" >&2; exit 2; }

BIN="${MOONVSR_BIN:-}"
if [ -z "$BIN" ]; then
  RELEASE="$ROOT/_build/native/release/build/cmd/main/main.exe"
  DEBUG="$ROOT/_build/native/debug/build/cmd/main/main.exe"
  if [ -x "$RELEASE" ] && [ -x "$DEBUG" ]; then
    if [ "$DEBUG" -nt "$RELEASE" ]; then BIN="$DEBUG"; else BIN="$RELEASE"; fi
  elif [ -x "$RELEASE" ]; then
    BIN="$RELEASE"
  else
    BIN="$DEBUG"
  fi
fi
[ -n "$BIN" ] && [ -x "$BIN" ] || { echo "soak: binary not found; run: moon build --target native" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/in"
python3 - "$WORK/in" <<'PYEOF'
import os, sys
out = sys.argv[1]
W, H, N = 32, 24, 4
for i in range(N):
    buf = bytearray()
    for y in range(H):
        for x in range(W):
            buf += bytes([(x * 5 + i) % 256, (y * 7 + i) % 256, (x * y + i) % 256])
    with open(os.path.join(out, "f_%03d.ppm" % i), "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H) + bytes(buf))
PYEOF

start="$(date +%s)"
iter=0
while :; do
  now="$(date +%s)"
  [ $((now - start)) -lt "$SECONDS_ARG" ] || break
  if ! "$BIN" upscale --in-dir "$WORK/in" --out-dir "$WORK/out" --scale 2 \
        --model fast --window 1 --temporal 0 --engine cpu --quiet \
        > "$WORK/last.log" 2>&1; then
    echo "soak: FAIL after $iter iterations ($(cat "$WORK/last.log"))" >&2
    exit 1
  fi
  iter=$((iter + 1))
done
echo "soak: $iter iterations in $SECONDS_ARG s, failures 0"