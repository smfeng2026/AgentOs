# Purpose 优化对照报告 — 2026-11-30

> **历史实验说明**：本报告基于旧版 508 条数据，不适用于 2026-12-01 最新切分的直接成绩宣称。v1/v2 同时改变了词表注入、采样与后处理，不能单独归因于加权采样；词表合法率后续已改为同时报告“全部预测”和“匹配子集”口径。

## 结论

taxonomy v2 **显著提高了 category-purpose 词表合规率，但没有提升 Purpose Accuracy，并明显削弱了 unknown 校准**。

因此，v2 只能作为词表约束改进版本保留，**不能宣称 Purpose 问题已经解决，也不建议在强调保守推断的生产策略中直接替换 v1**。下一轮应转向 purpose 语义定义、字段级 loss 和训练覆盖，而不是继续重复相同训练。

## 实验对象

- v1：`outputs/qwen3-0.6b-sft-lora/final`
- v2：`outputs/qwen3-0.6b-sft-lora-taxonomy-v2/final`
- 两者均为 Qwen3-0.6B LoRA r16，3 epochs / 510 steps；训练 1360 条，验证 110 条。
- v2 新增：显式 category→purpose 封闭词表、非法 purpose→unknown、稀有 purpose inverse-sqrt 加权采样。
- 留出集：同一批 `test + challenge_test` 共 508 条；BF16、贪心解码、max_new_tokens=1600。
- v2 最终验证损失：0.1715；v1 为 0.1657。该 loss 不是 Purpose Accuracy。

## 总体指标

| 指标 | v1 | v2（taxonomy 修复后） | 变化 |
|---|---:|---:|---:|
| JSON 格式有效率 | **100%** | 99.61% | 2 条格式错误 |
| 可评样本 | 508 | 506 | -2 |
| Intent F1 | 0.9680 | 0.9677 | 基本不变 |
| Intent macro-F1 | 0.8675 | 0.8655 | 基本不变 |
| Intent 数量正确率 | 93.50% | **93.87%** | +0.37 pp |
| Category Accuracy | 0.5767 | **0.5992** | **+2.25 pp** |
| Status Accuracy | 0.8291 | **0.8468** | +1.77 pp |
| Relation macro-F1 | 0.7063 | **0.7239** | **+1.76 pp** |
| Relation Accuracy | 92.26% | **92.36%** | +0.10 pp |
| **Purpose Accuracy** | **0.3340** | **0.3340** | **无提升** |
| Purpose macro-F1 | 0.1719 | **0.1876** | +0.0157 |
| **Purpose unknown recall** | **0.5000** | 0.2188 | **-28.12 pp** |
| **Purpose over-inference** | **0.5000** | 0.7812 | **+28.12 pp，变差** |
| Fact Grounding Precision | 0.9456 | **0.9475** | +0.19 pp |

## 词表合规指标

| 指标 | v1 | v2 |
|---|---:|---:|
| 原始输出 Purpose Valid Rate | 0.8427（未单独保留 raw） | **0.9568** |
| 修复后 Purpose Valid Rate | 0.8427（未启用修复） | **0.9862** |
| Purpose fallback 次数 | 0 | 23 |

v2 修复后仍有 7 个非法组合：`game_app:unknown` 6 个、`government:unknown` 1 个。根因是 category 本身不在封闭类别词表，单把 purpose 改为 unknown 无法使 category-purpose 组合合法。

## Purpose 错误分析

v2 的主要问题从“乱输出标签”转为“更集中地过度预测 tourism”：

| 错误 | v1 | v2 |
|---|---:|---:|
| `outing → tourism` | 55 | **80** |
| `unknown → tourism` | 17 | **25** |
| `visiting → tourism` | 15 | **20** |
| `competition → training` | 24 | 20 |
| `personal_use → equipment_purchase` | 24 | 24 |

v2 的 `tourism` 预测总数由 105 增至 145；其 Precision 从 0.162 降至 0.117，而 Recall 仍为 1.0。说明模型会把旅游、探亲、周边出行以及证据不足的样本集中归入 tourism。

局部改善包括：

- leisure F1：0.289 → 0.516
- personal_admin F1：0.286 → 0.400
- competition F1：0 → 0.154
- outing F1：0 → 0.080

但 business F1 从 0.933 降至 0.800，certification 从 0.627 降至 0.500，总体 accuracy 被 tourism 过度预测抵消。

## 为什么词表约束有效、Purpose Accuracy 却没提升

1. 词表只限定“能输出什么”，不提供“不同 purpose 的语义边界”。`outing / tourism / visiting` 仍需要定义和例子。
2. 输出以 30 条事件标签为主，purpose 只占极少 token；普通 LM loss 不会优先优化这个字段。
3. 训练集仍有零样本 purpose：`career / commuting / competition / other / visiting / work_related`；`outing` 也仅 2 条。
4. 加权采样无法创造不存在的类别，还可能改变其他字段的学习分布。
5. 非法 purpose 回退只增加安全性，不会把错误语义自动变成正确语义。

## 下一轮建议

1. 为每个 purpose 增加一句定义和正反例，重点区分 outing/tourism/visiting、personal_use/equipment_purchase、personal_admin/banking/certification、training/competition。
2. 在训练脚本中实现 purpose 字段级 token loss 加权，并单独记录该字段的训练/验证 accuracy；eval loss 不再作为目的能力的替代指标。
3. 用新的非留出模板补充零样本 purpose；不得把当前 test/challenge_test 移入训练。
4. unknown 阈值只能在 validation 或新开发集上校准。当前 508 条已被重复用于优化分析，后续应视为开发评测集，最终结论需要新的留出集。
5. 在修复前保留 raw 指标，同时报告合法率、已知 purpose 准确率、unknown 召回和过度推断率。

## 产物

- v2 训练：`outputs/qwen3-0.6b-sft-lora-taxonomy-v2/`
- v2 原始预测：`outputs/pred_test_taxonomy_v2_raw.jsonl`、`outputs/pred_challenge_taxonomy_v2_raw.jsonl`
- v2 修复后预测：`outputs/pred_test_taxonomy_v2.jsonl`、`outputs/pred_challenge_taxonomy_v2.jsonl`
- v2 指标：`outputs/eval_test_challenge_taxonomy_v2/metrics.json`
- 基线同口径指标：`outputs/eval_test_challenge_taxonomy_baseline/metrics.json`
- 全部 68 项单元测试通过。
