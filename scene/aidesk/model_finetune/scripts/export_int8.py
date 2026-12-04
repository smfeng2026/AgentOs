#!/usr/bin/env python3
"""Export torchao int8 weight-only version of the merged V4-A model."""
import os
import shutil

import torch
from transformers import AutoModelForCausalLM, AutoTokenizer, TorchAoConfig
from torchao.quantization import Int8WeightOnlyConfig

SRC = "../model_store/derived/qwen3-0.6b__v4.3__merged__bf16"
OUT = "../model_store/derived/qwen3-0.6b__v4.3__torchao__int8"

print("loading merged bf16 + int8 weight-only quantize (cpu)...", flush=True)
qconfig = TorchAoConfig(Int8WeightOnlyConfig())
model = AutoModelForCausalLM.from_pretrained(
    SRC, torch_dtype=torch.bfloat16, quantization_config=qconfig, device_map="cpu"
)
print(f"saving -> {OUT}", flush=True)
model.save_pretrained(OUT, safe_serialization=False)
tok = AutoTokenizer.from_pretrained(SRC)
tok.save_pretrained(OUT)
if os.path.exists(os.path.join(SRC, "protocol.json")):
    shutil.copyfile(os.path.join(SRC, "protocol.json"), os.path.join(OUT, "protocol.json"))
print("done", flush=True)