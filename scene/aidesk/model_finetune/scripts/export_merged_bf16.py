#!/usr/bin/env python3
"""Merge V4-A LoRA into Qwen3-0.6B base and export a standalone bf16 model directory."""
import os
import shutil

import torch
from transformers import AutoModelForCausalLM, AutoTokenizer
from peft import PeftModel

BASE = "/home/media/projects/llm_train/models/Qwen3-0.6B"
ADAPTER = "../model_store/derived/qwen3-0.6b__v4.3__lora-sft__v4-a/final"
OUT = "../model_store/derived/qwen3-0.6b__v4.3__merged__bf16"

print("loading base (cpu, bf16)...", flush=True)
model = AutoModelForCausalLM.from_pretrained(BASE, torch_dtype=torch.bfloat16, device_map="cpu")
print("loading adapter + merge...", flush=True)
model = PeftModel.from_pretrained(model, ADAPTER)
model = model.merge_and_unload()
print(f"saving -> {OUT}", flush=True)
model.save_pretrained(OUT, safe_serialization=True)
tok = AutoTokenizer.from_pretrained(BASE)
tok.save_pretrained(OUT)
# Protocol lineage travels with the artifact (predict_* guard reads it).
if os.path.exists(os.path.join(ADAPTER, "protocol.json")):
    shutil.copyfile(os.path.join(ADAPTER, "protocol.json"), os.path.join(OUT, "protocol.json"))
print("done", flush=True)