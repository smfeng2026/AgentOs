# model_finetune — 训练过程所有权

> 2026-12-02 建立。所有权规则（与 model_store/model_eval README 一致）：
> **6h 产权数据，model_finetune 产权训练过程，model_store 产权重，model_eval 产分数。**

## 职责

- SFT 训练（LoRA/全参）、purpose 字段 loss、训练前数据审计（preflight）。
- 训练后导出：合并权重、torchao/MNN 量化、部署包制作。
- 推理脚本（SFT adapter / 合并模型 / MNN / API 对照）——推理产物写入 model_eval/runs。
- **不产权重**：checkpoint/final/导出模型一律落 `../model_store/derived/<artifact_id>/` 并注册 manifest。
- **不产数据**：训练数据只读 `../6h_cross_app_intent/ds/`（冻结快照）。

## 当前实验

- V4-A（purpose_loss_weight=1）/ V4-B（weight=5）已在 V4.3 上完成 3 epoch 训练与 test/challenge 评测。
- 结果：`../model_eval/reports/sft_v4_results_2026-12-02.json`；选型结论：`../docs/模型选型.md`。
- 当前主候选 **V4-B**；V4-A 作为 challenge 校准/格式稳定性备选，并已有 MNN INT8 部署包。

## 布局

```
model_finetune/
├── scripts/          # train_sft.py / predict_*.py / export_*.py / eval/check 工具
├── ftsrc/            # 训练专属模块：sft_loss.py / sft_audit.py
├── tests/            # test_sft_loss.py / test_sft_audit.py
├── logs/             # 训练/推理日志（gitignore）
└── .venv-train -> ../6h_cross_app_intent/.venv-train   # 共享训练环境（符号链接）
```

## 导入约定

数据侧共享模块（taxonomy / labeling_policy / utils / llm_client / evaluator）仍属 6h 数据工厂，
脚本通过 `sys.path` 注入 `../6h_cross_app_intent` 后 `from src.xxx import ...`；
训练专属模块用 `from ftsrc.xxx import ...`，避免两个 `src` 包冲突。

## 运行

```bash
cd model_finetune
.venv-train/bin/python scripts/train_sft.py --train-file ../6h_cross_app_intent/ds/splits/train.jsonl ...
```

迁移已于 2026-12-02 完成；所有权与路径见本 README、`../model_store/README.md`、`../model_eval/README.md`。