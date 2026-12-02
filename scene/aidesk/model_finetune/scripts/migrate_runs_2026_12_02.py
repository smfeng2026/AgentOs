#!/usr/bin/env python3
"""One-shot migration: 6h outputs predictions/evals -> model_eval/runs (2026-12-02)."""
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
O = ROOT / "6h_cross_app_intent/outputs"
RUNS = ROOT / "model_eval/runs"
REPORTS = ROOT / "model_eval/reports"

MOVES = {}

# V4 experiment runs
for m in ("v4_a", "v4_b"):
    for s in ("test", "challenge"):
        run = RUNS / f"2026-12-02__{m.replace('_','-')}__bf16__v4.3-{s}"
        MOVES[O / f"pred_{m}_{s}.jsonl"] = run / "predictions.jsonl"
        MOVES[O / f"pred_{m}_{s}_raw.jsonl"] = run / "predictions_raw.jsonl"
        MOVES[O / f"eval_{m}_{s}_repaired"] = run / "eval_repaired"
        MOVES[O / f"eval_{m}_{s}_raw"] = run / "eval_raw"
        MOVES[O / f"pred_{m}_{s}_100.jsonl"] = run / "subset100/predictions.jsonl"
        MOVES[O / f"eval_{m}_{s}_100"] = run / "subset100/eval"

# API ceiling run
api = RUNS / "2026-12-02__api-ceiling__deepseek-v4.1-flash__v4.3-200"
for src, dst in {
    "pred_api_ceiling_200.jsonl": "predictions.jsonl",
    "gold_api_test_100.jsonl": "gold_test_100.jsonl",
    "gold_api_challenge_100.jsonl": "gold_challenge_100.jsonl",
    "pred_api_test_100.jsonl": "predictions_test_100.jsonl",
    "pred_api_challenge_100.jsonl": "predictions_challenge_100.jsonl",
    "eval_api_test_100": "eval_test_100",
    "eval_api_challenge_100": "eval_challenge_100",
}.items():
    MOVES[O / src] = api / dst

# Deploy check run
dep = RUNS / "2026-12-02__deploy-check__v4-a-exports__v4.3-test60"
for src, dst in {
    "gold_deploy_check_60.jsonl": "gold.jsonl",
    "pred_adapter_60.jsonl": "predictions_adapter.jsonl",
    "pred_deploy_bf16_60.jsonl": "predictions_merged_bf16.jsonl",
    "pred_deploy_int8_60.jsonl": "predictions_torchao_int8.jsonl",
    "pred_mnn_int8_60.jsonl": "predictions_mnn_int8.jsonl",
    "pred_mnn_smoke1.jsonl": "predictions_mnn_int8_smoke1.jsonl",
    "pred_mnn_int4_60.jsonl": "INVALID_mnn_int4_predictions.jsonl",
    "eval_adapter_60": "eval_adapter",
    "eval_deploy_bf16_60": "eval_merged_bf16",
    "eval_deploy_int8_60": "eval_torchao_int8",
    "eval_mnn_int8_60": "eval_mnn_int8",
}.items():
    MOVES[O / src] = dep / dst

# Summary reports
MOVES[O / "eval_v4_comparison.json"] = REPORTS / "eval_v4_comparison.json"
MOVES[O / "deploy_export_check.json"] = REPORTS / "deploy_export_check.json"

# Data-factory artifacts stay in 6h/outputs
KEEP = {"review_v4", "final_audit_bad_samples.json", "template_review_summary.json",
        "sft_coverage_v4_all_review.csv", "sft_coverage_v4_all_review.json",
        "sft_coverage_v4_part1_review.csv", "sft_coverage_v4_part1_review.json"}

def main():
    moved = 0
    for src, dst in MOVES.items():
        if not src.exists():
            print(f"MISSING (skip): {src.name}")
            continue
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(src), str(dst))
        moved += 1
    legacy = RUNS / "legacy-6h-outputs"
    legacy.mkdir(parents=True, exist_ok=True)
    archived = 0
    for p in sorted(O.iterdir()):
        if p.name in KEEP:
            continue
        shutil.move(str(p), str(legacy / p.name))
        archived += 1
    print(f"moved={moved} archived_to_legacy={archived}")
    print("remaining in 6h/outputs:", sorted(p.name for p in O.iterdir()))

if __name__ == "__main__":
    main()