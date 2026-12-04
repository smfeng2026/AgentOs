# aidesk 文档索引

> 当前状态（2026-12-02）：
>
> - 数据：**V4.3** — train 1866 / validation 328 / test 183 / challenge 130
> - 模型：**Qwen3-0.6B**；purpose 主候选 **V4-B**，部署/校准备选 **V4-A**
> - 端侧：**MNN INT8**（基于 V4-A，60 条回验通过）
> - 结论：核心意图+purpose 未超 0.6B 能力上限；contradicting、多意图 merge、真实数据评测仍是生产前缺口
> - 评测口径（2026-12-04）：训练对比重点关注**意图识别 / 意图数量 / 事件关系 / 证据归属 / 引用有效性 / 格式合法性**六类指标，其余质量指标暂缓（详见 [`../AGENTS.md`](../AGENTS.md)；compare 默认列已同步调整）

---

## 1. 建议阅读顺序

### 第一次进入项目

1. [`场景架构分析.md`](场景架构分析.md) — 系统要解决什么问题、数据从哪来
2. [`数据集设计.md`](数据集设计.md) — 数据集规格、Schema、切分、发布门
3. [`标注口径.md`](标注口径.md) — A–F 标注规则
4. [`数据集与SFT优化方案.md`](数据集与SFT优化方案.md) — 数据优化、训练合同、验收门
5. [`模型选型.md`](模型选型.md) — 为什么选 Qwen3-0.6B / V4-A / V4-B
6. [`模型能力边界与任务拆分.md`](模型能力边界与任务拆分.md) — 能力边界判定与备选拆分方案
7. [`MNN端侧部署说明.md`](MNN端侧部署说明.md) — 量化、运行时、端侧守卫

### 按主题查

| 主题 | 文档 |
|---|---|
| 场景与系统架构 | [`场景架构分析.md`](场景架构分析.md) |
| 数据集设计 | [`数据集设计.md`](数据集设计.md)、[`标注口径.md`](标注口径.md) |
| 数据优化 / 训练 | [`数据集与SFT优化方案.md`](数据集与SFT优化方案.md) |
| 模型选型 | [`模型选型.md`](模型选型.md)、[`四个端侧模型对比.md`](四个端侧模型对比.md) |
| 能力边界 | [`模型能力边界与任务拆分.md`](模型能力边界与任务拆分.md) |
| 量化 / 部署 | [`MNN端侧部署说明.md`](MNN端侧部署说明.md) |
| 推理提速 / 协议优化 | [`输入输出协议优化方案.md`](输入输出协议优化方案.md)（合并版最终决策：schema 讨论 + DSL 分析 + 实测裁决 + 同源示例） |
| 目录与所有权 | 各模块 README：[`../6h_cross_app_intent/README.md`](../6h_cross_app_intent/README.md)、[`../model_finetune/README.md`](../model_finetune/README.md)、[`../model_store/README.md`](../model_store/README.md)、[`../model_eval/README.md`](../model_eval/README.md) |
| 背景/参考 | [`Qwen3TechnicalReport.md`](Qwen3TechnicalReport.md) |

---

## 2. 文档状态

| 文档 | 状态 | 说明 |
|---|---|---|
| `场景架构分析.md` | 背景 | 系统级采集/理解架构分析，不是当前实现规范 |
| `数据集设计.md` | **当前** | V4.3 规格、Schema、切分、发布门 |
| `标注口径.md` | **当前** | A–F 标注口径 |
| `数据集与SFT优化方案.md` | **当前** | 数据优化、训练合同、V4-A/B 结果与验收门 |
| `模型选型.md` | **当前** | 选型结论、候选对比、V4-A/B 决策 |
| `模型能力边界与任务拆分.md` | **当前** | 能力边界、判定实验、备选拆分方案 |
| `MNN端侧部署说明.md` | **当前** | INT8/INT4 诊断、运行时注意、内存/延迟 |
| `输入输出协议优化方案.md` | **当前** | 合并版（2026-12-04）：原 `推理提速优化方案.md`（决策）+ `输入输出schema优化方案.md`（讨论）+ `输入输出DSL 优化方案.md`（分析）；含 V5/CAID/原始 JSON 同源示例、token 实测与 DSL 裁决 |
| `四个端侧模型对比.md` | 背景 | 四模型架构与产品适配分析，选型结论以 `模型选型.md` 为准 |
| `Qwen3TechnicalReport.md` | 参考 | Qwen3 论文分析，非工程规范 |

> 2026-12-02 已完成训练/导出代码与产物迁移；原一次性迁移方案已删除，所有权与路径以各模块 README 为准。

> 历史报告（`../model_eval/reports/` 中带日期的 `selection_stage1`、`compare_2026-11-28`、`sft_preflight_2026-12-01` 等）保留原始结论，不作为当前状态；当前结论以本页和 `sft_v4_results_2026-12-02.json` 为准。

---

## 3. 模块所有权

| 目录 | 职责 | README |
|---|---|---|
| `../6h_cross_app_intent/` | 数据工厂：生成、校验、审批、切分、导出 | [`../6h_cross_app_intent/README.md`](../6h_cross_app_intent/README.md) |
| `../model_finetune/` | 训练、purpose loss、推理、导出、量化 | [`../model_finetune/README.md`](../model_finetune/README.md) |
| `../model_store/` | 权重唯一存放点 + artifact manifest | [`../model_store/README.md`](../model_store/README.md) |
| `../model_eval/` | 评测 run、格式统计、对比报告 | [`../model_eval/README.md`](../model_eval/README.md) |
| `../docs/` | 设计、选型、部署、索引 | 本文件 |

---

## 4. 数据流

```text
6h_cross_app_intent
  └─ V4.3 数据 / splits / SHA
        │
        ▼
model_finetune
  └─ LoRA SFT / purpose loss / 导出 / 量化
        │
        ├──► model_store/derived/<artifact_id> + manifest
        │
        ▼
model_eval
  └─ test / challenge / API 对照 / 部署回验 → reports/
        │
        ▼
docs
  └─ 选型、能力边界、部署结论
```

---

## 5. 关键数字速查

| 项 | 值 |
|---|---:|
| V4.3 train / val / test / challenge | 1866 / 328 / 183 / 130 |
| V4.3 模板 / 训练模板组 | 105 / 71 |
| V4-B test / challenge purpose | 0.869 / 0.825 |
| V4-B challenge unknown recall | 0.919 |
| V4-A challenge unknown recall | 0.953 |
| MNN INT8 体积 | 595 MB |
| MNN INT8 60 条意图 F1 | 1.0 |
| MNN INT8 60 条证据 micro-F1 | 0.872 |
| MNN INT8 60 条 purpose | 0.898 |
| MNN INT8 60 条格式率 | 0.983 |

完整指标见 [`../model_eval/reports/sft_v4_results_2026-12-02.json`](../model_eval/reports/sft_v4_results_2026-12-02.json) 与 [`../model_eval/reports/deploy_export_check.json`](../model_eval/reports/deploy_export_check.json)。
