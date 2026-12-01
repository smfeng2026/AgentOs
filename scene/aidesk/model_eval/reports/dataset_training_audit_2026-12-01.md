# 当前数据集与 SFT 训练完整审计 — 2026-12-01

## 总结

最新代码 `f3cadc4` 和最新魔塔数据均通过了原有发布检查，但这**不代表可以直接再次训练并稳定达标**。P3 解决的是“每个 category 同时出现在 train/test”，没有解决 category-purpose 组合覆盖、unknown 校准、训练/推理 prompt 一致性和 purpose 字段监督不足。

**建议：当前数据先不要直接开始新的完整训练。** 先消除下述 P0 阻塞项，再训练；若目的是研究“未见过 purpose 的泛化”，必须显式作为研究实验运行，不能拿这种结果直接当生产指标。

## 当前数据集

- 魔塔包：`smfeng/6h-crossapp-intent`，SHA256 全部通过。
- 2001 条 approved；76 个模板；无未审批样本混入。
- Split：train 1381 / validation 290 / test 193 / challenge_test 137。
- 标签合法性审计：0 个非法 category-purpose 标签。
- 原有 release coverage：通过；无 exact/near duplicate 阻塞错误。
- 捷径探针 balanced accuracy 约 0.532～0.583，接近 majority 0.501，未发现明显表面捷径门问题。

### Split 的 unknown 分布

| Split | 样本数 | 意图数 | unknown 数 | unknown 比例 |
|---|---:|---:|---:|---:|
| train | 1381 | 1519 | 277 | 18.2% |
| validation | 290 | 320 | 18 | **5.6%** |
| test | 193 | 197 | 1 | **0.5%** |
| challenge_test | 137 | 184 | 69 | **37.5%** |

训练与验证/测试的 unknown 分布差异过大。把 test 和 challenge_test 合并后会得到看似接近 train 的整体比例，但两者实际考察的是不同能力，不能合并后只看一个 unknown 指标。

## P0：训练前必须处理的问题

### 1. Category 覆盖不等于 category-purpose 覆盖

当前留出集 381 个意图中：

- **81 个（21.3%）的 category-purpose 组合在训练集完全缺失**；
- 另外 **183 个（48.0%）组合训练样本不足 30 条**；
- 两类合计影响 264 个留出意图（69.3%）。

零训练覆盖的留出组合：

| Category | Purpose | 留出数量 |
|---|---|---:|
| family | unknown | 27 |
| finance_admin | banking | 28 |
| learning | skill_up | 26 |

训练不足 30 条的留出组合：

| Category | Purpose | Train | Holdout |
|---|---|---:|---:|
| entertainment | unknown | 12 | 12 |
| family | family_gathering | 27 | 25 |
| family | renovation | 28 | 21 |
| health_service | checkup | 24 | 25 |
| health_service | unknown | 1 | 28 |
| learning | hobby | 21 | 2 |
| shopping | gift | 26 | 28 |
| shopping | household | 28 | 20 |
| travel | business | 1 | 22 |

这会造成“训练正常收敛，但测试注定不稳”。解决方式不是把现有 test/challenge 直接搬进 train，而是：

1. 为缺失/稀有组合生成新的、非留出模板组；
2. 保留组隔离，同时要求同一 purpose 至少出现在另一个训练模板组；
3. 将“留出组合零训练覆盖”加入训练前硬门；
4. 若确实要评估未见标签泛化，单独标注为 generalisation 实验，不与生产 closed-set 指标混用。

机器可读审计：`model_eval/reports/sft_preflight_2026-12-01.json`。

### 2. 已确认的训练/推理 prompt 不一致

旧训练脚本使用 Qwen3 默认 chat template：

```text
<|im_start|>assistant
```

旧推理脚本使用 `enable_thinking=False`：

```text
<|im_start|>assistant
<think>

</think>
```

训练标签紧跟第一种 prompt，真实生成却从第二种上下文开始。必须让训练和推理都显式固定 `enable_thinking=False`，并添加一致性测试。否则即使数据完全正确，也会引入额外分布偏移。

### 3. Purpose 监督被输出中其他 token 稀释

当前训练样本平均约 1144 个监督 token，purpose 通常只有 1～数个 token。普通 causal-LM loss 主要优化事件列表、关系、事实和其他字段，不会优先解决 purpose。

下一轮应给 purpose 字段的 key/value token 加权，并单独记录 validation purpose accuracy、合法率、known/unknown 指标。仅观察总 eval loss 不足以判断目的能力。

## P1：数据与训练需要改进的问题

### 类别和状态长尾

- `travel:business` 训练仅 1 条；部分 purpose 零覆盖。
- completed status 仅 14 条。
- 事件关系 contradictions 252 条，相对 related_interest 16585 / unrelated 20685 很少。
- 需要按“组合”而不是按总样本数分层生成和审计。

### 旧 inverse-sqrt 采样只能作为实验选项

taxonomy v2 的合法率由 84.27% 提升到修复后 98.62%（旧报告为匹配子集口径；新工具同时报告全部预测与匹配子集），但 Purpose Accuracy 保持 33.4%，unknown recall 由 50% 降到 21.9%。因此：

- 保留实现用于复现和对照；
- 默认关闭，不作为下一轮必选优化；
- 不得把加权采样描述为已经验证有效。

### 不缺少 token 长度，不应盲目增大 max_seq_len

最新 train/validation 经原 Qwen tokenizer 实测：

- train 最大 5468 token，validation 最大 5290 token；
- 两者 >6144 的样本均为 0；
- 现有 `max_seq_len=6144` 不会截断这些样本。

因此增加上下文长度不是当前修复点。若后续 prompt 增加词表和示例，需要重新跑长度审计。

### 旧训练暂未显示明显过拟合

v1 validation loss：0.1828 → 0.1671 → 0.1657；v2：0.1885 → 0.1751 → 0.1715。三轮均下降，最后一轮最好。单纯增加 epoch 或盲目早停都不是当前重点。新 validation 覆盖变化后，可再启用基于代表性验证指标的最佳 checkpoint 选择。

## P2：评测设计需要补充的问题

1. **分开报告 test 与 challenge_test**：二者 unknown 比例分别 0.5% 和 37.5%，合并会掩盖校准问题。
2. **raw 与 repaired 同时报告**：词表回退只能提升合规率，不能冒充语义准确率提升。
3. **增加实体隔离评估**：当前仍有 41 个实体跨 train/test，4 个高风险重叠：降噪耳机、古北水镇、朝阳大悦城、怀柔。
4. **增加 App-held-out 评估**：当前没有只出现在 holdout 的 App；现有结果不能证明未见 App 泛化。
5. **增加真实数据评估**：当前 2104 个 manifest 全部由 DeepSeek 合成。现有 2001 条 approved 是合成数据审批，不代表真实用户行为覆盖。
6. **避免反复用同一 holdout 调参**：旧 508 条已参与 v1/v2 优化分析，应视为开发集；最终结论需要新留出集。

## 旧模型结果应如何使用

旧 v1/v2 的 Intent F1、格式率、grounding 等结果只适用于旧版 508 条数据。最新数据已改变模板分组和 split 分布，不能把旧分数直接当最新模型在当前数据上的成绩。它们仍可用于定位问题、回归比较和复现，但不作为最新上线依据。

## 备份代码与报告处置结果

### 已恢复并适配

- `.gitignore`：恢复 `ds/`、`outputs/`、`.venv-train/` 忽略，避免本地产物误入 Git。
- `src/taxonomy.py` / `src/labeling_policy.py`：封闭词表注入和非法 purpose 回退仍有价值。
- `src/evaluator.py` / `src/cli.py`：raw/repaired taxonomy 合规指标仍有价值。
- `scripts/train_sft.py`、`predict_sft.py`、`run_sft_qwen3_0.6b.sh`：是本地训练/推理必需实现；恢复后修复 non-thinking 一致性并接入训练前审计。
- 相关单元测试、README 文档：恢复。
- `purpose_optimization_2026-11-30.md/json`：作为历史对照报告保留，明确其旧数据背景。

### 未恢复

- `config/mid_pilot_tasks.json`：属于旧中间放量计划，已被最新模板、P0～P3 代码及当前数据计划取代，避免混淆。
- 有用内容已恢复并适配，无用旧配置未恢复；临时备份目录已删除。

## 当前验证结果

- 最新 6h 代码、恢复实现和新增审计门合计 **77 项单元测试通过**。
- 当前训练前门会拒绝直接训练：3 个留出组合零训练覆盖。
- Qwen3 non-thinking 训练/推理对齐检查通过。
- 新增审计工具：`scripts/audit_sft_data.py` 与 `src/sft_audit.py`。

## 推荐执行顺序

1. 恢复有作用的备份代码和报告，接入 `audit_sft_data.py` 训练前门。
2. 修复 Qwen3 non-thinking 训练/推理一致性，并加入测试。
3. 为缺失 purpose 创建新的非留出训练模板组；重新发布数据，使零覆盖错误为 0。
4. 添加 purpose 语义定义、正反例和 purpose 字段级 loss；稀有类采样默认关闭，单独做消融。
5. 分别跑 validation、test、challenge、实体隔离和 App 隔离评估；先过小样本冒烟，再启动完整训练。
6. 最后用新的真实/合成留出集确认，不再使用旧 508 条作为唯一上线依据。
