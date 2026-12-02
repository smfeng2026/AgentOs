# MNN 端侧部署说明（HarmonyOS / CPU）

> 状态：2026-12-02。模型 = Qwen3-0.6B + V4-A SFT（意图发现 + 证据关联用途）。
> 量化诊断与精度回验数据见 `../model_eval/reports/mnn_export_quantization_2026-12-02.json` 与 `../model_eval/reports/deploy_export_check.json`。

## 1. 交付物

| 目录（`model_store/derived/`） | 体积 | 用途 |
|---|---|---|
| `qwen3-0.6b__v4.3__merged__bf16/` | 1.2 GB | HF 合并模型，llmexport 的标准输入 |
| `qwen3-0.6b__v4.3__torchao__int8/` | 736 MB | torchao int8（HF 生态备用） |
| `qwen3-0.6b__v4.3__mnn__fp16/` | 1.2 GB | MNN 16bit 权重，精度基准 |
| **`qwen3-0.6b__v4.3__mnn__int8/`** | **595 MB** | **MNN 部署主候选** |
| `archive/qwen3-0.6b-v4-a-mnn-int4/` | 311 MB | ❌ 不可用（min-max int4 破坏 SFT 行为） |
| `archive/qwen3-0.6b-v4-a-mnn-int4-hqq/` | 403 MB | ❌ 不可用（HQQ int4 + lm_head 8bit 仍退化） |

## 2. 关键诊断结论（2026-12-02）

1. **4bit 量化对 SFT 后的 0.6B 不可用**：int4（min-max block128 与 HQQ block64+lm8 两种）都导致语义早期分歧 → 过度拆分成 ~30 个意图 → 1600 token 截断 / 输入回声。0.6B 小模型对权重量化噪声远比大模型敏感。
2. **int8 与 fp16 权重保持结构正确**：单意图、完整 JSON、类目正确；存在少量近 tie token 翻转（如 business_development→business，非法值由 taxonomy repair 兜底为 unknown）。
3. **MNN 运行时/导出链路正确性已验证**：首 token logits 与 HF 一致（33.09 vs 33.5），前 8 token 与 HF greedy 完全一致且确定性。
4. **版本匹配是硬约束**：pip 发行版 MNN wheel 跑不了本地源码快照导出的模型（算子版本差）。**端侧必须用与 llmexport 同一份 MNN 源码构建运行时**（本机 `/home/media/mnn-src`，3.6.2 快照）。

## 3. pymnn / API 使用注意（踩坑记录）

- `llm.create(config_path)` 之后**必须显式 `model.load()`**，否则 generate 返回空（Status -1 = NOT_LOADED）。
- Python `generate(ids)` 的 C 绑定默认 `max_new_tokens=0`（只做 prefill）！必须 `model._c_obj.generate(ids, 1600)` 显式传上限。
- 协议对齐做法：用 HF tokenizer 构造 canonical system prompt + `enable_thinking=False` chat template，token ids 直接喂 MNN，绕开 MNN 内部模板（内部模板默认开 thinking）。
- 样本之间 `model.reset()` 清 KV/history。
- 运行配置：`sampler_type=greedy`、`thread_num=4`（端侧大核数）、`max_new_tokens=1600`。

## 4. 端侧运行时守卫（必须）

```
解析 JSON → 校验 intents 为非空 list、必需字段齐全、event_id 引用有效
  ├─ 通过 → 输出
  └─ 失败/截断/回声 → 重试 1 次（可加 repetition_penalty≈1.05）→ 仍失败丢弃本窗口
```
背景：bf16 合并版在 60 条中有 2 条 fact-only 残缺输出；量化/数值噪声会放大小概率结构退化。MNN int8 的退化率以 60 条回验为准（已完成：格式 0.983，1 条 fact-only 残缺，schema 守卫兜底）。

## 5. 内存与延迟预算（int8，7.2K token 窗口）

- 权重：~595 MB（mmap 可进一步降驻留）。
- KV cache：~112 KB/token（fp16）× 7.2K ≈ 0.8 GB；开 `kvcache_mmap`/量化 KV 可降。
- 峰值估算：**~1.4 GB**（int8 + fp16 KV）；8 GB 设备无压力。
- x86 服务器实测：prefill ~260-340 tok/s，decode ~75 tok/s，单窗口 ~60 s。
  旗舰移动 CPU 预计 decode 20-40 tok/s，单窗口 1-2 分钟，适配 6 小时周期后台任务。
- 鸿蒙后台执行：用长时任务/延迟调度，建议充电空闲时跑。

## 6. 复现命令

```bash
# 导出（在 mnn-src/transformers/llm/export 下）
python llmexport.py --path <bf16合并目录> --export mnn --quant_bit 8 --quant_block 128 --dst_path <输出目录>

# 服务器侧精度回验（x86 CPU）
cd model_finetune
.venv-train/bin/python scripts/predict_mnn.py --model ../model_store/derived/qwen3-0.6b__v4.3__mnn__int8 \
  --gold ../model_eval/runs/2026-12-02__deploy-check__v4-a-exports__v4.3-test60/gold.jsonl \
  --output ../model_eval/runs/adhoc/pred_mnn_int8.jsonl
.venv-train/bin/python scripts/check_mnn_export.py
```

## 7. 待办

- [x] int8 60 条全量回验通过：Intent F1 1.0，证据 micro-F1 0.872，purpose 0.898，格式 0.983（1 条残缺，schema 守卫兜底）。
- [x] 魔塔发布并下载回验：`smfeng/qwen3-0.6b-6h-intent-v4-a-mnn`（int8/fp16/模型卡/SHA256SUMS，16/16 哈希通过）。
- [ ] 端侧（HarmonyOS NDK）用同版本源码构建 MNN + llm 引擎，真机复测 60 条。
- [ ] 若端侧内存紧张：评估 KV 量化 / mmap；**不要**降到 4bit 权重。
- [ ] App-heldout / entity-heldout / 真实数据评测（生产签收前，见能力边界文档 §1）。