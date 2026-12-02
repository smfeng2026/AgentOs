#!/usr/bin/env python3
"""用 fine-tuned Qwen3-0.6B LoRA 在 test/challenge/validation 上生成预测。

输出格式与 src/evaluator.py 兼容：
    {"sample_id": "...", "prediction": {...}}       # 解析成功
    {"sample_id": "...", "raw": "..."}              # 解析失败，交由 evaluator 计格式错误

用法：
    .venv-train/bin/python scripts/predict_sft.py \
        --gold ../6h_cross_app_intent/ds/splits/test.jsonl --output ../model_eval/runs/adhoc/pred_test.jsonl
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time

import torch
from peft import PeftModel
from transformers import AutoModelForCausalLM, AutoTokenizer
from transformers.utils import logging as hf_logging

_FT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, _FT_ROOT)
sys.path.insert(0, os.path.join(os.path.dirname(_FT_ROOT), "6h_cross_app_intent"))
from src.taxonomy import Taxonomy
from src.labeling_policy import sft_system_prompt

hf_logging.set_verbosity_error()


def compact_json(obj) -> str:
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"))


def extract_json(text: str):
    text = text.strip()
    text = re.sub(r"^```(?:json)?\s*", "", text)
    text = re.sub(r"\s*```$", "", text)
    try:
        return json.loads(text)
    except Exception:
        pass
    start = text.find("{")
    if start < 0:
        return None
    depth, in_str, esc = 0, False, False
    for i, ch in enumerate(text[start:], start):
        if in_str:
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
            continue
        if ch == '"':
            in_str = True
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                try:
                    return json.loads(text[start:i + 1])
                except Exception:
                    return None
    return None


def load_rows(path: str, system_prompt: str, taxonomy: Taxonomy):
    rows = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            row = json.loads(line)
            if row.get("messages"):
                msgs = list(row["messages"][:-1])
                if msgs and msgs[0].get("role") == "system":
                    msgs[0] = {**msgs[0], "content": sft_system_prompt(taxonomy)}
                else:
                    msgs.insert(0, {"role": "system", "content": system_prompt})
            else:
                msgs = [
                    {"role": "system", "content": system_prompt},
                    {"role": "user", "content": compact_json(row["model_input"])},
                ]
            rows.append({"sample_id": row["sample_id"], "messages": msgs})
    return rows


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("--base", default="/home/media/projects/llm_train/models/Qwen3-0.6B")
    p.add_argument("--adapter", default="../model_store/derived/qwen3-0.6b__v4.3__lora-sft__v4-a/final")
    p.add_argument("--gold", default="../6h_cross_app_intent/ds/splits/test.jsonl")
    p.add_argument("--system-from", default="../6h_cross_app_intent/ds/splits/train.jsonl",
                   help="取 system prompt 的 SFT 文件（自动补充当前 taxonomy）")
    p.add_argument("--taxonomy", default="../6h_cross_app_intent/config/label_taxonomy.yaml")
    p.add_argument("--no-taxonomy-repair", action="store_true",
                   help="保留非法 purpose 原值；默认仅做可审计的 unknown 回退")
    p.add_argument("--output", default="../model_eval/runs/adhoc/pred_test.jsonl")
    p.add_argument("--batch-size", type=int, default=8)
    p.add_argument("--max-new-tokens", type=int, default=1600)
    p.add_argument("--limit", type=int, default=0)
    p.add_argument("--no-thinking", action="store_true", default=True)
    args = p.parse_args()

    with open(args.system_from, encoding="utf-8") as f:
        system_prompt = json.loads(f.readline())["messages"][0]["content"]
    taxonomy = Taxonomy.load(args.taxonomy)
    system_prompt = sft_system_prompt(taxonomy)

    rows = load_rows(args.gold, system_prompt, taxonomy)
    if args.limit:
        rows = rows[: args.limit]

    tok = AutoTokenizer.from_pretrained(args.adapter)
    tok.padding_side = "left"
    if tok.pad_token is None:
        tok.pad_token = tok.eos_token

    base = AutoModelForCausalLM.from_pretrained(
        args.base, torch_dtype=torch.bfloat16, attn_implementation="sdpa"
    )
    model = PeftModel.from_pretrained(base, args.adapter).eval().cuda()

    prompts = [
        tok.apply_chat_template(
            r["messages"], tokenize=False, add_generation_prompt=True,
            enable_thinking=not args.no_thinking,
        )
        for r in rows
    ]

    results = []
    t0 = time.time()
    n_ok = 0
    n_purpose_fallback = 0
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
                    if args.no_taxonomy_repair:
                        repaired, fallback_count = obj, 0
                    else:
                        repaired, repair_stats = taxonomy.repair_prediction(obj)
                        fallback_count = repair_stats["purpose_fallback_count"]
                    n_purpose_fallback += fallback_count
                    rec = {"sample_id": row["sample_id"], "prediction": repaired,
                           "prediction_raw": obj, "purpose_fallback_count": fallback_count}
                    n_ok += 1
                else:
                    rec = {"sample_id": row["sample_id"], "raw": text}
                fout.write(json.dumps(rec, ensure_ascii=False) + "\n")
                fout.flush()
                results.append(rec)
            done = min(start + args.batch_size, len(prompts))
            elapsed = time.time() - t0
            print(f"[{done}/{len(prompts)}] json_ok={n_ok}/{done} "
                  f"purpose_fallback={n_purpose_fallback} "
                  f"elapsed={elapsed:.0f}s eta={elapsed / done * (len(prompts) - done):.0f}s",
                  flush=True)

    print(f"done: {len(results)} -> {args.output}, json_valid={n_ok}/{len(results)}, "
          f"purpose_fallback={n_purpose_fallback}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
