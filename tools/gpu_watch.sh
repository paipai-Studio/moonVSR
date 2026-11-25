#!/usr/bin/env bash
# 独立 GPU 实时监视（每秒一行），Ctrl-C 退出。
#   tools/gpu_watch.sh
set -uo pipefail
if ! command -v nvidia-smi >/dev/null 2>&1; then
  echo "nvidia-smi 不可用" >&2
  exit 1
fi
echo "时间       GPU%   显存MiB   功耗W   温度C   进程"
while :; do
  line="$(nvidia-smi --query-gpu=utilization.gpu,memory.used,power.draw,temperature.gpu \
    --format=csv,noheader,nounits 2>/dev/null | head -1)"
  proc="$(nvidia-smi --query-compute-apps=pid,process_name,used_memory \
    --format=csv,noheader,nounits 2>/dev/null | head -2 | tr '\n' ' ')"
  [ -z "$proc" ] && proc="-"
  printf '%s  %-6s %-9s %-7s %-7s %s\n' "$(date +%H:%M:%S)" \
    "$(echo "$line" | cut -d',' -f1 | tr -d ' ')" \
    "$(echo "$line" | cut -d',' -f2 | tr -d ' ')" \
    "$(echo "$line" | cut -d',' -f3 | tr -d ' ')" \
    "$(echo "$line" | cut -d',' -f4 | tr -d ' ')" "$proc"
  sleep 1
done