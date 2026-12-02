#!/usr/bin/env python3
"""Evaluate V4-A/V4-B runs: raw vs repaired, test vs challenge.

Reads predictions from model_eval/runs/2026-12-02__v4-*__bf16__v4.3-<split>/,
builds raw views, evaluates via the 6h evaluator CLI (single metric source),
and writes the comparison summary to model_eval/reports/.
"""
from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / "6h_cross_app_intent"
RUNS = ROOT / "model_eval/runs"
REPORTS = ROOT / "model_eval/reports"
PY = str(DATA / ".venv-train/bin/python")

SPLITS = {"test": "test.jsonl", "challenge": "challenge_test.jsonl"}


def run_dir(model: str, split: str) -> Path:
    return RUNS / f"2026-12-02__{model.replace('_', '-')}__bf16__v4.3-{split}"


def build_raw_view(pred_path: Path, raw_path: Path) -> None:
    rows = [json.loads(l) for l in pred_path.read_text().splitlines() if l.strip()]
    out = []
    for r in rows:
        if r.get("prediction_raw") is not None:
            out.append({"sample_id": r["sample_id"], "prediction": r["prediction_raw"]})
        elif "prediction" in r:
            out.append({"sample_id": r["sample_id"], "prediction": r["prediction"]})
        else:
            out.append(r)
    raw_path.write_text("\n".join(json.dumps(x, ensure_ascii=False) for x in out) + "\n")


def evaluate(gold: Path, pred: Path, outdir: Path) -> dict:
    subprocess.run([PY, "-m", "src.cli", "evaluate", "--gold", str(gold),
                    "--predictions", str(pred), "--taxonomy", "config/label_taxonomy.yaml",
                    "--out", str(outdir)], cwd=DATA, check=True, capture_output=True, text=True)
    return json.loads((outdir / "metrics.json").read_text())


def summarize(m: dict) -> dict:
    o = m["overall"]
    t = m.get("taxonomy", {})
    return {
        "format_valid_rate": m["meta"]["format_valid_rate"],
        "n_evaluated": m["meta"]["n_evaluated"],
        "intent_f1": o["intent"]["f1"],
        "intent_macro_f1": o.get("intent_macro_f1"),
        "category_accuracy": o.get("category_accuracy"),
        "relation_macro_f1": o.get("relation_macro_f1"),
        "contradicting_f1": o["relation_per_class"]["contradicting"]["f1"],
        "supporting_f1": o["relation_per_class"]["supporting"]["f1"],
        "purpose_accuracy": o.get("purpose_accuracy"),
        "purpose_macro_f1": o.get("purpose_macro_f1"),
        "unknown_recall": o.get("purpose_unknown_recall"),
        "unknown_precision": o.get("purpose_unknown_precision"),
        "unknown_over_inference_rate": o.get("purpose_over_inference_rate"),
        "unknown_under_inference_rate": o.get("purpose_under_inference_rate"),
        "fact_grounding_precision": o.get("fact_grounding_precision"),
        "multi_intent": o.get("multi_intent"),
        "purpose_valid_rate_all_predictions": t.get("purpose_valid_rate"),
    }


def main() -> None:
    results = {}
    for model in ("v4_a", "v4_b"):
        for split, gold_name in SPLITS.items():
            rd = run_dir(model, split)
            pred = rd / "predictions.jsonl"
            if not pred.exists():
                print(f"skip missing {pred}", file=sys.stderr)
                continue
            gold = DATA / "ds/splits" / gold_name
            raw = rd / "predictions_raw.jsonl"
            build_raw_view(pred, raw)
            for variant, path, outdir in (("repaired", pred, rd / "eval_repaired"),
                                          ("raw", raw, rd / "eval_raw")):
                m = evaluate(gold, path, outdir)
                key = f"{model}/{split}/{variant}"
                results[key] = summarize(m)
                print(f"{key}: intent_f1={results[key]['intent_f1']} "
                      f"purpose_acc={results[key]['purpose_accuracy']}")
    out = REPORTS / "eval_v4_comparison.json"
    out.write_text(json.dumps(results, ensure_ascii=False, indent=2))
    print(f"saved -> {out}")


if __name__ == "__main__":
    main()