"""分析设备侧 CPU/内存采样（perf.csv），按推理时间窗切分 prefill/decode。

用法: python3 scripts/analyze_perf.py <perf.csv> <kv_ab_runs.jsonl> <epoch-uptime偏移>
偏移 = 采集时 `date -u +%s` − `/proc/uptime`（把设备 uptime 映射到墙钟）。
CPU% = Δ(utime+stime)/CLK_TCK / Δuptime × 100（可 >100，多核）。CLK_TCK=100。
"""
import csv
import json
import sys
from datetime import datetime, timezone

CLK_TCK = 100


def load_csv(path):
    rows = []
    with open(path) as f:
        for r in csv.DictReader(f):
            try:
                rows.append({
                    "up": float(r["uptime_s"]),
                    "rss": int(r["vmrss_kb"]),
                    "hwm": int(r["vmhwm_kb"]),
                    "cpu": int(r["utime"]) + int(r["stime"]),
                    "nt": int(r["nthreads"]),
                })
            except (ValueError, KeyError):
                continue
    return rows


def seg_stats(rows, lo, hi):
    sel = [r for r in rows if lo <= r["up"] <= hi]
    if len(sel) < 2:
        return None
    cpu_pct = []
    for a, b in zip(sel, sel[1:]):
        dt = b["up"] - a["up"]
        if dt > 0:
            cpu_pct.append((b["cpu"] - a["cpu"]) / CLK_TCK / dt * 100)
    rss = [r["rss"] for r in sel]
    return {
        "n": len(sel),
        "dur": sel[-1]["up"] - sel[0]["up"],
        "cpu_avg": sum(cpu_pct) / len(cpu_pct) if cpu_pct else 0,
        "cpu_peak": max(cpu_pct) if cpu_pct else 0,
        "rss_avg_mb": sum(rss) / len(rss) / 1024,
        "rss_peak_mb": max(rss) / 1024,
        "hwm_peak_mb": max(r["hwm"] for r in sel) / 1024,
        "nt_max": max(r["nt"] for r in sel),
    }


def fmt(s):
    if s is None:
        return "（窗口内无采样）"
    return (f"n={s['n']} dur={s['dur']:.1f}s CPU均={s['cpu_avg']:.0f}% 峰={s['cpu_peak']:.0f}% "
            f"RSS均={s['rss_avg_mb']:.0f}MB 峰={s['rss_peak_mb']:.0f}MB "
            f"HWM峰={s['hwm_peak_mb']:.0f}MB 线程≤{s['nt_max']}")


def main():
    rows = load_csv(sys.argv[1])
    runs = [json.loads(l) for l in open(sys.argv[2]) if l.strip()]
    offset = float(sys.argv[3])
    run = runs[-1]
    done_epoch = datetime.fromisoformat(run["ts"].replace("Z", "+00:00")).timestamp()
    total = run["total_us"] / 1e6
    ttfa = run["ttfa_us"] / 1e6
    end_up = done_epoch - offset
    start_up = end_up - total
    prefill_end_up = start_up + ttfa

    print(f"样本 {run['sample_id']} | prompt {run['prompt_len']} tok | 输出 {run['gen_seq_len']} tok")
    print(f"prefill {run['prefill_us']/1e6:.2f}s ({run['prompt_len']/(run['prefill_us']/1e6):.0f} tok/s) | "
          f"decode {run['decode_us']/1e6:.2f}s ({(run['gen_seq_len']-1)/(run['decode_us']/1e6):.1f} tok/s) | "
          f"总 {total:.2f}s | demoted={run.get('demoted',0)}")
    print(f"\n推理窗 uptime: [{start_up:.1f}, {end_up:.1f}]  prefill止 {prefill_end_up:.1f}")
    print(f"全程峰值 HWM = {max(r['hwm'] for r in rows)/1024:.0f} MB（进程启动以来，含加载）")
    print(f"加载后/推理前基线 RSS ≈ {rows[0]['rss']/1024:.0f} MB")
    print("\n== 分段 ==")
    print("空闲(推理前):", fmt(seg_stats(rows, rows[0]["up"], start_up)))
    print("Prefill     :", fmt(seg_stats(rows, start_up, prefill_end_up)))
    print("Decode      :", fmt(seg_stats(rows, prefill_end_up, end_up)))
    print("整段推理    :", fmt(seg_stats(rows, start_up, end_up)))


if __name__ == "__main__":
    main()