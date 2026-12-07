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
from src.taxonomy import Taxonomy
from src.utils import extract_json
from ftsrc.protocol_io import (
    PROTOCOLS, DEFAULT_MAX_NEW_TOKENS, check_protocol_guard, finalize_record, system_prompt_for,
)


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--model", required=True, help="merged model directory (bf16 or int8)")
    p.add_argument("--gold", default="../6h_cross_app_intent/ds/splits/test.jsonl")
    p.add_argument("--output", required=True)
    p.add_argument("--batch-size", type=int, default=8)
    p.add_argument("--max-new-tokens", type=int, default=0,
                   help="0 = 按协议取默认（v4:1600, v5:800）")
    p.add_argument("--repetition-penalty", type=float, default=1.0,
                   help=">1 抑制重复循环（建议 1.05~1.1）")
    p.add_argument("--protocol", choices=list(PROTOCOLS), default="v4",
                   help="v5=紧凑协议；须与模型目录的 protocol.json 一致")
    p.add_argument("--limit", type=int, default=0)
    args = p.parse_args()

    check_protocol_guard(args.model, args.protocol)
    if not args.max_new_tokens:
        args.max_new_tokens = DEFAULT_MAX_NEW_TOKENS[args.protocol]
    taxonomy = Taxonomy.load()
    system_prompt = system_prompt_for(taxonomy, args.protocol)
    rows = load_rows(args.gold, system_prompt, taxonomy, protocol=args.protocol)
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
                    repetition_penalty=args.repetition_penalty,
                )
            gen_ids = out[:, enc.input_ids.shape[1]:]
            texts = tok.batch_decode(gen_ids, skip_special_tokens=True)
            for row, text in zip(rows[start:start + len(texts)], texts):
                obj = extract_json(text)
                rec, ok_i, fb = finalize_record(
                    row["sample_id"], obj, text, row["model_input"], args.protocol, taxonomy)
                n_ok += ok_i
                n_fallback += fb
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