# 训练样本示例（15 条）+ 标签 Schema

本目录提供可直接查看/试跑的**小型训练集**与**标签 Schema**，格式与正式发布的 `splits/train.jsonl` 完全一致。

- `train_sample.jsonl` — 15 条 SFT 样本（抽自魔塔已发布 v2 训练集，1360 条中的前 15）。
- `label_schema.json` — assistant 目标（Gold Label）的 JSON Schema（draft-07）。15/15 已通过校验。

## SFT 行格式

每行一个 JSON：

```json
{"messages": [
  {"role": "system",    "content": "<sft_system + 统一标注口径 labeling_policy>"},
  {"role": "user",      "content": "<model_input JSON 字符串: sample_id/task/window/history_intents/events[30]>"},
  {"role": "assistant", "content": "<Gold Label JSON 字符串, 见 label_schema.json>"}
]}
```

- `user.content` 解析后为 `model_input`：`events` 恰 30 条，字段 `event_id/timestamp/app/action/content`。
- `assistant.content` 解析后为 Gold Label：`intents / event_labels / unrelated_event_ids / global_observations`。
  - `event_labels` 每事件恰一条，与 `intents` 的 supporting/related/contradicting 三列表**镜像**；
  - `confirmed_facts` 只引 supporting/contradicting；`unrelated` 的 `intent_ids` 为空。

## 快速试跑

```python
import json
rows = [json.loads(l) for l in open("train_sample.jsonl")]
for r in rows:
    mi = json.loads(r["messages"][1]["content"])
    gold = json.loads(r["messages"][2]["content"])
    print(mi["sample_id"], len(mi["events"]), gold["global_observations"])
```

## 完整数据

正式训练集（1360 条）与全量产物在魔塔：
https://modelscope.cn/datasets/smfeng/6h-crossapp-intent

```bash
modelscope download --dataset smfeng/6h-crossapp-intent --local_dir ./ds
```

设计与口径见 [`../../docs/数据集设计.md`](../../docs/数据集设计.md)、[`../../docs/标注口径.md`](../../docs/标注口径.md)。
