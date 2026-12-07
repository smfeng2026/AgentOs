"""分析 KV A/B 落盘数据（kv_ab_runs.jsonl），输出开启前后对比表。

用法：python3 scripts/analyze_kv_ab.py <jsonl路径>
按 (reuse_requested, kv_path) 分组，给出 prefill/decode 速率、首 token、总耗时、token 数。
"""
import json
import sys
from collections import defaultdict


def load(path):
    rows = []
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if line:
            rows.append(json.loads(line))
    return rows


def fmt_us(v):
    return f"{v/1e6:.2f}s" if v else "—"


def rate(tokens, us):
    return f"{tokens/(us/1e6):.1f}" if us and tokens else "—"


def main():
    rows = load(sys.argv[1])
    print(f"共 {len(rows)} 次推理\n")
    # 逐条明细
    print("== 逐条 ==")
    print(f"{'#':>2} {'sample':<18} {'req':<4} {'mode':>4} {'path':<14} {'prefill/共':<12} "
          f"{'prefill tok/s':>13} {'decode tok/s':>12} {'首token':>9} {'总耗时':>9} {'fmt':>4}")
    for i, r in enumerate(rows):
        pl, fl = r["prefill_len"], r["prompt_len"]
        print(f"{i:>2} {r['sample_id']:<18} {str(r['reuse_requested']):<4} {str(r.get('kv_mode','-')):>4} {r['kv_path']:<14} "
              f"{str(pl)+'/'+str(fl):<12} {rate(pl, r['prefill_us']):>13} "
              f"{rate(max(0,r['gen_seq_len']-1), r['decode_us']):>12} "
              f"{fmt_us(r['ttfa_us']):>9} {fmt_us(r['total_us']):>9} {str(r['format_ok']):>4}")

    # 分组均值（只统计格式成功的）；按 req/mode/path 区分 mode-8 与旧 mode-9
    groups = defaultdict(list)
    for r in rows:
        if r["format_ok"]:
            key = (r["reuse_requested"], r.get("kv_mode", "-"), r["kv_path"])
            groups[key].append(r)
    print("\n== 分组均值（仅格式成功）==")
    print(f"{'req/mode/path':<26} {'n':>3} {'prefill/共':>12} {'prefill tok/s':>13} "
          f"{'decode tok/s':>12} {'首token':>9} {'总耗时':>9}")
    for (req, mode, path), rs in sorted(groups.items(), key=lambda kv: str(kv[0])):
        n = len(rs)
        avg = lambda k: sum(x[k] for x in rs) / n
        pl, fl = avg("prefill_len"), avg("prompt_len")
        label = f"{req}/m{mode}/{path}"
        print(f"{label:<26} {n:>3} {f'{pl:.0f}/{fl:.0f}':>12} "
              f"{rate(pl, avg('prefill_us')):>13} "
              f"{rate(max(0,avg('gen_seq_len')-1), avg('decode_us')):>12} "
              f"{fmt_us(avg('ttfa_us')):>9} {fmt_us(avg('total_us')):>9}")

    # 同样本 ON-delta vs OFF 对比（优先取 mode-8 的新数据）
    print("\n== 同样本对比（OFF full vs ON delta，优先 mode8）==")
    by_sample = defaultdict(dict)
    for r in rows:
        if not r["format_ok"]:
            continue
        if not r["reuse_requested"]:
            by_sample[r["sample_id"]]["off"] = r
        if r["reuse_requested"] and r["kv_path"] == "delta":
            prev = by_sample[r["sample_id"]].get("on")
            if prev is None or r.get("kv_mode") == 8:
                by_sample[r["sample_id"]]["on"] = r
    for sid, d in by_sample.items():
        if "off" in d and "on" in d:
            o, n = d["off"], d["on"]
            dt = (o["total_us"] - n["total_us"]) / 1e6
            pct = dt / (o["total_us"] / 1e6) * 100 if o["total_us"] else 0
            print(f"{sid}: OFF {fmt_us(o['total_us'])} (prefill {o['prefill_len']}, decode {rate(max(0,o['gen_seq_len']-1),o['decode_us'])}tok/s) → "
                  f"ON[m{n.get('kv_mode','-')}] {fmt_us(n['total_us'])} (prefill {n['prefill_len']}, decode {rate(max(0,n['gen_seq_len']-1),n['decode_us'])}tok/s) | "
                  f"省 {dt:.2f}s ({pct:.1f}%) | 首token {fmt_us(o['ttfa_us'])}→{fmt_us(n['ttfa_us'])} | 输出tok {o['gen_seq_len']}→{n['gen_seq_len']}")


if __name__ == "__main__":
    main()