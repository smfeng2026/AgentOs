# DATASET_CARD 模板

> `scripts/package_dataset.sh` 会自动生成本文件并填充实际数字；此模板用于手工补充说明。
> 发布时把填写好的卡片命名为 `DATASET_CARD.md` 放在压缩包根目录。

## 基本信息

| 项 | 值 |
|---|---|
| 数据集名称 | 6H-CrossApp-Intent |
| 版本 / 标签 | `<v2-YYYYMMDD>` |
| 任务 | 跨 App 用户行为 → 意图推理 + 证据关联 |
| 输入窗口 | 6 小时 |
| 每条事件数 | 30（目标 15 相关 + 15 无关） |
| 样本数 | `<自动填充>` |
| 覆盖模板 | `<自动填充>` |
| 语言 | 中文取值、英文 snake_case 字段 |
| 生成模型 | `<generator_model>` |
| 评审模型 | `<judge_model>` |
| 许可 | 合成数据，研究/训练用途 |

## 字段说明

| 路径 | 内容 | 可否进入训练 |
|---|---|---|
| `splits/train.jsonl`、`validation.jsonl` | SFT `messages`（system/user/assistant） | ✅ 输入 |
| `splits/test.jsonl`、`challenge_test.jsonl` | `sample_id` + `model_input` + `gold_label` + `meta` | ✅ 评测 |
| `full_artifacts.tar*` → `model_inputs/`、`gold_labels/` | 单样本输入与监督目标 | ✅ |
| `full_artifacts.tar*` → `scenario_specs/`、`internal_labels/` | 场景规格、注入噪声溯源 | ❌ 内部留档，**禁止泄漏进训练** |
| `full_artifacts.tar*` → `audit_reports/` | 盲标 / 审查 / 裁决 | ❌ 复盘用 |

## 标注口径（摘要）

完整口径见仓库 `docs/标注口径.md`：

- **A** supporting 只给决定性证据；搜索/浏览/查看/比较/协同/出发提醒/模糊邀约为 related_interest。
- **B** 缺地点/实体关联的疑似相关事件保持 unrelated，歧义写入 unknown_information。
- **C** 同品类弱关联 = related_interest；仅同区域异品类 = unrelated。
- **D** 纯浏览样本 supporting 可为空、emerging/low；噪声与难负例不得升格为意图。
- **E** confirmed = 有支付/预订/对方确认（不论未来）；completed = 实际发生。
- **F** D6 以「当前计划 / 调整 / 被取消的计划」为框架，取消退款 = supporting。

## 复现

```bash
sha256sum -c SHA256SUMS
tar -xf full_artifacts.tar.zst        # 或 .tar.gz
```

- 切分由 `config/split_plan.json` 固定，新增样本不重排已有模板组。
- 每条样本 manifest 记录 prompt 哈希、模型、taxonomy 哈希。

## 已知限制

- `completed` 状态样本稀少（当前无「已完成」场景模板），release 配额已下调至 0。
- 强实体连通分量跨计划切分在固定 plan 下只能告警，不能自动重整。
- 全部为合成数据，实体/人物均为虚构。

## 引用

```
6H-CrossApp-Intent <version>, 6-hour cross-app intent reasoning dataset.
```
