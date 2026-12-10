# aidesk — 6H 跨 App 意图推理工程

> 一个面向端侧的"6 小时跨 App 用户行为 → 意图 + 证据链"数据、训练、评测与部署工程。
>
> 当前状态（2026-12-10）：数据 **V4.3**；协议 **V5.1**（短键 JSON 输入 + 派生式输出）；
> 部署模型 **MNN-Pocket-0.3B v5-a3**（Self-OPD + QAT 蒸馏，**INT4 单模型 ~173 MB，运行时零 LoRA**）；
> 端侧 HarmonyOS 真机 App（`predictIntentApp/`，前缀 KV 复用已开启）。
> 五版本优化全记录见 [`docs/优化版本纪要.md`](docs/优化版本纪要.md)。

---

## 1. 如何单独下载本目录工程

本工程是 [AgentOs](https://github.com/smfeng2026/AgentOs)  monorepo 的子目录（`scene/aidesk`），
用 **git 稀疏检出**只拉取本目录，不必克隆整个仓库：

```bash
git clone --filter=blob:none --sparse https://github.com/smfeng2026/AgentOs.git
cd AgentOs
git sparse-checkout set scene/aidesk
# 工程位于 scene/aidesk/
```

> **注意**：git 里只有代码、配置、文档和 manifest。**模型权重、数据集、评测 run 不入 git**，
> 需从魔塔社区单独下载（见 §3、§4），体积大头都在那边。

---

## 2. 目录结构解释

```text
scene/aidesk/
├── 6h_cross_app_intent/   # 数据工厂：生成/校验/审批/切分/导出 + evaluator（指标唯一来源）
│   ├── src/               #   compact_protocol.py = V5.1 协议转换器 + 证据动作守卫
│   ├── ds/splits/         #   数据集落盘位置（train/validation/test/challenge_test.jsonl）
│   ├── prompts/           #   system prompt base（完整 prompt 运行时拼 taxonomy 词表）
│   └── config/            #   label_taxonomy.yaml 封闭词表
├── model_finetune/        # 训练：SFT / rel·purpose 损失加权 / QAT 蒸馏 / MNN 推理 / 导出
│   └── scripts/           #   train_sft.py · qat_distill.py · predict_mnn.py · predict_sft.py
├── model_store/           # 权重唯一存放点 + artifact manifest（base/derived/archive）
├── model_eval/            # 评测 run、六类指标、对比报告（reports/ 为归档结论）
├── predictIntentApp/      # HarmonyOS 端侧 App：ArkTS + NAPI C++（MNN 推理、协议移植、KV 复用）
└── docs/                  # 设计、选型、部署、优化版本纪要、索引
```

| 目录 | 职责 | 不做什么 |
|---|---|---|
| `6h_cross_app_intent/` | 产数据；提供 evaluator CLI；拥有协议转换器 | 不存训练权重 |
| `model_finetune/` | 训练、导出、量化、推理 | 不产权重、不产数据 |
| `model_store/` | 存权重 + 登记血缘 | 不跑评测 |
| `model_eval/` | 评 artifact、产 run/report | 不改数据、不存权重 |
| `predictIntentApp/` | 端侧部署与真机评测 | 不训练 |
| `docs/` | 设计与结论 | 不替代代码/README |

详细边界见各目录 README：[`6h_cross_app_intent/README.md`](6h_cross_app_intent/README.md)、[`model_finetune/README.md`](model_finetune/README.md)、[`model_store/README.md`](model_store/README.md)、[`model_eval/README.md`](model_eval/README.md)。

**数据流**：

```text
场景/模板 → 数据工厂生成+审批+切分 → V4.3 splits（train 1866 / val 328 / test 183 / challenge 130）
  → SFT（LoRA，V5.1 协议）→ merged bf16 教师 → Self-OPD+QAT 蒸馏 → llmexport INT4
  → model_store/derived/<artifact_id> → model_eval 六类指标评测 → predictIntentApp 真机部署
```

---

## 3. 数据集怎么下载（魔塔社区）

**仓库**：<https://www.modelscope.cn/datasets/smfeng/6h-crossapp-intent>（V4.3，源数据与协议无关，
V5.1 训练视图由本地转换器派生）

```bash
pip install modelscope
modelscope download --dataset smfeng/6h-crossapp-intent --local_dir ./6h-crossapp-intent
cd 6h-crossapp-intent && sha256sum -c SHA256SUMS   # 完整性校验
```

或用 Python SDK：

```python
from modelscope.hub.snapshot_download import dataset_snapshot_download
dataset_snapshot_download('smfeng/6h-crossapp-intent', local_dir='./6h-crossapp-intent')
```

**内容与落盘位置**：

| 文件 | 说明 | 放到哪里 |
|---|---|---|
| `splits/train.jsonl`（1866 条） | 训练集 | `6h_cross_app_intent/ds/splits/` |
| `splits/validation.jsonl`（328 条） | 验证集 | 同上 |
| `splits/test.jsonl`（183 条） | 测试集 | 同上 |
| `splits/challenge_test.jsonl`（130 条） | 泛化挑战集（held-out 组合） | 同上 |
| `splits/split_manifest.json` / `DATASET_REPORT.md` | 切分血缘与统计 | 同上 |
| `full_artifacts.tar.zst` | 全量生成产物（场景/审批记录等，复现数据工厂用） | 按需解压 |
| `DATASET_CARD.md` / `SHA256SUMS` | 数据卡与校验和 | — |

```bash
cp splits/*.jsonl splits/split_manifest.json <工程>/6h_cross_app_intent/ds/splits/
```

---

## 4. 模型权重怎么下载（魔塔社区）

**仓库**：<https://www.modelscope.cn/models/smfeng/mnn-pocket-0.3b-6h-intent-v5-a-mnn>

> ⚠️ 仓库名保留历史 `v5-a` 字样，**当前内容已是 v5-a3 证据包版本**（2026-12-10 原地升级，
> 旧版可从仓库历史 revision 找回）。指标：test 证据 micro-F1 **0.910** / challenge **0.861**，
> 与 3.4 倍体积的 Qwen3-0.6B INT8 实质持平。

```bash
modelscope download --model smfeng/mnn-pocket-0.3b-6h-intent-v5-a-mnn --local_dir ./pocket-v5a3
cd pocket-v5a3 && sha256sum -c SHA256SUMS   # 完整性校验
```

**内容**：

| 文件 | 说明 |
|---|---|
| `int4/llm.mnn` + `llm.mnn.weight` | MNN INT4 单模型（~173 MB，block64，**部署无需 LoRA**） |
| `int4/config.json` / `llm_config.json` | 运行配置（CPU、线程、sampler） |
| `int4/tokenizer.mtok` | MNN 运行时 tokenizer |
| `int4/protocol.json` | 协议血缘（v5.1 + 转换器/prompt SHA256，推理前校验） |
| `system_prompt_v5_1.txt` | **完整 system prompt（含证据判定清单），必须与权重整套使用** |
| `README.md` | 模型卡：血缘、指标、部署要点（sampler 坑/守卫重试/前缀 KV） |

**落盘与推理**：

```bash
# 放入权重库（工程约定位置）
mkdir -p <工程>/model_store/derived/mnn-pocket-0.3b__v4.3__mnn-qat-int4__v5-a3
cp int4/* <工程>/model_store/derived/mnn-pocket-0.3b__v4.3__mnn-qat-int4__v5-a3/

# 桌面侧批量推理/评测（tokenizer 用 HF 基座目录）
modelscope download --model MNN/MNN-Pocket-0.3B --local_dir ./MNN-Pocket-0.3B
cd <工程>/model_finetune
.venv-train/bin/python scripts/predict_mnn.py \
  --model ../model_store/derived/mnn-pocket-0.3b__v4.3__mnn-qat-int4__v5-a3 \
  --tokenizer ./MNN-Pocket-0.3B --protocol v5 \
  --gold ../6h_cross_app_intent/ds/splits/test.jsonl --output pred_test.jsonl
```

**部署三件套缺一不可**：INT4 权重 + 配套 system prompt + 协议还原/守卫
（参考实现 `6h_cross_app_intent/src/compact_protocol.py`，端侧移植见 `predictIntentApp/`）。
只换权重不换 prompt 会因训练/推理失配掉精度。

---

## 5. 从哪里开始读

- 全量文档索引：[`docs/README.md`](docs/README.md)
- **五版本优化纪要（原因分析→方案→实测效果）**：[`docs/优化版本纪要.md`](docs/优化版本纪要.md)
- 数据规格：[`docs/数据集设计.md`](docs/数据集设计.md)
- 标注口径：[`docs/标注口径.md`](docs/标注口径.md)
- 真机 CPU/内存基准（KV OFF vs ON）：[`docs/端侧CPU内存基准报告.md`](docs/端侧CPU内存基准报告.md)

## 6. 快速命令入口

```bash
# 数据侧测试（协议转换器改动后必跑）
cd 6h_cross_app_intent
.venv-train/bin/python -m unittest discover -s tests -t .

# 训练侧测试
cd ../model_finetune
.venv-train/bin/python -m unittest discover -s tests -t .

# 六类指标对比（任意 metrics.json）
python3 model_eval/scripts/compare_metrics.py label=path/to/metrics.json ...

# 查看/校验权重注册
cd model_store
python3 cli.py list
python3 cli.py verify --artifact-id mnn-pocket-0.3b__v4.3__mnn-qat-int4__v5-a3
```

> 权重、数据、日志、评测 run 均为本地产物，不入 git；入库的是代码、配置、manifest 和 reports。
> 详见根目录 `.gitignore` 与各模块 README。