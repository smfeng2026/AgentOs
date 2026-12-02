# 6H-CrossApp-Intent 数据集生产系统

6 小时窗口、30 条跨 App 事件（目标 15 相关 + 15 无关）的**端侧用户意图推理**数据集生产线。
五个 LLM Agent + 表面对齐噪声 + 程序化校验 + 发布审计，产出可直接 SFT / 评测的 JSONL。

- **数据集设计与实现**（场景/难度/Schema/噪声/切分/发布门/审批策略）：[`../docs/数据集设计.md`](../docs/数据集设计.md)
- **标注口径 A–F**：[`../docs/标注口径.md`](../docs/标注口径.md)
- **已发布数据集下载**：见 [§5](#5-下载已生成的数据集魔塔社区)

> 核心约束：**未经 `approve` 的样本不进训练集**；`build --release` 强制规模/覆盖/捷径门槛，不达标拒绝产出。

---

## 1. 快速开始

```bash
cd 6h_cross_app_intent
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt        # requests / jsonschema / python-dateutil / pyyaml
cp .env.example .env                   # 填入 API（见下）
.venv/bin/python -m unittest discover -s tests -t .   # 完整测试
```

`.env`（任何 OpenAI 兼容网关；DeepSeek 官方已实测）：

```ini
LLM_BASE_URL=https://api.deepseek.com/v1
LLM_API_KEY=<your-key>
LLM_MODEL=deepseek-chat          # Planner / Generator
LLM_JUDGE_MODEL=deepseek-chat    # Annotator / Reviewer / Adjudicator（建议异厂商避免同源偏好）
LLM_TIMEOUT=180  LLM_MAX_RETRIES=5  LLM_RESPONSE_FORMAT=json_object
LLM_TRUST_ENV=0                  # 直连，避免系统代理中断
MOCK_LLM=0
```

`MOCK_LLM=1` 只阻止生成（占位保护），不产假数据。

## 2. 工程结构

```
6h_cross_app_intent/
├── src/                  # 全部逻辑
│   ├── cli.py            # 命令行入口（generate/approve/build/evaluate/report/review/repair/plan-splits）
│   ├── orchestrator.py   # 单样本流水线：Planner→Generator→校验→重编号→盲标→Review→裁决→落盘
│   ├── agents/           # 5 个 Agent 封装（planner/generator/annotator/reviewer/adjudicator）
│   ├── llm_client.py     # OpenAI 兼容客户端（重试/usage 记录/thinking 预算）
│   ├── noise.py          # 表面对齐噪声生成与校验（承诺动作/完成性表述拦截）
│   ├── validators/       # validate_generated / validate_final（结构+口径扫描）
│   ├── dataset_builder.py# 切分(固定plan+实体连通) + 泄漏/捷径审计 + 导出 + release 门
│   ├── split_plan.py     # 固定模板组切分计划
│   ├── release_checks.py # release 覆盖配额
│   ├── shortcut_audit.py # 表面捷径探针（长度/action/app_action/字段/位置/时间桶）
│   ├── evaluator.py      # 意图匹配(Jaccard≥0.4)+关系F1+purpose过度推断+grounding
│   ├── dataset_report.py # 质量报告
│   ├── review_view.py    # 人工审核视图
│   ├── manifest.py       # 样本溯源/审批状态
│   ├── labeling_policy.py# 统一标注口径注入 SFT system
│   └── taxonomy.py       # 类别/purpose/status 枚举
├── config/
│   ├── templates.json    # 105 场景模板（V4.3）
│   ├── production_tasks.json # 放量计划
│   ├── pilot_tasks.json  # 试点任务
│   ├── split_plan.json   # 固定切分（105 组→train/val/test）
│   ├── dataset_config.yaml # 窗口/噪声/实体链接/release配额/捷径阈值
│   ├── label_taxonomy.yaml # 标签枚举
│   ├── app_vocabulary.json # 封闭通用App词表
│   └── noise_pool.json   # 旧种子噪声池（仅兼容回退）
├── prompts/              # 5 Agent + labeling_policy + sft_system 提示词
├── scripts/
│   ├── package_dataset.sh# 打包发布产物（splits+全量包+SHA256+数据卡）
│   ├── auto_review.py    # 分层自动审核（训练集候选）
│   └── select_strata.py  # 分层抽检名单（core/spot/backstop/eval）
├── tests/                # 80 项数据侧单测
├── data/                 # 生成产物（git 忽略，见 §5 从魔塔下载）
└── docs/                 # （设计文档已上移到 ../docs/）
```

> 训练/推理/导出代码已迁至 `../model_finetune/`（2026-12-02）；本目录只保留数据管线与 evaluator CLI。权重落 `../model_store/derived/`，评测 run 落 `../model_eval/runs/`。

`data/` 子目录含义见 [`../docs/数据集设计.md`](../docs/数据集设计.md) 与 `data/README.md`。

## 3. 执行流程

所有命令在项目根目录：`python -m src.cli <子命令>`。

| 子命令 | 作用 | 典型用法 |
|---|---|---|
| `generate` | 生成样本 | `--tasks-file config/production_tasks.json --run-id production-v2 --workers 6 --resume` |
| `plan-splits` | 生成固定切分计划 | 仅新版本用 `--force` |
| `approve`/`reject` | 人工审批 | `approve --sample-id <id> --by 张三 --note ...` |
| `build` | 切分+导出 | `build --release`（正式）；`build --allow-unapproved --force`（冒烟） |
| `evaluate` | 评测 | `evaluate --predictions pred.jsonl`；`evaluate --self-check` |
| `report` | 质量报告 | `report` |
| `review` | 审核视图 | `review --pending --limit 5`；`review --export ...` |
| `repair` | 带溯源修复 | `repair --dry-run` |

推荐顺序（先试点再放量）：

```bash
python -m src.cli generate --tasks-file config/pilot_tasks.json --run-id pilot-v1 --workers 4 --resume
python -m src.cli report                      # 看质量/捷径/成本
# 分层审批（core人工 + 抽检 + 程序兜底 + eval全人工），见 ../docs/数据集设计.md
python -m src.cli generate --tasks-file config/production_tasks.json --run-id production-v2 --workers 6 --resume
python -m src.cli build --release
python -m src.cli evaluate --self-check
bash scripts/package_dataset.sh v2-YYYYMMDD   # 打包发布
```

`--resume` 跳过已完成任务、重试失败任务；同 `--run-id` 不加 `--resume` 拒绝覆盖。每条样本独立落盘，失败不阻塞批次。

## 4. 从 GitHub 单独下载本目录

仓库 `smfeng2026/AgentOs`，本目录路径 `scene/aidesk/6h_cross_app_intent`。
**注意：`data/` 已被 git 忽略，GitHub 下载不含数据集**（数据走 §5 魔塔）。

方式一：sparse-checkout（推荐，只拉本目录）

```bash
git clone --filter=blob:none --sparse git@github.com:smfeng2026/AgentOs.git
cd AgentOs
git sparse-checkout set scene/aidesk/6h_cross_app_intent
```

方式二：下载整仓 tarball 后只取本目录

```bash
curl -L https://github.com/smfeng2026/AgentOs/archive/refs/heads/main.tar.gz -o repo.tar.gz
tar -xzf repo.tar.gz
mv AgentOs-main/scene/aidesk/6h_cross_app_intent ./6h_cross_app_intent
```

## 5. 下载已生成的数据集（魔塔社区）

**地址**：https://modelscope.cn/datasets/smfeng/6h-crossapp-intent

```bash
pip install modelscope
modelscope download --dataset smfeng/6h-crossapp-intent --local_dir ./ds
```

得到：

```
ds/
├── splits/                  # 直接用于训练/评测（V4.3）
│   ├── train.jsonl          # 1866 条 SFT messages
│   ├── validation.jsonl     # 328
│   ├── test.jsonl           # 183
│   └── challenge_test.jsonl # 130
├── full_artifacts.tar.zst   # 全量单样本产物（manifests/gold/model_inputs/audit/内部）
├── DATASET_CARD.md
└── SHA256SUMS
```

> V4.3 为当前版本；旧 V3 为 1381 / 290 / 193 / 137。冻结与审计记录见 `../model_eval/reports/dataset_v4_3_freeze_2026-12-01.json` 与 `../model_eval/reports/sft_preflight_v4_3_2026-12-01.json`。

校验与解包：

```bash
cd ds && sha256sum -c SHA256SUMS
tar -xf full_artifacts.tar.zst        # 恢复 data/ 各目录（如需重新 build/审核）
```

训练只用 `splits/`；`full_artifacts` 内 `scenario_specs/`、`internal_labels/` 为内部留档，**不得进入训练**。

### Qwen3-0.6B LoRA SFT 与评测（已迁至 model_finetune，2026-12-02）

训练/推理/导出代码现属 `../model_finetune/`，权重统一落 `../model_store/derived/`，
评测 run 落 `../model_eval/runs/`（所有权见 `../model_finetune/README.md`、`../model_store/README.md`、`../model_eval/README.md`）。

```bash
cd ../model_finetune

# 训练前门（数据只读 ../6h_cross_app_intent/ds/splits）
.venv-train/bin/python scripts/audit_sft_data.py

# 训练（默认 V4-A，输出 ../model_store/derived/qwen3-0.6b__v4.3__lora-sft__v4-a）
bash scripts/run_sft_qwen3_0.6b.sh

# 留出集推理（adapter 从 model_store 取）
.venv-train/bin/python scripts/predict_sft.py \
  --adapter ../model_store/derived/qwen3-0.6b__v4.3__lora-sft__v4-a/final \
  --gold ../6h_cross_app_intent/ds/splits/test.jsonl \
  --output ../model_eval/runs/adhoc/pred_test.jsonl

# 评测仍用本数据工厂的评测器 CLI（指标单一来源）
cd ../6h_cross_app_intent
.venv-train/bin/python -m src.cli evaluate \
  --gold ds/splits/test.jsonl --predictions ../model_eval/runs/adhoc/pred_test.jsonl \
  --taxonomy config/label_taxonomy.yaml --out ../model_eval/runs/adhoc/eval_test
```

训练脚本固定 `enable_thinking=False`，与推理一致；同时逐行检查 assistant 标签并记录截断数。
`<artifact>/sft_preflight.json` 记录组合覆盖与 unknown 分布，`taxonomy_audit.json` 记录覆盖和采样权重。
inverse-sqrt 采样默认关闭，仅可通过 `--purpose-balance` 显式做消融；旧 v2 捆绑实验未提高 Purpose Accuracy，
且 unknown 明显退化，不能把它当作已验证优化。`--allow-unseen-purpose` 仅用于泛化研究。
非法 purpose→unknown 是可审计后处理，`--no-taxonomy-repair` 可关闭；raw 与 repaired 始终同时保留。

## 6. 测试

```bash
.venv/bin/python -m unittest discover -s tests -t .
```

覆盖：噪声表面对齐与承诺拦截、事件重编号、生成/最终校验、固定切分、release 覆盖与捷径门、审批门、导出格式、断点身份、失败持久化、评测器、报告。

## 7. 已知局限

1. 表面对齐只查结构/配对/长度，不证明语义无关；仍需裁决+人工。
2. 固定 split plan 下跨计划强实体分量仅告警（不重建 plan 的已知代价）。
3. token/长度为启发式估算。
4. App 词表封闭；"未见 App 泛化"需按 App 分组切分（当前仅报告覆盖）。
