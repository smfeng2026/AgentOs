#!/usr/bin/env bash
# Qwen3-0.6B LoRA SFT 启动脚本
# 数据：当前 ds/splits；先执行 category-purpose 覆盖审计，不达标则拒绝训练。
# 默认仅启用 taxonomy 约束；inverse-sqrt 采样须用 --purpose-balance 显式开启。
set -euo pipefail
cd "$(dirname "$0")/.."

export TOKENIZERS_PARALLELISM=false
export PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True

MODEL="${MODEL:-/home/media/projects/llm_train/models/Qwen3-0.6B}"
OUT="${OUT:-outputs/qwen3-0.6b-sft-v4-a}"

exec .venv-train/bin/python scripts/train_sft.py \
  --model "$MODEL" \
  --train-file ds/splits/train.jsonl \
  --val-file ds/splits/validation.jsonl \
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
