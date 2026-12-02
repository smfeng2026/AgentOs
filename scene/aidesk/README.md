# aidesk — 6H 跨 App 意图推理工程

> 一个面向端侧的“6 小时跨 App 用户行为 → 意图 + 证据链”数据、训练、评测与部署工程。
>
> 当前状态（2026-12-02）：数据 **V4.3**；模型 **Qwen3-0.6B** + V4-B（purpose 主候选）/ V4-A（部署备选）；端侧 **MNN INT8**（基于 V4-A，60 条回验通过）。

---

## 1. 目录与所有权

```text
scene/aidesk/
├── 6h_cross_app_intent/   # 数据工厂：生成/校验/审批/切分/导出
├── model_finetune/        # 训练：SFT / purpose loss / 推理 / 导出 / 量化
├── model_store/           # 权重唯一存放点 + artifact manifest
├── model_eval/            # 评测 run、指标、对比报告
└── docs/                  # 设计、选型、部署、索引
```

| 目录 | 职责 | 不做什么 |
|---|---|---|
| `6h_cross_app_intent/` | 产数据；提供 evaluator CLI | 不存训练权重 |
| `model_finetune/` | 训练、导出、量化、推理 | 不产权重、不产数据 |
| `model_store/` | 存权重 + 登记血缘 | 不跑评测 |
| `model_eval/` | 评 artifact、产 run/report | 不改数据、不存权重 |
| `docs/` | 设计与结论 | 不替代代码/README |

详细边界见各目录 README：[`6h_cross_app_intent/README.md`](6h_cross_app_intent/README.md)、[`model_finetune/README.md`](model_finetune/README.md)、[`model_store/README.md`](model_store/README.md)、[`model_eval/README.md`](model_eval/README.md)。

---

## 2. 数据流

```text
场景/模板
  → 6h_cross_app_intent 生成 + 审批 + 切分
  → V4.3 splits（train 1866 / val 328 / test 183 / challenge 130）
  → model_finetune 训练（V4-A / V4-B）
  → model_store/derived/<artifact_id>（adapter / merged / quantized）
  → model_eval 评 test / challenge / API 对照 / 部署回验
  → docs 记录选型、能力边界、部署结论
```

---

## 3. 当前主线

| 项 | 结论 |
|---|---|
| 基座 | **Qwen3-0.6B** |
| 数据 | **V4.3**：105 模板，零覆盖/稀有组合 0 |
| Purpose 主候选 | **V4-B**（purpose_loss_weight=5） |
| 部署/校准备选 | **V4-A**（purpose_loss_weight=1） |
| 端侧量化 | **MNN INT8**，595 MB；INT4 不可用 |
| 能力判定 | 核心意图+purpose 未超 0.6B 上限 |
| 生产前缺口 | contradicting、多意图 merge、App/entity holdout、真实数据 |

---

## 4. 从哪里开始读

- 全量文档索引：[`docs/README.md`](docs/README.md)
- 数据规格：[`docs/数据集设计.md`](docs/数据集设计.md)
- 标注口径：[`docs/标注口径.md`](docs/标注口径.md)
- 数据优化与训练：[`docs/数据集与SFT优化方案.md`](docs/数据集与SFT优化方案.md)
- 模型选型：[`docs/模型选型.md`](docs/模型选型.md)
- 能力边界：[`docs/模型能力边界与任务拆分.md`](docs/模型能力边界与任务拆分.md)
- 量化部署：[`docs/MNN端侧部署说明.md`](docs/MNN端侧部署说明.md)

---

## 5. 快速命令入口

```bash
# 数据侧测试
cd 6h_cross_app_intent
.venv/bin/python -m unittest discover -s tests -t .

# 训练侧测试
cd ../model_finetune
.venv-train/bin/python -m unittest discover -s tests -t .

# 查看/校验权重注册
cd ../model_store
python3 cli.py list
python3 cli.py verify --artifact-id qwen3-0.6b__v4.3__lora-sft__v4-a
```

> 权重、数据、日志、评测 run 均为本地产物，不入 git；入库的是代码、配置、manifest 和 reports。详见根目录 `.gitignore` 与各模块 README。
