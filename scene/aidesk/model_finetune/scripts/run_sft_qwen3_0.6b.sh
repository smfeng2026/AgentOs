#!/usr/bin/env bash
# Qwen3-0.6B LoRA SFT 启动脚本（model_finetune 所有权）
# 数据：只读 ../6h_cross_app_intent/ds/splits（冻结快照）；权重输出：../model_store/derived/。
# 默认 V4-A；inverse-sqrt 采样须用 --purpose-balance 显式开启。
set -euo pipefail
cd "$(dirname "$0")/.."

export TOKENIZERS_PARALLELISM=false
export PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True

MODEL="${MODEL:-/home/media/projects/llm_train/models/Qwen3-0.6B}"
OUT="${OUT:-../model_store/derived/qwen3-0.6b__v4.3__lora-sft__v4-a}"

exec .venv-train/bin/python scripts/train_sft.py \
  --model "$MODEL" \
  --train-file ../6h_cross_app_intent/ds/splits/train.jsonl \
  --val-file ../6h_cross_app_intent/ds/splits/validation.jsonl \
  --output-dir "$OUT" \
  --max-seq-len 7680 \
  --epochs 3 \
  --batch-size 1 \
  --grad-accum 8 \
  --lr 1e-4 \
  --logging-steps 10 \
  --save-steps 0 \
  --resume \
  "$@"