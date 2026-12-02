#!/usr/bin/env python3
"""Large-model capability ceiling control using the same SFT prompt/taxonomy.

This is NOT a local adapter run. It calls the configured OpenAI-compatible API
(default: DeepSeek v4.1-flash) on a deterministic subset of test/challenge.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

_FT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, _FT_ROOT)
sys.path.insert(0, os.path.join(os.path.dirname(_FT_ROOT), "6h_cross_app_intent"))
from dotenv_loader import load_dotenv
from src.llm_client import OpenAICompatibleClient
from src.labeling_policy import sft_system_prompt
from src.taxonomy import Taxonomy
from src.utils import compact_json


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--gold", nargs="+", default=["../6h_cross_app_intent/ds/splits/test.jsonl", "../6h_cross_app_intent/ds/splits/challenge_test.jsonl"])
    p.add_argument("--per-file", type=int, default=100)
    p.add_argument("--output", default="../model_eval/runs/adhoc/pred_api_ceiling_200.jsonl")
    p.add_argument("--workers", type=int, default=8)
    p.add_argument("--max-tokens", type=int, default=3000)
    args = p.parse_args()

    load_dotenv()
    taxonomy = Taxonomy.load()
    system_prompt = sft_system_prompt(taxonomy)
    client = OpenAICompatibleClient.from_env("LLM")

    rows = []
    for path in args.gold:
        with open(path, encoding="utf-8") as f:
            file_rows = [json.loads(line) for line in f if line.strip()]
        rows.extend(file_rows[: args.per_file])

    def run(row):
        recorder = []
        obj = client.generate_json(system_prompt, row["model_input"], temperature=0.0,
                                   recorder=recorder, max_tokens=args.max_tokens,
                                   thinking="disabled")
        repaired, stats = taxonomy.repair_prediction(obj)
        return {
            "sample_id": row["sample_id"],
            "prediction": repaired,
            "prediction_raw": obj,
            "purpose_fallback_count": stats["purpose_fallback_count"],
            "usage": recorder[0] if recorder else {},
        }

    results = []
    t0 = time.time()
    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as fout:
        with ThreadPoolExecutor(max_workers=args.workers) as ex:
            futures = {ex.submit(run, row): row["sample_id"] for row in rows}
            for i, fut in enumerate(as_completed(futures), 1):
                sid = futures[fut]
                try:
                    rec = fut.result()
                except Exception as exc:  # noqa: BLE001
                    rec = {"sample_id": sid, "raw": None, "error": f"{type(exc).__name__}: {exc}"}
                results.append(rec)
                fout.write(json.dumps(rec, ensure_ascii=False) + "\n")
                fout.flush()
                if i % 10 == 0 or i == len(rows):
                    print(f"[{i}/{len(rows)}] elapsed={time.time()-t0:.0f}s", flush=True)

    ok = sum("prediction" in r for r in results)
    print(f"done: {len(results)} -> {args.output}, json_ok={ok}/{len(results)}", flush=True)


if __name__ == "__main__":
    main()
