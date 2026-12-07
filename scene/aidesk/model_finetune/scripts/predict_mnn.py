#!/usr/bin/env python3
"""Predict with the MNN export, same protocol as predict_sft.py.

Prompt construction uses the HF tokenizer + canonical system prompt + non-thinking
chat template (identical to training/SFT inference); token ids are fed directly to
MNN Llm.generate, bypassing MNN's internal chat template. Greedy.

--protocol v5 enables the compact protocol (docs/输入输出协议优化方案.md): compact input,
derived output restored to business JSON before evaluation. The artifact must carry a
matching protocol.json. Per-sample prefill/decode split timing is printed for benchmarks.
"""
from __future__ import annotations

import argparse
import gc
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
from src.taxonomy import Taxonomy
from src.utils import extract_json
from ftsrc.protocol_io import (
    PROTOCOLS, DEFAULT_MAX_NEW_TOKENS, check_protocol_guard, finalize_record, system_prompt_for,
)


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--model", default="../model_store/derived/qwen3-0.6b__v4.3__mnn__int8")
    p.add_argument("--tokenizer", default="../model_store/derived/qwen3-0.6b__v4.3__merged__bf16")
    p.add_argument("--gold", default="../6h_cross_app_intent/ds/splits/test.jsonl")
    p.add_argument("--output", required=True)
    p.add_argument("--max-new-tokens", type=int, default=0,
                   help="0 = 按协议取默认（v4:1600, v5:800）")
    p.add_argument("--repetition-penalty", type=float, default=1.0,
                   help=">1 抑制重复循环（建议 1.05~1.1）")
    p.add_argument("--protocol", choices=list(PROTOCOLS), default="v4",
                   help="v5=紧凑协议；须与模型目录的 protocol.json 一致")
    p.add_argument("--lora", default=None,
                   help="split LoRA 文件名（相对模型目录，如 lora.mnn）；基座保持原样（如官方 QAT INT4）")
    p.add_argument("--threads", type=int, default=8)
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

    tok = AutoTokenizer.from_pretrained(args.tokenizer)
    # NOTE: in this MNN snapshot sampler_type="greedy" SKIPS the penalty step entirely
    # (sampler.cpp: "no filtering steps needed"). Greedy + repetition penalty requires
    # mixed pipeline ["penalty"] with penalty_sampler="greedy" (argmax select).
    sampler_cfg = ({"sampler_type": "mixed", "mixed_samplers": ["penalty"],
                    "penalty_sampler": "greedy"}
                   if args.repetition_penalty > 1.0 else {"sampler_type": "greedy"})
    base_model = mnn_llm.create(os.path.join(args.model, "config.json"))
    ok = base_model.set_config({
        **sampler_cfg,
        "max_new_tokens": args.max_new_tokens,
        "thread_num": args.threads,
        "repetition_penalty": args.repetition_penalty,
    })
    print(f"set_config ok={ok}", flush=True)
    base_model.load()
    print("model loaded", flush=True)
    model = base_model
    if args.lora:
        # create_lora resolves the path relative to the config dir (C++ concatenates).
        if not os.path.exists(os.path.join(args.model, args.lora)):
            raise SystemExit(f"lora file not found in model dir: {args.lora}")
        model = base_model.create_lora(args.lora)
        model.set_config({
            **sampler_cfg,
            "max_new_tokens": args.max_new_tokens,
            "thread_num": args.threads,
            "repetition_penalty": args.repetition_penalty,
        })
        print(f"split lora applied: {args.lora}", flush=True)

    n_ok = n_fallback = 0
    sum_prefill = sum_decode = 0.0
    prev_prefill_us = prev_decode_us = 0  # raw generate() accumulates; report per-sample deltas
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
            ctx = model.context
            prefill_s = (ctx.prefill_us - prev_prefill_us) / 1e6
            decode_s = (ctx.decode_us - prev_decode_us) / 1e6
            prev_prefill_us, prev_decode_us = ctx.prefill_us, ctx.decode_us
            sum_prefill += prefill_s
            sum_decode += decode_s
            text = tok.decode(out_ids, skip_special_tokens=True)
            obj = extract_json(text)
            rec, ok_i, fb = finalize_record(
                row["sample_id"], obj, text, row["model_input"], args.protocol, taxonomy)
            n_ok += ok_i
            n_fallback += fb
            fout.write(json.dumps(rec, ensure_ascii=False) + "\n")
            fout.flush()
            elapsed = time.time() - t0
            print(f"[{i}/{len(rows)}] json_ok={n_ok}/{i} fallback={n_fallback} "
                  f"in={len(ids)} out={len(out_ids)} sample={time.time()-ts:.0f}s "
                  f"prefill={prefill_s:.1f}s decode={decode_s:.1f}s "
                  f"elapsed={elapsed:.0f}s eta={elapsed / i * (len(rows) - i):.0f}s", flush=True)
    n = len(rows)
    print(f"done: {args.output} json_valid={n_ok}/{n} fallback={n_fallback} "
          f"avg_prefill={sum_prefill/n:.1f}s avg_decode={sum_decode/n:.1f}s", flush=True)
    # Explicit teardown order: the split-LoRA instance holds a raw pointer to the base
    # module; interpreter-shutdown GC order can segfault. Destroy lora first, then base.
    # Context objects also pin the C++ Llm wrapper — release them before the models.
    try:
        del ctx
    except NameError:
        pass
    del model
    gc.collect()
    if args.lora:
        del base_model
        gc.collect()
    return 0


if __name__ == "__main__":
    sys.exit(main())