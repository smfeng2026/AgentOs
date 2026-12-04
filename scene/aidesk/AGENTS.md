# aidesk — Agent 工作口径

## 评测与训练对比口径（2026-12-04，用户指定）

训练效果评测与 run 间对比，**重点关注以下六类质量指标**；其余指标（purpose 校准、
category/status/confidence 准确率、事实 grounding、unknown 比例、taxonomy 合规等）**暂不关注**：

| 维度 | 指标（evaluator 输出键） |
|---|---|
| 意图识别 | `intent` P/R/F1、`intent_macro_f1`（含 category/difficulty/template 切片） |
| 意图数量 | `intent_count_accuracy`、`multi_intent.merge_error_rate` / `split_error_rate` |
| 事件关系 | `relation_macro_f1`、`relation_per_class`、`relation_confusion` |
| 证据归属 | `event_to_intent`（micro P/R/F1、各关系 F1）、`evidence_jaccard_mean` |
| 引用有效性 | `evidence_citation_validity`、`evidence_citation_accuracy` |
| 格式合法性 | `format_valid_rate`；原始 `raw_format_ok` 与修复后 `format_ok` 分开统计（`repair_used`/`retry_used`） |

约束：

- 指标单一来源仍是 `6h_cross_app_intent/src/evaluator.py`，**全量指标照常计算**，
  只是报告与对比优先呈现上述六类；不修改评测器本身。
- `model_eval` compare 默认列已按此口径调整（`model_eval/src/cli.py` 的 `COMPARE_COLS`）。
- 对比训练效果（不同数据版本 / loss 权重 / 协议版本等）优先对比上述六类指标。
- 端侧速率指标（prefill/decode tok/s、首 token 延迟）与格式修复统计照常记录，不属于被暂缓的质量指标。