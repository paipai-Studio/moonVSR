#!/usr/bin/env bash
# 在被监控命令运行期间，每秒采样 GPU 与 CPU 消耗，实时打印并汇总峰值。
#
#   tools/run_monitored.sh <command...>
#
# 例：
#   tools/run_monitored.sh ./_build/native/release/build/cmd/main/main.exe \
#       upscale --in-dir frames --out-dir out --scale 2
set -uo pipefail

if [ $# -eq 0 ]; then
  echo "usage: $0 <command...>" >&2
  exit 1
fi

HAS_SMI=1
command -v nvidia-smi >/dev/null 2>&1 && HAS_SMI=0
HZ="$(getconf CLK_TCK 2>/dev/null || echo 100)"
PAGE="$(getconf PAGESIZE 2>/dev/null || echo 4096)"

"$@" &
PID=$!

cpu_ticks() { awk '{print $14+$15}' "/proc/$1/stat" 2>/dev/null || echo 0; }
rss_bytes() { awk '{print $2}' "/proc/$1/statm" 2>/dev/null || echo 0; }

peak_util=0; peak_vram=0; peak_power=0; peak_temp=0
peak_cpu=0; peak_rss=0; sum_cpu=0; samples=0
prev_cpu="$(cpu_ticks "$PID")"
prev_ns="$(date +%s%N)"
start_ns="$prev_ns"

echo "monitoring pid=$PID (1 sample/s)  gpu-driver=$([ $HAS_SMI -eq 0 ] && echo present || echo missing)"
printf '%-8s %-28s %s\n' "t" "GPU" "CPU"

while kill -0 "$PID" 2>/dev/null; do
  sleep 1
  kill -0 "$PID" 2>/dev/null || break
  now_ns="$(date +%s%N)"
  cur_cpu="$(cpu_ticks "$PID")"
  rss_pages="$(rss_bytes "$PID")"

  dt_ms=$(( (now_ns - prev_ns) / 1000000 ))
  [ "$dt_ms" -lt 1 ] && dt_ms=1
  dcpu=$(( cur_cpu - prev_cpu ))
  cpu_pct=$(( dcpu * 100000 / (HZ * dt_ms) ))
  rss_mb=$(( rss_pages * PAGE / 1048576 ))

  gpu_txt="no nvidia-smi"
  util=0
  if [ $HAS_SMI -eq 0 ]; then
    line="$(nvidia-smi --query-gpu=utilization.gpu,memory.used,power.draw,temperature.gpu \
      --format=csv,noheader,nounits 2>/dev/null | head -1)"
    if [ -n "$line" ]; then
      util="$(echo "$line" | cut -d',' -f1 | tr -d ' ')"
      vram="$(echo "$line" | cut -d',' -f2 | tr -d ' ')"
      power="$(echo "$line" | cut -d',' -f3 | tr -d ' ')"
      temp="$(echo "$line" | cut -d',' -f4 | tr -d ' ')"
      gpu_txt="util ${util}% | vram ${vram} MiB | ${power} W | ${temp} C"
      [ "${util:-0}" -gt "$peak_util" ] 2>/dev/null && peak_util="$util"
      [ "${vram:-0}" -gt "$peak_vram" ] 2>/dev/null && peak_vram="$vram"
      peak_power="$(awk -v a="${peak_power:-0}" -v b="${power:-0}" 'BEGIN{print (b>a)?b:a}')"
      peak_temp="$(awk -v a="${peak_temp:-0}" -v b="${temp:-0}" 'BEGIN{print (b>a)?b:a}')"
    fi
  fi

  [ "$cpu_pct" -gt "$peak_cpu" ] && peak_cpu="$cpu_pct"
  [ "$rss_mb" -gt "$peak_rss" ] && peak_rss="$rss_mb"
  sum_cpu=$(( sum_cpu + cpu_pct ))
  samples=$(( samples + 1 ))

  t=$(( (now_ns - start_ns) / 1000000000 ))
  printf '%-8s %-28s cpu %s%% | rss %s MB\n' "[${t}s]" "$gpu_txt" "$cpu_pct" "$rss_mb"

  prev_cpu="$cur_cpu"
  prev_ns="$now_ns"
done

wait "$PID"
rc=$?
end_ns="$(date +%s%N)"
dur_ms=$(( (end_ns - start_ns) / 1000000 ))
avg_cpu=0
[ "$samples" -gt 0 ] && avg_cpu=$(( sum_cpu / samples ))

echo "----------------------------------------------------------------"
echo "duration : ${dur_ms} ms | exit ${rc}"
if [ $HAS_SMI -eq 0 ]; then
  echo "GPU peak : util ${peak_util}% | vram ${peak_vram} MiB | power ${peak_power} W | temp ${peak_temp} C"
else
  echo "GPU peak : nvidia-smi unavailable"
fi
echo "CPU peak : ${peak_cpu}% (avg ${avg_cpu}%) | rss ${peak_rss} MB"
if [ "$peak_util" -lt 5 ] 2>/dev/null && [ "$peak_cpu" -gt 100 ] 2>/dev/null; then
  echo "hint     : GPU 利用率接近 0 而 CPU 很高，说明当前设备是软件渲染（如 llvmpipe）。"
  echo "           用 'main.exe probe' 查看实际适配器；显示 nvidia 才是真 GPU。"
fi
exit "$rc"