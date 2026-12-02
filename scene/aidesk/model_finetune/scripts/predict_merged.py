#!/usr/bin/env python3
"""Predict with a merged standalone model dir (bf16 or torchao int8).

Same protocol as predict_sft.py: canonical system prompt, non-thinking chat template,
greedy decoding, max_new_tokens=1600, left padding, audited taxonomy repair.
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

import torch
from transformers import AutoModelForCausalLM, AutoTokenizer

from predict_sft import load_rows
from src.labeling_policy import sft_system_prompt
from src.taxonomy import Taxonomy
from src.utils import extract_json


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--model", required=True, help="merged model directory (bf16 or int8)")
    p.add_argument("--gold", default="../6h_cross_app_intent/ds/splits/test.jsonl")
    p.add_argument("--output", required=True)
    p.add_argument("--batch-size", type=int, default=8)
    p.add_argument("--max-new-tokens", type=int, default=1600)
    p.add_argument("--limit", type=int, default=0)
    args = p.parse_args()

    taxonomy = Taxonomy.load()
    system_prompt = sft_system_prompt(taxonomy)
    rows = load_rows(args.gold, system_prompt, taxonomy)
    if args.limit:
        rows = rows[: args.limit]

    tok = AutoTokenizer.from_pretrained(args.model)
    tok.padding_side = "left"
    if tok.pad_token is None:
        tok.pad_token = tok.eos_token

    model = AutoModelForCausalLM.from_pretrained(
        args.model, torch_dtype=torch.bfloat16, attn_implementation="sdpa", device_map="cuda"
    ).eval()

    prompts = [
        tok.apply_chat_template(
            r["messages"], tokenize=False, add_generation_prompt=True, enable_thinking=False
        )
        for r in rows
    ]

    n_ok = n_fallback = 0
    t0 = time.time()
    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as fout:
        for start in range(0, len(prompts), args.batch_size):
            batch_prompts = prompts[start:start + args.batch_size]
            enc = tok(batch_prompts, return_tensors="pt", padding=True,
                      add_special_tokens=False).to("cuda")
            with torch.inference_mode():
                out = model.generate(
                    **enc, max_new_tokens=args.max_new_tokens,
                    do_sample=False, eos_token_id=tok.eos_token_id,
                    pad_token_id=tok.pad_token_id,
                )
            gen_ids = out[:, enc.input_ids.shape[1]:]
            texts = tok.batch_decode(gen_ids, skip_special_tokens=True)
            for row, text in zip(rows[start:start + len(texts)], texts):
                obj = extract_json(text)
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
            done = min(start + args.batch_size, len(prompts))
            elapsed = time.time() - t0
            print(f"[{done}/{len(prompts)}] json_ok={n_ok}/{done} fallback={n_fallback} "
                  f"elapsed={elapsed:.0f}s eta={elapsed / done * (len(prompts) - done):.0f}s",
                  flush=True)
    print(f"done: {args.output} json_valid={n_ok}/{len(rows)} fallback={n_fallback}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())