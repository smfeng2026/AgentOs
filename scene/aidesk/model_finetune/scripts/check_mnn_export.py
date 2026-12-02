#!/usr/bin/env python3
"""Verify MNN int8 export against bf16 merged / adapter baselines (60-sample check).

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


def structural(p):
    out = []
    for it in p.get("intents", []):
        out.append((it.get("category"), it.get("purpose"),
                    tuple(sorted(it.get("supporting_event_ids") or [])),
                    tuple(sorted(it.get("related_interest_event_ids") or [])),
                    tuple(sorted(it.get("contradicting_event_ids") or []))))
    return sorted(out)


def struct_agree(a, b):
    common = [s for s in a if s in b and "prediction" in a[s] and "prediction" in b[s]]
    same = sum(structural(a[s]["prediction"]) == structural(b[s]["prediction"]) for s in common)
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
    }, m.get("format_errors", [])


def main():
    adapter = load(DEP / "predictions_adapter.jsonl")
    bf16 = load(DEP / "predictions_merged_bf16.jsonl")
    mnn = load(DEP / "predictions_mnn_int8.jsonl")

    print("mnn vs bf16:    exact JSON agreement", agree(mnn, bf16), "| structural", struct_agree(mnn, bf16))
    print("mnn vs adapter: exact JSON agreement", agree(mnn, adapter), "| structural", struct_agree(mnn, adapter))

    mm, errs = evaluate(DEP / "predictions_mnn_int8.jsonl", DEP / "eval_mnn_int8")
    p = REPORTS / "deploy_export_check.json"
    base = json.loads(p.read_text()) if p.exists() else {}
    print(f"{'metric':28s} {'adapter':>8s} {'bf16':>8s} {'mnn-int8':>9s}")
    for k in mm:
        a = base.get("adapter_baseline_60", {}).get(k)
        b = base.get("bf16_metrics", {}).get(k)
        print(f"{k:28s} {str(a):>8s} {str(b):>8s} {str(mm[k]):>9s}")
    print("format errors:", errs)

    base["mnn_int8_metrics"] = mm
    base["mnn_int8_format_errors"] = errs
    base["mnn_vs_bf16_agreement"] = agree(mnn, bf16)
    base["mnn_vs_bf16_structural"] = struct_agree(mnn, bf16)
    p.write_text(json.dumps(base, ensure_ascii=False, indent=2))
    print(f"saved -> {p}")


if __name__ == "__main__":
    sys.exit(main())