#!/usr/bin/env python3
"""Qwen3-0.6B SFT 训练脚本（LoRA / 全参）。

数据格式：splits/*.jsonl 中 ``{"messages": [system, user, assistant]}``。
只在 assistant 回复上计算 loss，system/user 前缀全部 mask 为 -100。

用法：
    .venv-train/bin/python scripts/train_sft.py \
        --train-file ../6h_cross_app_intent/ds/splits/train.jsonl \
        --val-file ../6h_cross_app_intent/ds/splits/validation.jsonl \
        --output-dir ../model_store/derived/qwen3-0.6b__v4.3__lora-sft__v4-a

冒烟测试：
    ... --max-steps 20 --output-dir outputs/smoke

V5 紧凑协议（docs/输入输出协议优化方案.md）：
    ... --protocol v5 --output-dir ../model_store/derived/qwen3-0.6b__v4.3__lora-sft__v5-a
    训练前把业务 JSON 转换为紧凑视图（源 splits 不动），转换结果落盘 output-dir/sft_*_v5.jsonl
    供审计；protocol.json 记录协议版本/转换器 SHA，随导出链传递供 predict_* 校验。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import random
import sys
from collections import Counter
from typing import Any

import torch
from peft import LoraConfig, get_peft_model
from torch.utils.data import Dataset, WeightedRandomSampler
from transformers import (
    AutoModelForCausalLM,
    AutoTokenizer,
    Trainer,
    TrainingArguments,
    set_seed,
)
# Allow direct execution as `python scripts/train_sft.py` from the project root.
_FT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, _FT_ROOT)
sys.path.insert(0, os.path.join(os.path.dirname(_FT_ROOT), "6h_cross_app_intent"))

from src.taxonomy import Taxonomy
from ftsrc.sft_audit import audit_sft_splits
from src.labeling_policy import sft_system_prompt, sft_system_prompt_v5
from src.compact_protocol import PROTOCOL_VERSION, compress_input, derive_output, protocol_metadata
from ftsrc.sft_loss import build_label_weights, weighted_causal_lm_loss


class SFTDataset(Dataset):
    def __init__(self, path: str, tokenizer, max_seq_len: int, taxonomy: Taxonomy,
                 purpose_weight: float = 1.0, protocol: str = "v4", rel_weight: float = 1.0):
        self.samples: list[dict[str, list[int]]] = []
        self.purposes: list[set[str]] = []
        self.intent_counts: list[int] = []
        self.purpose_counts = Counter()
        self.truncated_samples = 0
        self.truncated_supervised_tokens = 0
        self.protocol = protocol
        self.rel_weight = rel_weight
        self.system_prompt = (sft_system_prompt_v5(taxonomy) if protocol == "v5"
                              else sft_system_prompt(taxonomy))
        # V5: converted training view, dumped by main() for audit/reproducibility.
        self.converted_rows: list[dict] = []
        with open(path, encoding="utf-8") as f:
            for line_no, line in enumerate(f, 1):
                line = line.strip()
                if not line:
                    continue
                row = json.loads(line)
                msgs = row.get("messages")
                if not msgs:
                    continue
                try:
                    target = json.loads(msgs[-1]["content"])
                    intents = target["intents"]
                except Exception as exc:
                    raise ValueError(f"{path}:{line_no}: invalid assistant JSON") from exc
                sample_purposes = set()
                for intent in intents:
                    category, purpose = intent.get("category"), intent.get("purpose")
                    if not taxonomy.valid_purpose(category, purpose):
                        raise ValueError(
                            f"{path}:{line_no}: illegal category-purpose pair {category!r}/{purpose!r}"
                        )
                    sample_purposes.add(purpose)
                    self.purpose_counts[purpose] += 1
                self.purposes.append(sample_purposes)
                self.intent_counts.append(len(intents))
                if self.protocol == "v5":
                    # Pre-training conversion (docs/输入输出协议优化方案.md §5): business JSON ->
                    # compact protocol view. Source splits stay frozen; gold is untouched.
                    try:
                        model_input = json.loads(msgs[-2]["content"])
                        derived = derive_output(target, model_input)
                    except Exception as exc:
                        raise ValueError(f"{path}:{line_no}: V5 protocol conversion failed") from exc
                    msgs = [
                        {"role": "system", "content": self.system_prompt},
                        {"role": "user", "content": json.dumps(
                            compress_input(model_input), ensure_ascii=False, separators=(",", ":"))},
                        {"role": "assistant", "content": json.dumps(
                            derived, ensure_ascii=False, separators=(",", ":"))},
                    ]
                    self.converted_rows.append(
                        {"sample_id": row.get("sample_id", f"{os.path.basename(path)}:{line_no}"),
                         "messages": msgs}
                    )
                self.samples.append(
                    self._encode(msgs, tokenizer, max_seq_len, taxonomy, purpose_weight)
                )
        if not self.samples:
            raise ValueError(f"no usable samples in {path}")
        n_tok = sum(len(s["input_ids"]) for s in self.samples)
        n_sup = sum(sum(1 for x in s["labels"] if x != -100) for s in self.samples)
        print(
            f"[data] {path}: {len(self.samples)} samples, "
            f"avg tokens={n_tok / len(self.samples):.0f}, "
            f"avg supervised tokens={n_sup / len(self.samples):.0f}, "
            f"truncated={self.truncated_samples}, "
            f"truncated_supervised_tokens={self.truncated_supervised_tokens}",
            flush=True,
        )

        # Inverse-sqrt support weighting: rare purposes are seen more often without materialising
        # another copy of the dataset. Zero-support purposes cannot be recovered by oversampling;
        # they are explicitly listed in taxonomy_audit.json and still supplied by the prompt.
        raw_weights = []
        for purposes in self.purposes:
            support = min((self.purpose_counts[p] for p in purposes), default=0)
            raw_weights.append(1.0 / math.sqrt(max(support, 1)))
        mean_weight = sum(raw_weights) / len(raw_weights)
        self.sample_weights = [w / mean_weight for w in raw_weights]

    def _encode(self, msgs: list[dict[str, str]], tokenizer, max_seq_len: int,
                taxonomy: Taxonomy, purpose_weight: float = 1.0) -> dict[str, list[int]]:
        msgs = list(msgs)
        if msgs and msgs[0].get("role") == "system":
            msgs[0] = {**msgs[0], "content": self.system_prompt}
        full_text = tokenizer.apply_chat_template(
            msgs, tokenize=False, add_generation_prompt=False, enable_thinking=False
        )
        prompt_text = tokenizer.apply_chat_template(
            msgs[:-1], tokenize=False, add_generation_prompt=True, enable_thinking=False
        )
        encoded = tokenizer(full_text, add_special_tokens=False, return_offsets_mapping=True)
        input_ids = encoded.input_ids
        offsets = encoded.offset_mapping
        prompt_ids = tokenizer(prompt_text, add_special_tokens=False).input_ids

        if input_ids[: len(prompt_ids)] != prompt_ids:
            raise RuntimeError("prompt tokens are not a prefix of the full sequence")

        labels = [-100] * len(prompt_ids) + input_ids[len(prompt_ids):]
        assistant_text = msgs[-1]["content"]
        assistant_start = full_text.rfind(assistant_text)
        if assistant_start < 0:
            raise RuntimeError("assistant content not found in chat template output")
        weights = build_label_weights(labels, offsets, assistant_start, assistant_text,
                                      purpose_weight, rel_weight=self.rel_weight)

        if len(input_ids) > max_seq_len:
            if any(i >= max_seq_len and w > 1.0 for i, w in enumerate(weights)):
                raise RuntimeError("weighted span (purpose/rel) would be truncated; increase max_seq_len")
            self.truncated_samples += 1
            self.truncated_supervised_tokens += sum(x != -100 for x in labels[max_seq_len:])
            input_ids = input_ids[:max_seq_len]
            labels = labels[:max_seq_len]
            weights = weights[:max_seq_len]

        return {
            "input_ids": input_ids,
            "labels": labels,
            "attention_mask": [1] * len(input_ids),
            "label_weights": weights,
        }

    def __len__(self) -> int:
        return len(self.samples)

    def __getitem__(self, idx: int) -> dict[str, list[int]]:
        return self.samples[idx]


def combine_sample_weights(base_weights, intent_counts, multi_intent_boost):
    """Multi-intent oversampling (no data change): samples with >=2 intents get boost x weight.

    boost<=1 returns base weights unchanged. Result is mean-normalized.
    """
    if multi_intent_boost <= 1.0:
        return list(base_weights)
    ws = [w * (multi_intent_boost if n >= 2 else 1.0)
          for w, n in zip(base_weights, intent_counts)]
    mean = sum(ws) / len(ws)
    return [w / mean for w in ws]


class PurposeBalancedTrainer(Trainer):
    """Optional purpose-weighted loss, inverse-sqrt sampling and multi-intent oversampling."""

    def __init__(self, *args, purpose_balance=False, purpose_loss_weight=1.0,
                 multi_intent_boost=1.0, rel_loss_weight=1.0, **kwargs):
        super().__init__(*args, **kwargs)
        self.purpose_balance = purpose_balance
        self.purpose_loss_weight = float(purpose_loss_weight)
        self.multi_intent_boost = float(multi_intent_boost)
        self.rel_loss_weight = float(rel_loss_weight)

    def _get_train_sampler(self, *args, **kwargs):
        if not self.purpose_balance and self.multi_intent_boost <= 1.0:
            return super()._get_train_sampler(*args, **kwargs)
        ds = self.train_dataset
        base = ds.sample_weights if self.purpose_balance else [1.0] * len(ds)
        weights = combine_sample_weights(base, ds.intent_counts, self.multi_intent_boost)
        generator = torch.Generator()
        generator.manual_seed(self.args.data_seed)
        return WeightedRandomSampler(
            weights,
            num_samples=len(ds),
            replacement=True,
            generator=generator,
        )

    def compute_loss(self, model, inputs, return_outputs=False, **kwargs):
        weights = inputs.pop("label_weights", None)
        labels = inputs.get("labels")
        outputs = model(**inputs)
        logits = outputs.logits if hasattr(outputs, "logits") else outputs[0]
        if model.training and weights is not None and (
                self.purpose_loss_weight != 1.0 or self.rel_loss_weight != 1.0):
            loss = weighted_causal_lm_loss(logits, labels, weights)
        else:
            shift_logits = logits[..., :-1, :].contiguous()
            shift_labels = labels[..., 1:].contiguous()
            loss = torch.nn.functional.cross_entropy(
                shift_logits.view(-1, shift_logits.size(-1)),
                shift_labels.view(-1),
                ignore_index=-100,
            )
        return (loss, outputs) if return_outputs else loss


class PadCollator:
    def __init__(self, pad_token_id: int):
        self.pad_token_id = pad_token_id

    def __call__(self, features: list[dict[str, Any]]) -> dict[str, torch.Tensor]:
        max_len = max(len(f["input_ids"]) for f in features)
        batch = {"input_ids": [], "labels": [], "attention_mask": [], "label_weights": []}
        for f in features:
            pad = max_len - len(f["input_ids"])
            batch["input_ids"].append(f["input_ids"] + [self.pad_token_id] * pad)
            batch["labels"].append(f["labels"] + [-100] * pad)
            batch["attention_mask"].append(f["attention_mask"] + [0] * pad)
            batch["label_weights"].append(f.get("label_weights", [1.0] * len(f["input_ids"])) + [0.0] * pad)
        out = {k: torch.tensor(v, dtype=torch.long) for k, v in batch.items() if k != "label_weights"}
        out["label_weights"] = torch.tensor(batch["label_weights"], dtype=torch.float)
        return out


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("--model", default="/home/media/projects/llm_train/models/Qwen3-0.6B")
    p.add_argument("--taxonomy", default="../6h_cross_app_intent/config/label_taxonomy.yaml")
    p.add_argument("--train-file", default="../6h_cross_app_intent/ds/splits/train.jsonl")
    p.add_argument("--val-file", default="../6h_cross_app_intent/ds/splits/validation.jsonl")
    p.add_argument("--holdout-files", nargs="+",
                   default=["../6h_cross_app_intent/ds/splits/test.jsonl", "../6h_cross_app_intent/ds/splits/challenge_test.jsonl"],
                   help="仅审计 purpose 覆盖，不把留出输入用于训练")
    p.add_argument("--allow-unseen-purpose", action="store_true",
                   help="仅用于泛化研究：允许留出 purpose 组合在训练集零覆盖")
    p.add_argument("--output-dir", default="../model_store/derived/qwen3-0.6b__v4.3__lora-sft__v4-a")
    p.add_argument("--max-seq-len", type=int, default=7680)
    p.add_argument("--epochs", type=float, default=3.0)
    p.add_argument("--batch-size", type=int, default=1)
    p.add_argument("--grad-accum", type=int, default=8)
    p.add_argument("--lr", type=float, default=1e-4)
    p.add_argument("--warmup-ratio", type=float, default=0.03)
    p.add_argument("--weight-decay", type=float, default=0.0)
    p.add_argument("--logging-steps", type=int, default=10)
    p.add_argument("--save-steps", type=int, default=0, help="0 = save per epoch")
    p.add_argument("--max-steps", type=int, default=-1)
    p.add_argument("--seed", type=int, default=42)
    p.add_argument("--lora-r", type=int, default=16)
    p.add_argument("--lora-alpha", type=int, default=32)
    p.add_argument("--lora-dropout", type=float, default=0.05)
    p.add_argument("--full-ft", action="store_true", help="全参微调（默认 LoRA）")
    p.add_argument("--purpose-balance", action="store_true",
                   help="实验选项：开启 purpose 稀有类 inverse-sqrt 加权采样（默认关闭）")
    p.add_argument("--multi-intent-boost", type=float, default=1.0,
                   help="多意图样本(>=2 intents)采样权重倍数；1=关闭。建议 3~4（不动数据）")
    p.add_argument("--purpose-loss-weight", type=float, default=1.0,
                   help="purpose value token loss 权重；V4-A=1，V4-B 建议 5")
    p.add_argument("--rel-loss-weight", type=float, default=1.0,
                   help="rel 段(s/r/c 事件关系) token loss 权重；Pocket 证据边界强化建议 3~5")
    p.add_argument("--protocol", choices=["v4", "v5"], default="v4",
                   help="v5=紧凑协议（训练前转换，源 splits 不动；见 docs/输入输出协议优化方案.md）")
    p.add_argument("--resume", action="store_true")
    p.add_argument("--no-eval", action="store_true")
    return p.parse_args()


def main() -> None:
    args = parse_args()
    taxonomy = Taxonomy.load(args.taxonomy)
    preflight = audit_sft_splits(
        args.train_file, args.val_file, args.holdout_files, taxonomy
    )
    os.makedirs(args.output_dir, exist_ok=True)
    preflight_path = os.path.join(args.output_dir, "sft_preflight.json")
    with open(preflight_path, "w", encoding="utf-8") as f:
        json.dump(preflight, f, ensure_ascii=False, indent=2)
    if not preflight["ok"] and not args.allow_unseen_purpose:
        raise SystemExit(
            "SFT preflight blocked training; fix dataset coverage or use the explicit research override. "
            f"See {preflight_path}: {preflight['errors']}"
        )

    set_seed(args.seed)
    random.seed(args.seed)
    torch.backends.cuda.matmul.allow_tf32 = True
    torch.backends.cudnn.allow_tf32 = True

    tokenizer = AutoTokenizer.from_pretrained(args.model, trust_remote_code=True)
    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token
    tokenizer.padding_side = "right"

    train_ds = SFTDataset(args.train_file, tokenizer, args.max_seq_len, taxonomy,
                          args.purpose_loss_weight, protocol=args.protocol,
                          rel_weight=args.rel_loss_weight)
    val_ds = (
        SFTDataset(args.val_file, tokenizer, args.max_seq_len, taxonomy,
                   args.purpose_loss_weight, protocol=args.protocol,
                   rel_weight=args.rel_loss_weight)
        if args.val_file and os.path.exists(args.val_file)
        else None
    )

    os.makedirs(args.output_dir, exist_ok=True)
    prompt_sha = hashlib.sha256(train_ds.system_prompt.encode("utf-8")).hexdigest()
    proto_meta = {"protocol_version": PROTOCOL_VERSION if args.protocol == "v5" else "v4",
                  **({"converter_sha256": protocol_metadata()["converter_sha256"]}
                     if args.protocol == "v5" else {}),
                  "prompt_sha256": prompt_sha}
    if args.protocol == "v5":
        # Audit/reproducibility snapshot of what the model actually trains on.
        for name, ds in (("sft_train_v5.jsonl", train_ds), ("sft_validation_v5.jsonl", val_ds)):
            if ds is None:
                continue
            with open(os.path.join(args.output_dir, name), "w", encoding="utf-8") as f:
                for row in ds.converted_rows:
                    f.write(json.dumps(row, ensure_ascii=False) + "\n")
        print(f"[protocol] v5 converted view dumped -> {args.output_dir}/sft_*_v5.jsonl", flush=True)
    with open(os.path.join(args.output_dir, "protocol.json"), "w", encoding="utf-8") as f:
        json.dump(proto_meta, f, ensure_ascii=False, indent=2)
    all_pairs = {(category, purpose) for category, purposes in taxonomy.purpose.items()
                 for purpose in purposes}
    # The key audit is purpose support; exact category-purpose validity was already enforced per row.
    taxonomy_audit = {
        "prompt_sha256": prompt_sha,
        "protocol": proto_meta,
        "purpose_loss_weight": args.purpose_loss_weight,
        "rel_loss_weight": args.rel_loss_weight,
        "train_purpose_counts": dict(sorted(train_ds.purpose_counts.items())),
        "validation_purpose_counts": dict(sorted(val_ds.purpose_counts.items())) if val_ds else {},
        "missing_train_purposes": sorted({p for _, p in all_pairs} - set(train_ds.purpose_counts)),
        "rare_train_purposes": {p: n for p, n in sorted(train_ds.purpose_counts.items()) if n < 30},
        "purpose_balance": args.purpose_balance,
        "multi_intent_boost": args.multi_intent_boost,
        "multi_intent_train_samples": sum(1 for n in train_ds.intent_counts if n >= 2),
        "weighting": "inverse_sqrt_support",
        "sample_weight_min": min(train_ds.sample_weights),
        "sample_weight_max": max(train_ds.sample_weights),
        "truncated_train_samples": train_ds.truncated_samples,
        "truncated_train_supervised_tokens": train_ds.truncated_supervised_tokens,
        "truncated_validation_samples": val_ds.truncated_samples if val_ds else 0,
    }
    with open(os.path.join(args.output_dir, "taxonomy_audit.json"), "w", encoding="utf-8") as f:
        json.dump(taxonomy_audit, f, ensure_ascii=False, indent=2)
    print(f"[taxonomy] audit -> {args.output_dir}/taxonomy_audit.json", flush=True)
    print(f"[taxonomy] missing train purposes: {taxonomy_audit['missing_train_purposes']}", flush=True)

    model = AutoModelForCausalLM.from_pretrained(
        args.model,
        torch_dtype=torch.bfloat16,
        attn_implementation="sdpa",
        trust_remote_code=True,
    )
    model.config.use_cache = False
    model.enable_input_require_grads()
    if not args.full_ft:
        lora_cfg = LoraConfig(
            r=args.lora_r,
            lora_alpha=args.lora_alpha,
            lora_dropout=args.lora_dropout,
            bias="none",
            task_type="CAUSAL_LM",
            target_modules=[
                "q_proj", "k_proj", "v_proj", "o_proj",
                "gate_proj", "up_proj", "down_proj",
            ],
        )
        model = get_peft_model(model, lora_cfg)
        model.print_trainable_parameters()

    save_strategy = "steps" if args.save_steps > 0 else "epoch"
    eval_strategy = "no" if (args.no_eval or val_ds is None) else save_strategy

    targs = TrainingArguments(
        output_dir=args.output_dir,
        num_train_epochs=args.epochs,
        max_steps=args.max_steps,
        per_device_train_batch_size=args.batch_size,
        per_device_eval_batch_size=args.batch_size,
        gradient_accumulation_steps=args.grad_accum,
        learning_rate=args.lr,
        warmup_ratio=args.warmup_ratio,
        weight_decay=args.weight_decay,
        lr_scheduler_type="cosine",
        logging_steps=args.logging_steps,
        save_strategy=save_strategy,
        save_steps=args.save_steps if args.save_steps > 0 else 500,
        eval_strategy=eval_strategy,
        eval_steps=args.save_steps if args.save_steps > 0 else 500,
        bf16=True,
        gradient_checkpointing=True,
        gradient_checkpointing_kwargs={"use_reentrant": False},
        optim="adamw_torch",
        report_to="none",
        remove_unused_columns=False,
        save_total_limit=2,
        seed=args.seed,
        data_seed=args.seed,
        dataloader_num_workers=2,
        logging_first_step=True,
    )

    trainer = PurposeBalancedTrainer(
        model=model,
        args=targs,
        train_dataset=train_ds,
        eval_dataset=val_ds,
        data_collator=PadCollator(tokenizer.pad_token_id),
        processing_class=tokenizer,
        purpose_balance=args.purpose_balance,
        purpose_loss_weight=args.purpose_loss_weight,
        multi_intent_boost=args.multi_intent_boost,
        rel_loss_weight=args.rel_loss_weight,
    )

    resume = args.resume
    last_ckpt = os.path.join(args.output_dir, "checkpoint-*")
    import glob

    if resume and not glob.glob(last_ckpt):
        resume = False

    print(f"[train] start, output={args.output_dir}, resume={resume}", flush=True)
    trainer.train(resume_from_checkpoint=resume)

    final_dir = os.path.join(args.output_dir, "final")
    trainer.save_model(final_dir)
    tokenizer.save_pretrained(final_dir)
    with open(os.path.join(final_dir, "protocol.json"), "w", encoding="utf-8") as f:
        json.dump(proto_meta, f, ensure_ascii=False, indent=2)
    metrics = trainer.evaluate() if (val_ds is not None and not args.no_eval) else {}
    with open(os.path.join(final_dir, "train_metrics.json"), "w", encoding="utf-8") as f:
        json.dump(
            {"train_metrics": trainer.state.log_history, "final_eval": metrics,
             "args": vars(args),
             "prompt_sha256": prompt_sha,
             "protocol": proto_meta},
            f, ensure_ascii=False, indent=2,
        )
    print(f"[train] done -> {final_dir}", flush=True)
    if metrics:
        print(f"[train] final eval: {metrics}", flush=True)


if __name__ == "__main__":
    sys.exit(main())
