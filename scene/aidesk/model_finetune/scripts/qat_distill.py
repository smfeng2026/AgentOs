#!/usr/bin/env python3
"""Self-OPD + QAT distillation (arXiv:2611.12311 §5.7 adapted to the intent task).

Teacher: frozen bf16 SFT model (base + LoRA merged).
Student: same weights, fp32 master, INT4 fake-quant (STE) in every forward,
         geometry identical to llmexport --quant_bit 4 --quant_block 64.
Loss:    Top-K Reverse KL between student and teacher distributions at supervised
         (assistant) positions, teacher-forced on gold V5 trajectories (stage 1;
         on-policy student rollouts can be added later for residual failures).

Only the student updates. Export the saved fp32 checkpoint with llmexport
--quant_bit 4 --quant_block 64: the export quantizer uses the same min-max block
math as the training fake-quant, so train/deploy representations match.

Usage:
    .venv-train/bin/python scripts/qat_distill.py \
        --teacher ../model_store/derived/mnn-pocket-0.3b__v4.3__merged__bf16 \
        --output-dir ../model_store/derived/mnn-pocket-0.3b__v4.3__qat-int4__v5-a
Smoke: --max-steps 3
"""
from __future__ import annotations

import argparse
import json
import math
import os
import random
import shutil
import sys
import time

import torch
import torch.nn.functional as F
from torch.overrides import TorchFunctionMode
from safetensors.torch import save_file
from transformers import AutoModelForCausalLM, AutoTokenizer, get_cosine_schedule_with_warmup

_FT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, _FT_ROOT)
sys.path.insert(0, os.path.join(os.path.dirname(_FT_ROOT), "6h_cross_app_intent"))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from src.taxonomy import Taxonomy
from train_sft import SFTDataset


class FakeQuantSTE(torch.autograd.Function):
    """Min-max block quantize-dequantize; STE passthrough gradient.

    Formula mirrors llmexport.py quant_dequant (signed range, asymmetric grid):
      scale=(max-min)/(2^(b-1)-1 ... clip_max-clip_min); q=round((w-min)/scale)+clip_min
    """

    @staticmethod
    def forward(ctx, w, bits, block):
        oc, ic = w.shape
        bs = ic if block == 0 else block
        if ic % bs:
            raise ValueError(f"input dim {ic} not divisible by block {bs}")
        wg = w.reshape(oc, ic // bs, bs)
        mx = wg.max(dim=-1, keepdim=True).values
        mn = wg.min(dim=-1, keepdim=True).values
        offset = 1 << (bits - 1)
        clip_max, clip_min = offset - 1, -offset
        scale = ((mx - mn) / (clip_max - clip_min)).clamp_min(1e-8)
        q = (torch.round((wg - mn) / scale) + clip_min).clamp(clip_min, clip_max)
        return ((q - clip_min) * scale + mn).reshape(oc, ic)

    @staticmethod
    def backward(ctx, grad):
        return grad, None, None


class QATMode(TorchFunctionMode):
    """Fake-quant every F.linear / F.embedding weight (W4A16; activations untouched)."""

    def __init__(self, bits=4, block=64):
        super().__init__()
        self.bits, self.block = bits, block

    def __torch_function__(self, func, types, args=(), kwargs=None):
        kwargs = kwargs or {}
        if func is F.linear:
            x, w = args[0], args[1]
            b = args[2] if len(args) > 2 else kwargs.get("bias")
            return F.linear(x, FakeQuantSTE.apply(w, self.bits, self.block), b)
        if func is F.embedding:
            idx, w = args[0], args[1]
            rest_a = args[2:]
            return F.embedding(idx, FakeQuantSTE.apply(w, self.bits, self.block), *rest_a, **kwargs)
        return func(*args, **kwargs)


def topk_reverse_kl(student_logits, teacher_logits, positions, k):
    """Reverse KL(p_S || q_T) on teacher's top-K support, renormalized; fp32."""
    zs = student_logits[0, :-1][positions].float()
    zt = teacher_logits[0, :-1][positions].float()
    top_idx = zt.topk(k, dim=-1).indices
    zs_k = zs.gather(-1, top_idx)
    zt_k = zt.gather(-1, top_idx)
    log_p = F.log_softmax(zs_k, dim=-1)
    log_q = F.log_softmax(zt_k, dim=-1)
    p = log_p.exp()
    return (p * (log_p - log_q)).sum(-1).mean()


def parse_args():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--teacher", required=True, help="merged bf16 SFT model dir")
    p.add_argument("--train-file", default="../6h_cross_app_intent/ds/splits/train.jsonl")
    p.add_argument("--taxonomy", default="../6h_cross_app_intent/config/label_taxonomy.yaml")
    p.add_argument("--output-dir", required=True)
    p.add_argument("--protocol", default="v5", choices=["v5"])
    p.add_argument("--epochs", type=float, default=2.0)
    p.add_argument("--lr", type=float, default=1e-5)
    p.add_argument("--topk", type=int, default=8)
    p.add_argument("--quant-bit", type=int, default=4)
    p.add_argument("--quant-block", type=int, default=64)
    p.add_argument("--grad-accum", type=int, default=8)
    p.add_argument("--max-seq-len", type=int, default=7680)
    p.add_argument("--max-steps", type=int, default=-1)
    p.add_argument("--warmup-ratio", type=float, default=0.03)
    p.add_argument("--logging-steps", type=int, default=10)
    p.add_argument("--seed", type=int, default=42)
    return p.parse_args()


def main():
    args = parse_args()
    torch.manual_seed(args.seed)
    random.seed(args.seed)
    torch.backends.cuda.matmul.allow_tf32 = True
    os.makedirs(args.output_dir, exist_ok=True)

    tok = AutoTokenizer.from_pretrained(args.teacher)
    tax = Taxonomy.load(args.taxonomy)
    ds = SFTDataset(args.train_file, tok, args.max_seq_len, tax, 1.0, protocol=args.protocol)

    teacher = AutoModelForCausalLM.from_pretrained(
        args.teacher, torch_dtype=torch.bfloat16, attn_implementation="sdpa").cuda().eval()
    teacher.config.use_cache = False
    for p in teacher.parameters():
        p.requires_grad_(False)

    student = AutoModelForCausalLM.from_pretrained(
        args.teacher, torch_dtype=torch.float32, attn_implementation="sdpa").cuda().train()
    student.config.use_cache = False
    n_train = sum(p.numel() for p in student.parameters())
    print(f"[qat] student trainable params: {n_train/1e6:.0f}M", flush=True)

    steps_per_epoch = math.ceil(len(ds) / args.grad_accum)
    total_steps = int(steps_per_epoch * args.epochs)
    if args.max_steps > 0:
        total_steps = min(total_steps, args.max_steps)
    opt = torch.optim.AdamW(student.parameters(), lr=args.lr, weight_decay=0.0)
    sched = get_cosine_schedule_with_warmup(opt, int(total_steps * args.warmup_ratio), total_steps)
    qat = QATMode(args.quant_bit, args.quant_block)

    order = list(range(len(ds)))
    rng = random.Random(args.seed)
    step = 0
    t0 = time.time()
    run_loss, run_n = 0.0, 0
    done = False
    for epoch in range(math.ceil(args.epochs)):
        rng.shuffle(order)
        for idx in order:
            s = ds[idx]
            ids = torch.tensor([s["input_ids"]], device="cuda")
            labels = torch.tensor([s["labels"]], device="cuda")
            positions = (labels[0, 1:] != -100).nonzero(as_tuple=True)[0]
            if positions.numel() == 0:
                continue
            with torch.autocast("cuda", dtype=torch.bfloat16):
                with torch.no_grad():
                    t_logits = teacher(ids).logits
                with qat:
                    s_logits = student(ids).logits
                loss = topk_reverse_kl(s_logits, t_logits, positions, args.topk)
            (loss / args.grad_accum).backward()
            run_loss += loss.item()
            run_n += 1
            if (idx + 1) % args.grad_accum == 0 or (idx + 1) == len(order):
                torch.nn.utils.clip_grad_norm_(student.parameters(), 1.0)
                opt.step()
                sched.step()
                opt.zero_grad(set_to_none=True)
                step += 1
                if step % args.logging_steps == 0:
                    el = time.time() - t0
                    print(f"[qat] step {step}/{total_steps} loss={run_loss/max(run_n,1):.4f} "
                          f"lr={sched.get_last_lr()[0]:.2e} elapsed={el:.0f}s "
                          f"eta={el/step*(total_steps-step):.0f}s", flush=True)
                    run_loss, run_n = 0.0, 0
                if step >= total_steps:
                    done = True
                    break
        if done:
            break

    # Save fp32 student (export quantizer re-derives the same grid from these weights).
    print(f"[qat] saving -> {args.output_dir}", flush=True)
    sd = {k: v.detach().cpu().contiguous() for k, v in student.state_dict().items()}
    save_file(sd, os.path.join(args.output_dir, "model.safetensors"))
    for f in ("config.json", "generation_config.json", "tokenizer.json", "tokenizer_config.json",
              "special_tokens_map.json", "added_tokens.json", "vocab.json", "merges.txt",
              "chat_template.jinja", "protocol.json"):
        src = os.path.join(args.teacher, f)
        if os.path.exists(src):
            shutil.copyfile(src, os.path.join(args.output_dir, f))
    meta = {"method": "self_opd_qat_stage1_teacher_forced", "teacher": os.path.abspath(args.teacher),
            "quant_bit": args.quant_bit, "quant_block": args.quant_block, "topk": args.topk,
            "lr": args.lr, "epochs": args.epochs, "steps": step, "grad_accum": args.grad_accum,
            "protocol": args.protocol, "seed": args.seed,
            "export_cmd": f"llmexport.py --path {os.path.abspath(args.output_dir)} --export mnn "
                          f"--quant_bit {args.quant_bit} --quant_block {args.quant_block}"}
    with open(os.path.join(args.output_dir, "qat_distill_config.json"), "w", encoding="utf-8") as f:
        json.dump(meta, f, ensure_ascii=False, indent=2)
    print(f"[qat] done: {step} steps, {time.time()-t0:.0f}s", flush=True)


if __name__ == "__main__":
    main()