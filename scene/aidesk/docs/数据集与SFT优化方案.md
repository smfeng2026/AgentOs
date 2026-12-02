# 数据集与 SFT 微调完整优化方案

> 目标：所有已知数据、训练契约和评测问题在开训前闭环；训练只在硬门通过后启动。模型效果属于训练后验收项，不能用“训练跑完”代替“效果达标”。
>
> 基线：V4.3（2026-12-01）；train 1866 / validation 328 / test 183 / challenge 130。当前冻结记录见 `../model_eval/reports/dataset_v4_3_freeze_2026-12-01.json`，SFT 审计见 `../model_eval/reports/sft_preflight_v4_3_2026-12-01.json`。
>
> 当前状态：**V4-A / V4-B 已完成**；V4-B 为 purpose 主候选，V4-A 为 challenge 校准/格式稳定性备选。结果见 `../model_eval/reports/sft_v4_results_2026-12-02.json`。

## 1. 原则与阶段边界

### 1.1 三条硬原则

1. **先修数据，再训练**：不直接移动 test/challenge 进 train，不为提高分数自动改 Gold，不使用旧 `mid_pilot_tasks.json`。
2. **一次只改变一个训练变量**：taxonomy-only、purpose loss、加权采样必须分开做对照，禁止捆绑后归因。
3. **训练门与发布门分离**：数据/工程不合格不能开训；训练完成不代表可上线，仍需独立留出集和真实数据验收。

### 1.2 版本管理

- 当前 `ds/` 保持只读，作为历史基线。
- 新数据写入独立版本目录，例如 `ds_v4_sft_ready/`，通过全部验收后再发布到魔塔。
- 新训练输出落 `model_store/derived/qwen3-0.6b__v4.3__lora-sft__v4-*`（2026-12-02 迁移后），禁止覆盖 v1/v2。
- 每次发布记录代码 commit、配置、split plan、prompt、taxonomy、数据和依赖哈希。

## 2. 开训前总开关

只有下面全部成立才允许执行完整训练：

```text
G0 代码回归通过
G1 数据 Release + category-purpose 覆盖审计通过
G2 Prompt/tokenization/截断审计通过
G3 小样本训练与推理冒烟通过
G4 实验计划固定，输出目录和评价指标已登记
```

当前状态：**V4.3 已通过 Release/SFT 硬门；V4-A/V4-B 已完成**。V4-B 为 purpose 主候选，V4-A 为 challenge 校准/格式稳定性备选；结果见 `../model_eval/reports/sft_v4_results_2026-12-02.json`。

## 3. 数据集优化方案

## 3.1 建立组合覆盖矩阵，而不是只看类别覆盖

新增审计维度：

```text
(category, purpose, template_group, split)
```

当前必须先解决：

- 零训练覆盖：`family:unknown`、`finance_admin:banking`、`learning:skill_up`
- 9 个留出组合训练支持不足 30 条
- `travel:business` 仅 1 条，`health_service:unknown` 仅 1 条
- `outing`、`visiting`、`competition` 等易混类别的训练和语义覆盖

### 硬标准

| 项目 | 标准 |
|---|---|
| 非法 category-purpose | 0 |
| 留出组合零训练覆盖 | 0（closed-set 训练） |
| 每个留出组合的 train support | 原则上 ≥50；低于 50 必须人工评审并登记 |
| 每个留出组合的训练模板组 | 原则上 ≥2 个非留出模板组 |
| 重复 sample_id / 输入 | 0 |
| 未审批样本 | 0 |
| 固定 split plan 意外变化 | 0 |

若某个 purpose 只有一个模板组，不允许简单把该组拆到 train/test 来“补覆盖”；应新增语义相同但表面形式不同的训练模板组。

### 实施产物

1. 从现有数据生成 `purpose_coverage.json` 和 `purpose_coverage.md`。
2. 根据缺口生成新的 `config/sft_coverage_tasks.json`，每项明确：category、purpose、difficulty、split=train、数量和目标模板。
3. 新模板加入 `templates.json` 和 split plan 后，才允许生成样本。
4. 新样本必须独立审批；新集合重新构建，不覆盖旧 `ds/`。
5. 将 `audit_sft_data.py` 接入数据 Release 与训练入口，错误时退出非零。

## 3.2 修复 unknown 分布和校准数据

当前 unknown 比例：train 18.2%、validation 5.6%、test 0.5%、challenge 37.5%。问题不是简单追求所有 split 完全相同，而是验证集不足以支持可靠校准。

### 数据要求

- validation 中 unknown purpose 至少 50 个，并覆盖至少 6 个 category。
- train/validation 的 unknown 比例差控制在 5 个百分点内。
- test 与 challenge_test 永远分开报告；challenge 允许有意提高弱证据/unknown 难度。
- unknown 样本必须包括：孤立搜索、只有浏览、模糊邀约、异地/异类硬负例、意图存在但目的不可证据化。
- 不得把“意图不存在”与“意图存在但 purpose=unknown”混成一类。

### 评价要求

分别报告：

- unknown recall
- unknown precision
- Gold=unknown 的过度推断率
- Gold 已知却输出 unknown 的不足推断率
- 每个 category 的上述指标

## 3.3 建立 purpose 语义合同

新增 `config/purpose_definitions.yaml`，每个标签至少包含：

```yaml
category: travel
purpose: tourism
definition: 以景点游览、度假体验为主要目标
positive_signals: [景点预约, 行程游览, 度假安排]
negative_signals: [只有交通搜索, 只有酒店浏览, 探亲访友, 商务会议]
confusable_with: [visiting, business, commuting]
```

优先补齐以下边界：

| 边界 | 必须说明 |
|---|---|
| tourism / visiting / business / commuting | 旅游、探亲、商务、日常通勤的决定性证据 |
| local_transport:outing / travel:tourism | 本地周边出行与跨城旅游不能仅靠机票、攻略猜测 |
| fitness:training / competition | 日常训练与正式赛事/报名 |
| shopping:personal_use / household / gift | 自用、家庭共用、送礼 |
| finance_admin:personal_admin / banking / certification | 一般事务、银行业务、证件认证 |
| entertainment:leisure / social / fan | 内容消费、社交活动、粉丝活动 |

规则：

- 训练和推理共用同一 taxonomy hash 与语义合同 hash。
- 合同更新时必须刷新旧 SFT prompt，不能只靠固定 marker 跳过。
- 所有自动标签归一化必须进入审计；不得静默把预测改成正确标签。
- Gold 修改必须带原始值、修改值、理由、审核人和时间。

## 3.4 实体、App 与模板泛化

当前仍有高风险实体跨 split，且没有 App-held-out 结果。采用三条独立评测轨：

1. **in-domain**：模板组已覆盖，评估生产 closed-set 能力。
2. **template-holdout**：模板组隔离，评估新场景组合泛化。
3. **entity/app-holdout**：指定实体或 App 只出现在评测集，评估记忆与泛化。

要求：

- 主测试集不再接受新的未审批高风险实体重叠。
- 已接受的旧风险保留记录，但不能因此宣称完成实体泛化验证。
- 至少选择若干 App 构建专门 App-held-out 集；不能再用“没有此类样本”代替通过。
- 近重复、实体连通和 split plan 一致性继续作为硬门。

## 3.5 合成偏差与真实数据

当前样本全部由同一生成模型产生，存在共同语言风格和标注偏差。

- 新增覆盖样本至少一部分使用不同生成模型或不同生成链。
- 开训前不强制等待真实数据，但**生产发布必须**增加匿名真实 6 小时窗口，经人工审核。
- 建议真实评测集至少 200 条，覆盖常见 category、多意图、unknown、冲突和未见 App。
- 真实数据只用于最终评测/校准，未经隔离设计不得混入训练。

## 3.6 数据长度与发布验收

新增 prompt 和示例后重新计算 token 长度：

- 不允许右截断悄悄截掉 assistant JSON。
- 开训前 `truncated_supervised_tokens=0`。
- 若超过 6144，优先缩短合同/示例；确需增加长度时先做显存冒烟。
- 发布记录每个 split 的 p50/p90/p99/max 和截断数量。

## 4. SFT 微调优化方案

## 4.1 固定训练/推理输入契约

必须保持一致：

- `enable_thinking=False`
- system prompt 内容、taxonomy hash、语义合同 hash 相同
- user 使用相同的 compact JSON
- assistant 使用相同 canonical JSON 键序
- 仅 assistant token 计算 loss，system/user/padding 为 -100
- 推理使用同样的 non-thinking prompt 和结束符

新增 golden test：同一条样本分别经过训练编码与推理编码，prompt token 必须完全一致，assistant labels 必须严格从同一位置开始。

## 4.2 Purpose 字段级 loss

普通 LM loss 中 purpose 只占极少 token，需要独立加权：

1. 使用 fast tokenizer offset mapping 定位 assistant JSON 的 purpose key/value token。
2. 仅对目的字段增加权重，其他标签、事实和事件关系保持原权重。
3. 初始实验可使用 `purpose_loss_weight=5`；该值只能通过 validation 消融确定。
4. unknown 额外权重单独配置，初始不默认提高，避免从过度推断变成过度 unknown。
5. padding 和 -100 token 权重必须为 0。
6. 若 purpose 区域被截断，样本直接报错，不得静默训练。
7. 训练 loss 与普通 eval loss 分开记录，避免权重变化导致 loss 不可比。

必须增加的单元测试：purpose 单/多意图、转义字符串、非法 JSON、padding、截断、unknown、权重为 1 时退化为普通 loss。

## 4.3 训练策略与消融顺序

保持旧配置作为起点：Qwen3-0.6B、LoRA r16/alpha32、3 epochs、lr 1e-4、BF16、batch2 × grad_accum4、max_seq_len6144。

按顺序执行：

| 实验 | 改动 | 目的 |
|---|---|---|
| V4-A | 仅新数据 + 输入契约修复 | 建立干净基线 |
| V4-B | V4-A + purpose 字段 loss | 验证字段监督是否有效 |
| V4-C | V4-B + 稀有类采样 | 仅当前者不足时评估采样 |

- inverse-sqrt 采样默认关闭；不得再默认捆绑进主实验。
- 每个实验使用独立输出目录和相同 validation。
- 选择 checkpoint 不能只看总 loss：优先 purpose 指标，同时设置 Intent/Relation/unknown 防退化约束。
- 若验证集不能覆盖全部 purpose，禁止据此选择最佳 checkpoint。

## 4.4 推理与后处理

- raw 与 repaired prediction 同时保留。
- 非法 category 和非法 category-purpose 分开统计。
- purpose→unknown 回退可配置、可关闭、可计数，不能称为语义修复。
- 后处理前后都计算 Purpose Accuracy 和 unknown 指标。
- max_new_tokens 根据目标长度审计确定，记录截断/未闭合 JSON 数量。
- 实际部署还需 LoRA 合并、量化、目标设备内存和时延测试；A5000 结果不等于端侧达标。

## 5. 冒烟与开训流程

### G0：代码门

- 全量单元测试通过。
- evaluator 自洽：oracle=1.0，平凡基线符合预期。
- 新增 taxonomy、purpose loss、prompt golden、截断和 CLI 测试通过。

### G1：数据门

- 原有 Release 全通过。
- `audit_sft_data.py` 返回 0。
- 零覆盖组合为 0；稀有组合均有审批记录或补足。
- unknown 校准集满足覆盖要求。
- split/entity/duplicate/schema/taxonomy 无未审批硬错误。
- 新数据与旧数据的差异报告完成。

### G2：Tokenization 门

- train/validation 无监督 token 截断。
- 训练/推理 prompt hash 一致。
- non-thinking 与 assistant mask golden test 通过。
- purpose offset 权重测试通过。

### G3：小规模冒烟

1. 用 8～16 条训练样本做小步数训练，验证 loss、显存、checkpoint 和 adapter 保存。
2. 用同一 adapter 跑 8 条推理，验证 JSON 可解析、raw/repaired 均可评测。
3. 冒烟只证明流程可用，不证明准确率。

### G4：完整训练授权

登记以下内容后才启动：

```text
dataset version + sha256
code commit
taxonomy / semantic contract / prompt hash
training args
validation selection rule
output directory
planned primary/secondary metrics
```

任何一项发生变化，创建新实验，不在原目录续训冒充同一实验。

## 6. 训练后与生产验收

### 6.1 建议研发验收线

| 指标 | 最低建议 |
|---|---:|
| JSON 格式有效率 | ≥99% |
| Intent F1 | ≥0.95 |
| Relation macro-F1 | ≥0.80 |
| Supporting F1 | ≥0.85 |
| Category Accuracy | ≥0.85 |
| Purpose Valid Rate（全部预测） | ≥99% |
| Purpose Accuracy | 阶段目标 ≥0.75，设计目标 0.85 |
| unknown recall | ≥0.90 |
| unknown 过度推断率 | ≤0.10 |
| Fact Grounding Precision | ≥0.95 |
| 多意图 merge/split error | 各 ≤0.15 |

同时设置防退化：v4 不得用 Purpose 提升换取 Intent、Relation 或 unknown 的大幅下降。具体阈值在实验登记时固定，不看完结果后再改。

> Purpose Accuracy 0.75 是阶段目标，不是“继续堆 SFT 轮次”的理由。未达标时优先按 §6.3 做归因和任务拆分。

### 6.2 生产门

- 在新实体/新模板/新 App 留出集分别达标。
- 在真实人工审核集上达标，并给出样本量和置信区间。
- 低置信、非法组合、多意图和高风险动作有回退/人工确认策略。
- 完成目标设备量化后准确率回归、内存、首 token 时延和解码速度验收。
- 未满足时只允许灰度辅助，不允许无人值守执行支付、预订、发送等动作。

### 6.3 能力边界判定与任务拆分（已完成）

V4-A（purpose_loss_weight=1）/ V4-B（weight=5）已在 V4.3 全量留出集完成评测，结果见 `../model_eval/reports/sft_v4_results_2026-12-02.json`。

- **V4-B**：Purpose Accuracy test 0.869 / challenge 0.825；challenge unknown recall 0.919，过度推断 0.081。
- **V4-A**：Purpose Accuracy test 0.787 / challenge 0.860；challenge unknown recall 0.953，过度推断 0.047。
- **阶段门判定**：V4-B 的 purpose ≥0.75（双 split）且 unknown recall ≥0.90 → 按决策树第一行，**核心意图+purpose 任务未超 0.6B 能力上限，继续单模型路线**。
- **主候选**：V4-B（test purpose 显著优于 V4-A，McNemar p=0.011）；**备选**：V4-A（challenge 校准/格式稳定性优先时）。
- **但完整生产验收线未全过**：challenge Intent F1 0.884～0.899（<0.95）、Relation macro-F1 0.671～0.677（<0.75）、Contradicting F1 0.000～0.122、多意图 merge error 0.33～0.375；V4-B 另有 2 条 repetition loop 格式失败（0.9846）。
- **结论**：不启动整体任务拆分；只做定向修补：contradicting 数据/规则、多意图 merge、稀有 purpose、解码 repetition_penalty；生产签收前补 App-heldout / entity-heldout / 真实数据。

## 7. 推荐实际执行清单

> 执行进度（2026-12-02）：第 1–9 步已完成；第 10 步进行中。当前不启动整体任务拆分，按 §6.3 做定向修补。

1. 冻结当前代码和数据基线。
2. 生成 purpose 组合覆盖矩阵和新训练任务，不使用旧 mid-pilot 配置。
3. 新增训练模板与样本，完成审批，构建独立 V4 数据。
4. 补齐 purpose 语义合同、unknown 校准集、实体/App 隔离评测。
5. 跑数据 Release + SFT 审计 + token 长度审计。
6. 实现 purpose 字段 loss 与全部测试。
7. 完成 prompt/tokenization 和小规模训练推理冒烟。
8. 依次运行 V4-A、V4-B；只有必要时运行 V4-C。
9. 跑大模型对照 + 能力边界判定；决定继续 SFT，还是转入任务拆分（0.6B evidence linker + 独立分类器）。
10. 用新留出集做最终验收，再进行真实数据和端侧部署验证。
11. 定向修补 contradicting / 多意图 merge / 稀有 purpose / repetition_penalty；补 App-heldout、entity-heldout 和真实数据评测。

这套流程的关键不是保证每次训练都必然达到高分，而是保证：**已知数据和工程缺陷不会进入训练，实验结果可归因，失败能定位到具体指标和具体数据切片。**

## 8. 当前执行状态（2026-12-02）

### 8.1 数据：V4.3 已冻结

- train 1866 / validation 328 / test 183 / challenge 130；总 approved 2507；105 模板 / 71 个训练模板组。
- 零覆盖/稀有组合 0；validation unknown 60/356=16.85%，与 train 21.0% 差 4.15pp；train/val max tokens 6162/5755，截断 0。
- 冻结记录：`../model_eval/reports/dataset_v4_3_freeze_2026-12-01.json`；审计：`../model_eval/reports/sft_preflight_v4_3_2026-12-01.json`；输出：`../6h_cross_app_intent/dist/v4_3/`。
- 注意：test 的 unknown purpose 为 0%，challenge 为 37.4%；purpose/unknown 校准必须分开报告。

### 8.2 训练：V4-A / V4-B 已完成

| 指标 | V4-A test | V4-B test | V4-A challenge | V4-B challenge |
|---|---:|---:|---:|---:|
| Purpose Accuracy | 0.787 | **0.869** | **0.860** | 0.825 |
| unknown recall | — | — | **0.953** | 0.919 |
| unknown 过度推断 | — | — | **0.047** | 0.081 |
| Intent F1 | **1.000** | 0.997 | **0.899** | 0.884 |
| 格式有效率 | 1.000 | 1.000 | 1.000 | 0.9846 |

- V4-B 为 purpose 主候选（test 显著优于 V4-A，McNemar p=0.011）；V4-A 为 challenge 校准/格式稳定性备选。
- 完整结果、API 对照和 McNemar：`../model_eval/reports/sft_v4_results_2026-12-02.json`；逐 run 对比：`../model_eval/reports/eval_v4_comparison.json`。
- **完整生产验收线未全过**：challenge Intent F1 <0.95、Relation macro-F1 <0.75、Contradicting F1 0～0.12、多意图 merge error 0.33～0.375；V4-B 有 2 条 repetition loop 格式失败。按 §6.3 做定向修补，不启动整体任务拆分。

### 8.3 覆盖生成历史（已完成）

- 新增 17 个 train-only 模板；`config/sft_coverage_tasks.json` 474 条新增候选；生成/审批漏斗 484 候选 / 102 建议通过 / 6 拒绝。
- 覆盖计划：`../model_eval/reports/sft_coverage_plan_2026-12-01.json`；生成/审批漏斗：`../model_eval/reports/sft_coverage_generation_2026-12-01.json`。
- 56 个 category-purpose 语义定义：`../6h_cross_app_intent/config/purpose_definitions.yaml`。
