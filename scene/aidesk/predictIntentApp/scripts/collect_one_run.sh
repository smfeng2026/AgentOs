#!/bin/bash
# 单次 CPU/内存采集：同样本「重新推理」。用法: collect_one_run.sh <标签>
# 前提：App 停在推理完成页，PID 已知。输出 results/perf_<标签>.csv 并打印时钟偏移。
set -e
LABEL=$1
TARGET=5XM0125819000314
HDC="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc -t $TARGET"
PID=$($HDC shell "pidof com.example.predictintentapp" | tr -d '\r ')
KV=/data/app/el2/100/base/com.example.predictintentapp/haps/entry/files/kv_ab_runs.jsonl
N0=$($HDC shell "wc -l < $KV" | tr -d '\r ')
$HDC shell "rm -f /data/local/tmp/perf.stop /data/local/tmp/perf.csv; nohup sh /data/local/tmp/sampler.sh $PID /data/local/tmp/perf.csv /data/local/tmp/perf.stop >/dev/null 2>&1 & echo SAMPLER_ON"
OFF=$($HDC shell "date -u +%s.%N ; cut -d' ' -f1 /proc/uptime" | tr -d '\r')
EPOCH=$(echo "$OFF" | head -1); UPT=$(echo "$OFF" | tail -1)
OFFSET=$(python3 -c "print($EPOCH - $UPT)")
echo "PID=$PID offset=$OFFSET kv_before=$N0"
$HDC shell "uitest uiInput click 973 2424"
for i in $(seq 1 30); do
  N=$($HDC shell "wc -l < $KV" | tr -d '\r ')
  if [ "$N" -gt "$N0" ]; then echo "done lines=$N after ~$((i*2))s"; break; fi
  sleep 2
done
$HDC shell "touch /data/local/tmp/perf.stop"
sleep 1
cd "$(dirname "$0")/.."
$HDC file recv /data/local/tmp/perf.csv results/perf_$LABEL.csv
$HDC file recv $KV results/kv_ab_runs_device2.jsonl
echo "OFFSET_FOR_ANALYZE=$OFFSET"
python3 scripts/analyze_perf.py results/perf_$LABEL.csv results/kv_ab_runs_device2.jsonl $OFFSET