"""为 predictIntentApp 挑选 30+ 跨场景评测样本，生成 rawfile/samples.json。

只读 6h splits（test + challenge_test），每类别取 4 条（共 48），难度尽量分散。
输出：entry/src/main/resources/rawfile/samples.json
"""
import json
import random
from collections import defaultdict
from pathlib import Path

APP = Path(__file__).resolve().parent.parent
SPLITS = APP.parent / "6h_cross_app_intent" / "data" / "splits"
OUT = APP / "entry" / "src" / "main" / "resources" / "rawfile" / "samples.json"

CATEGORY_ZH = {
    "travel": "旅游出行", "work": "工作商务", "shopping": "电商购物",
    "social_dining": "餐饮社交", "health_service": "健康服务", "learning": "学习考试",
    "entertainment": "娱乐文体", "family": "家庭事务", "finance_admin": "金融行政",
    "fitness": "运动健身", "local_transport": "交通本地", "multi_intent": "多意图并行",
}
DIFF_ZH = {
    "D1_single_strong": "单一强证据", "D2_multi_app_fusion": "多App融合",
    "D3_weak_evidence": "弱证据", "D4_noise_interference": "噪声干扰",
    "D5_multi_intent": "多意图交叉", "D6_conflict_state_change": "冲突/状态变化",
}

rows = []
for name in ("test.jsonl", "challenge_test.jsonl"):
    for line in (SPLITS / name).read_text(encoding="utf-8").splitlines():
        if line.strip():
            r = json.loads(line)
            r["_src"] = name
            rows.append(r)

by_cat = defaultdict(list)
for r in rows:
    by_cat[(r.get("meta") or {}).get("category", "unknown")].append(r)

rng = random.Random(42)
picked = []
for cat in sorted(by_cat):
    pool = by_cat[cat]
    by_diff = defaultdict(list)
    for r in pool:
        by_diff[(r.get("meta") or {}).get("difficulty") or "unknown"].append(r)
    chosen, seen_diff = [], set()
    diffs = sorted(by_diff)
    rng.shuffle(diffs)
    # 先每个难度取 1 条，再补足 4 条
    for d in diffs:
        if len(chosen) >= 4:
            break
        pick = rng.choice(by_diff[d])
        chosen.append(pick)
        seen_diff.add(d)
    rest = [r for r in pool if r not in chosen]
    rng.shuffle(rest)
    while len(chosen) < 4 and rest:
        chosen.append(rest.pop())
    picked.extend(chosen[:4])

# 普通测试集排前（前几条不会是挑战级），挑战集排后；组内按类别稳定排序
picked.sort(key=lambda r: (0 if r.get("split") == "test" else 1,
                           (r.get("meta") or {}).get("category", ""), r["sample_id"]))

samples = []
for r in picked:
    meta = r.get("meta") or {}
    mi = r.get("model_input") or {}
    window = mi.get("window") or {}
    # 中性标题：只用输入侧信息，不泄漏 gold 答案
    day = (window.get("start") or "")[5:10]
    title = f"{CATEGORY_ZH.get(meta.get('category'), meta.get('category'))} · {day} 行为序列"
    samples.append({
        "sample_id": r["sample_id"],
        "category": meta.get("category"),
        "category_zh": CATEGORY_ZH.get(meta.get("category"), meta.get("category")),
        "difficulty": meta.get("difficulty"),
        "difficulty_zh": DIFF_ZH.get(meta.get("difficulty"), meta.get("difficulty") or ""),
        "template_id": meta.get("template_id"),
        "split": r.get("split"),
        "title": title,
        "event_count": len(mi.get("events") or []),
        "window": window,
        "model_input": mi,
    })

OUT.parent.mkdir(parents=True, exist_ok=True)
OUT.write_text(json.dumps({"categories": CATEGORY_ZH, "samples": samples}, ensure_ascii=False), encoding="utf-8")
cats = defaultdict(int)
for s in samples:
    cats[s["category"]] += 1
print(json.dumps({"n": len(samples), "by_category": dict(cats), "bytes": OUT.stat().st_size}, ensure_ascii=False))