#!/bin/sh
# 设备侧 CPU/内存采样器：每 0.2s 读 /proc，写 CSV。用法: sampler.sh <pid> <out.csv> <stopfile>
PID=$1
OUT=$2
STOP=$3
echo "uptime_s,vmrss_kb,vmhwm_kb,utime,stime,nthreads" > "$OUT"
while [ ! -f "$STOP" ]; do
  UP=$(cut -d' ' -f1 /proc/uptime)
  RSS=$(grep VmRSS /proc/$PID/status | grep -o '[0-9]*' | head -1)
  HWM=$(grep VmHWM /proc/$PID/status | grep -o '[0-9]*' | head -1)
  UT=$(cut -d' ' -f14 /proc/$PID/stat)
  ST=$(cut -d' ' -f15 /proc/$PID/stat)
  NT=$(ls /proc/$PID/task | grep -c '')
  echo "$UP,$RSS,$HWM,$UT,$ST,$NT" >> "$OUT"
  sleep 0.2
done