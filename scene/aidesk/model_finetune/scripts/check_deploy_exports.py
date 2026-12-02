#!/usr/bin/env python3
"""Verify merged bf16 / torchao-int8 exports against adapter predictions (60-sample check).

Layout: model_eval/runs/2026-12-02__deploy-check__v4-a-exports__v4.3-test60/
Summary: model_eval/reports/deploy_export_check.json
"""
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / "6h_cross_app_intent"
DEP = ROOT / "model_eval/runs/2026-12-02__deploy-check__v4-a-exports__v4.3-test60"
REPORTS = ROOT / "model_eval/reports"
PY = str(DATA / ".venv-train/bin/python")
GOLD = DEP / "gold.jsonl"


def load(path):
    return {r["sample_id"]: r for r in
            (json.loads(l) for l in Path(path).read_text().splitlines() if l.strip())}


def agree(a, b):
    common = set(a) & set(b)
    same = sum(json.dumps(a[s].get("prediction"), sort_keys=True, ensure_ascii=False) ==
               json.dumps(b[s].get("prediction"), sort_keys=True, ensure_ascii=False)
               for s in common)
    return same, len(common)


def evaluate(pred, outdir):
    subprocess.run([PY, "-m", "src.cli", "evaluate", "--gold", str(GOLD),
                    "--predictions", str(pred), "--taxonomy", "config/label_taxonomy.yaml",
                    "--out", str(outdir)], cwd=DATA, check=True, capture_output=True, text=True)
    m = json.loads((outdir / "metrics.json").read_text())
    o = m["overall"]
    return {
        "format_valid_rate": m["meta"]["format_valid_rate"],
        "intent_f1": o["intent"]["f1"],
        "event_relation_micro_f1": o["event_to_intent"]["micro"]["f1"],
        "supporting_f1": o["event_to_intent"]["supporting"]["f1"],
        "related_interest_f1": o["event_to_intent"]["related_interest"]["f1"],
        "purpose_accuracy": o.get("purpose_accuracy"),
        "fact_grounding_precision": o.get("fact_grounding_precision"),
    }


def main():
    adapter = load(DEP / "predictions_adapter.jsonl")
    bf16 = load(DEP / "predictions_merged_bf16.jsonl")
    int8 = load(DEP / "predictions_torchao_int8.jsonl")

    s, n = agree(bf16, adapter)
    print(f"bf16 merged vs adapter: exact JSON agreement {s}/{n}")
    s, n = agree(int8, bf16)
    print(f"int8 vs bf16 merged:    exact JSON agreement {s}/{n}")

    mb = evaluate(DEP / "predictions_merged_bf16.jsonl", DEP / "eval_merged_bf16")
    mi = evaluate(DEP / "predictions_torchao_int8.jsonl", DEP / "eval_torchao_int8")
    ma = evaluate(DEP / "predictions_adapter.jsonl", DEP / "eval_adapter")
    print(f"{'metric':28s} {'adapter':>8s} {'bf16':>8s} {'int8':>8s}")
    for k in mb:
        print(f"{k:28s} {str(ma[k]):>8s} {str(mb[k]):>8s} {str(mi[k]):>8s}")

    out = {"bf16_vs_adapter_agreement": agree(bf16, adapter),
           "int8_vs_bf16_agreement": agree(int8, bf16),
           "adapter_baseline_60": ma, "bf16_metrics": mb, "int8_metrics": mi}
    p = REPORTS / "deploy_export_check.json"
    if p.exists():
        old = json.loads(p.read_text())
        old.update(out)
        out = old
    p.write_text(json.dumps(out, ensure_ascii=False, indent=2))
    print(f"saved -> {p}")


if __name__ == "__main__":
    sys.exit(main())