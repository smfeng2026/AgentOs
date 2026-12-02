#!/usr/bin/env python3
"""Predict with the MNN int4 export, same protocol as predict_sft.py.

Prompt construction uses the HF tokenizer + canonical system prompt + non-thinking
chat template (identical to training/SFT inference); token ids are fed directly to
MNN Llm.generate, bypassing MNN's internal chat template. Greedy, max_new_tokens=1600.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time

_FT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, _FT_ROOT)
sys.path.insert(0, os.path.join(os.path.dirname(_FT_ROOT), "6h_cross_app_intent"))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from transformers import AutoTokenizer
import MNN.llm as mnn_llm

from predict_sft import load_rows
from src.labeling_policy import sft_system_prompt
from src.taxonomy import Taxonomy
from src.utils import extract_json


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--model", default="../model_store/derived/qwen3-0.6b__v4.3__mnn__int8")
    p.add_argument("--tokenizer", default="../model_store/derived/qwen3-0.6b__v4.3__merged__bf16")
    p.add_argument("--gold", default="../6h_cross_app_intent/ds/splits/test.jsonl")
    p.add_argument("--output", required=True)
    p.add_argument("--max-new-tokens", type=int, default=1600)
    p.add_argument("--threads", type=int, default=8)
    p.add_argument("--limit", type=int, default=0)
    args = p.parse_args()

    taxonomy = Taxonomy.load()
    system_prompt = sft_system_prompt(taxonomy)
    rows = load_rows(args.gold, system_prompt, taxonomy)
    if args.limit:
        rows = rows[: args.limit]

    tok = AutoTokenizer.from_pretrained(args.tokenizer)
    model = mnn_llm.create(os.path.join(args.model, "config.json"))
    ok = model.set_config({
        "sampler_type": "greedy",
        "max_new_tokens": args.max_new_tokens,
        "thread_num": args.threads,
        "repetition_penalty": 1.0,
    })
    print(f"set_config ok={ok}", flush=True)
    model.load()
    print("model loaded", flush=True)

    n_ok = n_fallback = 0
    t0 = time.time()
    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as fout:
        for i, row in enumerate(rows, 1):
            prompt = tok.apply_chat_template(
                row["messages"], tokenize=False, add_generation_prompt=True,
                enable_thinking=False,
            )
            ids = tok(prompt, add_special_tokens=False).input_ids
            model.reset()
            ts = time.time()
            # NOTE: pymnn C binding defaults max_new_tokens=0 (prefill only);
            # pass the cap explicitly via the optional 2nd arg ("O|i").
            out_ids = model._c_obj.generate(ids, args.max_new_tokens)
            text = tok.decode(out_ids, skip_special_tokens=True)
            try:
                obj = extract_json(text)
            except ValueError:
                obj = None
            if obj is not None:
                repaired, stats = taxonomy.repair_prediction(obj)
                fb = stats["purpose_fallback_count"]
                n_fallback += fb
                rec = {"sample_id": row["sample_id"], "prediction": repaired,
                       "prediction_raw": obj, "purpose_fallback_count": fb}
                n_ok += 1
            else:
                rec = {"sample_id": row["sample_id"], "raw": text}
            fout.write(json.dumps(rec, ensure_ascii=False) + "\n")
            fout.flush()
            elapsed = time.time() - t0
            print(f"[{i}/{len(rows)}] json_ok={n_ok}/{i} fallback={n_fallback} "
                  f"in={len(ids)} out={len(out_ids)} sample={time.time()-ts:.0f}s "
                  f"elapsed={elapsed:.0f}s eta={elapsed / i * (len(rows) - i):.0f}s", flush=True)
    print(f"done: {args.output} json_valid={n_ok}/{len(rows)} fallback={n_fallback}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())