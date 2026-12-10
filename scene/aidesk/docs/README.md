# aidesk 文档索引

> 当前状态（2026-12-10）：
>
> - 数据：**V4.3** — train 1866 / validation 328 / test 183 / challenge 130
> - 协议：**V5.1**（短键 JSON 输入 + 派生式输出，转换器归数据工厂）
> - 部署模型：**MNN-Pocket-0.3B v5-a3**（Self-OPD + QAT 蒸馏，INT4 单模型 ~173 MB，运行时零 LoRA）
> - 端侧：HarmonyOS 真机 App（`../predictIntentApp/`），前缀 KV 复用已开启
> - 魔塔：权重 `smfeng/mnn-pocket-0.3b-6h-intent-v5-a-mnn`（内容已升级 v5-a3）·
>   数据集 `smfeng/6h-crossapp-intent`（下载方式见 [工程 README](../README.md)）

> **2026-12-10 文档清理**：已删除被取代的《模型选型.md》《MNN端侧部署说明.md》《场景架构分析.md》
> 与 `model/` 三篇模型调研笔记——选型与部署结论以《优化版本纪要.md》为准，
> MNN 运行时通用坑已迁移至其附录 E。历史评测报告（`../model_eval/reports/`）保留原始结论不作当前状态。

---

## 1. 建议阅读顺序

1. [`数据集设计.md`](数据集设计.md) — 任务定义、类别体系、Schema、切分、发布门
2. [`标注口径.md`](标注口径.md) — A–F 标注判定细则
3. [`优化版本纪要.md`](优化版本纪要.md) — **五版本优化全记录**（协议重构 / 模型对比 / 量化方式 / 前缀KV缓存 / 精度调优，每版本含原因分析·方案·实测效果）
4. [`端侧CPU内存基准报告.md`](端侧CPU内存基准报告.md) — 真机 CPU/峰值内存基准（KV OFF vs ON，绑大核）

## 2. 文档状态

| 文档 | 状态 | 说明 |
|---|---|---|
| `数据集设计.md` | **当前** | V4.3 规格、Schema、切分、发布门 |
| `标注口径.md` | **当前** | A–F 标注口径 |
| `优化版本纪要.md` | **当前** | 选型/协议/量化/部署/调优的唯一权威结论 + 产物血缘 + 报告索引 + MNN 通用坑（附录 E） |
| `端侧CPU内存基准报告.md` | **当前** | 2026-12-09 SGT-AL10 真机基准（KV OFF vs ON；取代 12-07 prefixKV A/B 报告） |
| `app_bundle_map.json` | 数据 | 系统侧包名参考（训练集仍用角色名） |

## 3. 模块所有权

| 目录 | 职责 | README |
|---|---|---|
| `../6h_cross_app_intent/` | 数据工厂 + evaluator + V5.1 协议转换器 | [`README`](../6h_cross_app_intent/README.md) |
| `../model_finetune/` | 训练、损失加权、QAT 蒸馏、推理、导出 | [`README`](../model_finetune/README.md) |
| `../model_store/` | 权重唯一存放点 + artifact manifest | [`README`](../model_store/README.md) |
| `../model_eval/` | 评测 run、六类指标、对比报告 | [`README`](../model_eval/README.md) |
| `../predictIntentApp/` | HarmonyOS 端侧 App + 真机评测 | [`README`](../predictIntentApp/README.md) |

## 4. 关键数字速查（v5-a3 最终部署形态，+守卫重试）

| 项 | 值 |
|---|---:|
| V4.3 train / val / test / challenge | 1866 / 328 / 183 / 130 |
| 部署体积（INT4 单模型） | ~173 MB |
| 证据 micro-F1（test / challenge） | 0.910 / 0.861 |
| Intent F1（test / challenge） | 1.000 / 0.858 |
| 格式有效率（test / challenge） | 0.989 / 0.992 |
| x86 CPU（prefill / decode） | ~800 / ~126 tok/s，~6.7 s/样本 |
| 真机（SGT-AL10 Kirin，绑大核，4 线程） | prefill ~294 / decode ~73 tok/s，~14 s/样本 |
| 真机前缀 KV 复用收益 | 首 token −34%（prefill −36%）；decode/峰值内存不变 |
| 真机峰值内存 | ~492 MB（含全上下文 KV） |

完整指标见 [`../model_eval/reports/pocket_qat_v5a3_final_2026-12-08.json`](../model_eval/reports/pocket_qat_v5a3_final_2026-12-08.json)；
六类指标对比工具：`../model_eval/scripts/compare_metrics.py`。