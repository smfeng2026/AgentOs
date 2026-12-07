"""生成 V5.1 协议 golden 向量（业务 JSON ⇄ 协议视图），供 Python 与端侧 ArkTS 单测共用。

向量来自真实 test/challenge 样本，覆盖：跨天窗口、无秒/有秒时刻、多意图、空 rel、事实引用。
用法（在 scene/aidesk 下）：
  6h_cross_app_intent/.venv/bin/python predictIntentApp/scripts/gen_protocol_vectors.py
输出：predictIntentApp/tests/protocol_vectors.json
"""
import json
import sys
from pathlib import Path

APP = Path(__file__).resolve().parent.parent
AIDESK = APP.parent
sys.path.insert(0, str(AIDESK / "6h_cross_app_intent"))

from src.compact_protocol import PROTOCOL_VERSION, compress_input, derive_output, restore_output  # noqa: E402

SPLITS = AIDESK / "6h_cross_app_intent" / "data" / "splits"
OUT = APP / "tests" / "protocol_vectors.json"


def pick_rows(limit_per_file=6):
    rows = []
    for name in ("test.jsonl", "challenge_test.jsonl"):
        p = SPLITS / name
        if not p.exists():
            continue
        got = 0
        for line in p.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            r = json.loads(line)
            rows.append(r)
            got += 1
            if got >= limit_per_file:
                break
    return rows


def main():
    vectors = []
    for r in pick_rows():
        mi = r["model_input"]
        gold = r["gold_label"]
        compact = compress_input(mi)
        derived = derive_output(gold, mi)
        stats = {}
        restored = restore_output(derived, mi, stats=stats)
        vectors.append({
            "sample_id": r["sample_id"],
            "model_input": mi,
            "gold_label": gold,
            "compact_input": compact,
            "derived_output": derived,
            "restored_output": restored,
            "restore_stats": stats,
        })
    payload = {
        "protocol_version": PROTOCOL_VERSION,
        "generated_from": "6h_cross_app_intent/data/splits/{test,challenge_test}.jsonl",
        "n": len(vectors),
        "vectors": vectors,
    }
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(payload, ensure_ascii=False, indent=1), encoding="utf-8")
    # 自检：还原结果必须与 gold 一致（事件标签顺序按输入序规范化）
    for v in vectors:
        g, s = v["gold_label"], v["restored_output"]
        assert [x["event_id"] for x in g["event_labels"]] == [x["event_id"] for x in s["event_labels"]]
        assert len(g["intents"]) == len(s["intents"])
    print(json.dumps({"n": len(vectors), "bytes": OUT.stat().st_size,
                      "sample_ids": [v["sample_id"] for v in vectors]}, ensure_ascii=False))


if __name__ == "__main__":
    main()