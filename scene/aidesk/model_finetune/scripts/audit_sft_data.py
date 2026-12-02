#!/usr/bin/env python3
"""Run the SFT pre-training data gate and write a JSON audit."""
import argparse
import json
import os
import sys
from pathlib import Path

_FT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, _FT_ROOT)
sys.path.insert(0, os.path.join(os.path.dirname(_FT_ROOT), "6h_cross_app_intent"))
from ftsrc.sft_audit import audit_sft_splits
from src.taxonomy import Taxonomy


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--train", default="../6h_cross_app_intent/ds/splits/train.jsonl")
    p.add_argument("--validation", default="../6h_cross_app_intent/ds/splits/validation.jsonl")
    p.add_argument("--holdout", nargs="+", default=["../6h_cross_app_intent/ds/splits/test.jsonl", "../6h_cross_app_intent/ds/splits/challenge_test.jsonl"])
    p.add_argument("--taxonomy", default="../6h_cross_app_intent/config/label_taxonomy.yaml")
    p.add_argument("--min-support", type=int, default=30)
    p.add_argument("--out", default="../model_eval/runs/adhoc/sft_preflight.json")
    p.add_argument("--allow-unseen-purpose", action="store_true",
                   help="研究用途：允许留出集 purpose 在训练集零覆盖；发布训练不建议开启")
    args = p.parse_args()
    result = audit_sft_splits(args.train, args.validation, args.holdout,
                              Taxonomy.load(args.taxonomy), args.min_support)
    result["allow_unseen_purpose"] = args.allow_unseen_purpose
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({k: result[k] for k in (
        "ok", "holdout_intents", "holdout_affected_by_missing_pairs",
        "holdout_affected_by_rare_pairs", "errors", "warnings")}, ensure_ascii=False, indent=2))
    print(f"audit -> {out}")
    return 0 if result["ok"] or args.allow_unseen_purpose else 1


if __name__ == "__main__":
    raise SystemExit(main())
