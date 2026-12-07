# prefix KV cache 端侧评测报告（float KV / mode-8）

> 日期：2026-12-07 · 设备：HarmonyOS arm64 真机（FMR0223916016245）
> 模型：`mnn-pocket-0.3b__v4.3__mnn-qat-int4__v5-a`（MNN-Pocket-0.3B，INT4 QAT，~173MB，GQA 14Q/2KV）
> 引擎：MNN 3.6.2 本机快照 · 协议：V5.1 · 解码：greedy，non-thinking，`max_new_tokens=800`
> 配置：`reuse_kv=true` + `attention_mode=8`（float KV）
> 样本：`c09-s02-1a0fabed`，完整 prompt 2393 tok，其中共享 system 块 787 tok

---

## 1. 结论

KV 复用**机制成立、有真实收益**，但收益集中在 prefill / 首 token，且受引擎非确定性影响，单次端到端数字有水分。

- **第二次起（增量档）**：prefill 少算 787 tok（−32.9%），**首 token −3.98s（−32.8%）**，这是干净、可精确归因的收益。
- **decode 不被拖累**：复用档 decode 46.7 tok/s ≈ OFF 45.3 tok/s。float KV 保住了 GQA decode 批处理。
- **首次（暖机档）≈ OFF**：总耗时 21.05s vs 20.99s（+0.06s，噪声内），符合「首条必须全量 prefill 灌缓存」的设计。
- **端到端 −26.6% 有水分**：其中约 1.4s 来自这次输出恰好更短（403→340 tok），**可归因于复用的净收益约 19–20%（~4s）**。
- **默认仍暂关**：引擎存在 run-to-run 非确定性，单次字节比较不可用；开启前应做批量质量+计时 A/B（见 §6）。

---

## 2. 机制：为什么用 float KV（attention_mode=8）

每条样本共享同一段 V5 system prompt（787 tok）。复用让这段 system 的 KV 常驻，样本间只 prefill 用户增量。

- `reuse_kv=true` 让 `generate_init` 跨调用保留 `history_tokens`（MNN `llm.cpp:1005/1015`）。
- **关键：传 `attention_mode=8`（float KV），不传 10。** MNN 只在 `reuse_kv && mode==10` 时把 hint 强制改成 9（int8-K，`llm.cpp:273`）；
  而 int8-K 会关闭 **GQA decode 批处理**（`CPUAttention.cpp:214` 要求 K/V 均为 float）。
  mode 8 → hint 保持 8 → float KV → GQA 批处理保留 → decode 不被拖累。这是本配置的核心。
- 样本间用 `eraseHistory(sysLen, 0)` 丢掉 system 之后的 KV，**不能用 `reset()`**（reset 无条件清空 history_tokens，system KV 一起没）。
- 首条样本全量 prefill（暖机），第二条起走增量。
- 三层运行时自校验（`prepareKvLayout`）：system 块须为完整 prompt 的字符串前缀 → token 级前缀 → token 可拼接；
  任一失败整条降级为全量 prefill，只损速度不损正确性。
- MNN 内置 `prompt_cache` 不适用本场景：它要求新 prompt 以旧 prompt 为前缀（续写），本场景每条 user 不同会回退全量（`llm.cpp:1396`）。

实现：`predictIntentApp/entry/src/main/cpp/napi_bridge.cpp`、`service/InferenceService.ets`（`reuseKv` 开关 + `setReuseKv` 重载）、首页「KV复用 开/关」胶囊。

---

## 3. 实测数据（同样本，三档）

| 档位 | prefill tok | prefill 耗时 | prefill tok/s | decode tok/s | 输出 tok | 首 token | 总耗时 |
|---|---|---|---|---|---|---|---|
| **OFF**（float KV，无复用） | 2393 | 12.09s | 198.0 | 45.3 | 403 | 12.12s | 20.99s |
| **ON 首次**（暖机，全量） | 2393 | 10.57s | 226.4 | 47.3 | 494 | 10.62s | 21.05s |
| **ON 第二次**（增量） | **1606** | **8.13s** | 197.6 | **46.7** | 340 | **8.15s** | **15.40s** |

派生量：

- prefill 省 tok：2393 − 1606 = **787**（恰为 system 块，占 32.9%）→ 机制确实生效。
- 首 token：12.12 → 8.15s，**省 3.98s（−32.8%）**；精确等于 787 tok ÷ 198 tok/s = 3.98s → **纯 prefill 收益，干净可归因**。
- prefill 耗时：12.09 → 8.13s，省 3.96s。
- 总耗时：20.99 → 15.40s，省 5.59s（−26.6%）；但输出 403 → 340 tok（少 63 tok ≈ 1.39s decode），
  **扣除输出长度运气，复用净收益 ≈ 4.2s（~20%）**。
- 首次 vs OFF：+0.06s（暖机无收益，符合预期）。
- decode tok/s：45.3 / 47.3 / 46.7 → **复用不拖累 decode**（float KV 保住 GQA 批处理）。

原始落盘：`predictIntentApp/results/kv_ab_runs.jsonl`（设备沙箱 `filesDir/kv_ab_runs.jsonl` 拉取，含 `kv_mode` 字段）。

---

## 4. 收益归因（哪些是真、哪些是水分）

| 现象 | 归因 | 可信度 |
|---|---|---|
| 首 token −3.98s | 跳过 787 system tok 的 prefill，精确等于 787/198 | **高**（机制必然） |
| decode tok/s 不降 | float KV 保留 GQA decode 批处理 | **高**（源码 + 实测一致） |
| 首次 ≈ OFF | 暖机必须全量 prefill | **高**（设计如此） |
| 端到端 −26.6% | 其中 ~1.4s 是输出恰好更短（403→340），非复用功劳 | **中**（净收益 ~20%） |

要点：**复用真正稳赚的是 prefill / 首 token；端到端百分比会被输出长度波动放大或缩小，不能只看单次总耗时。**

---

## 5. 重要局限：引擎非确定性，单次字节比较不可用

实测发现**同配置、同权重、greedy，输出仍每次不同**：

- OFF 跑两次：输出 413 tok vs 403 tok。
- ON 首次（全量 prefill）vs OFF（全量 prefill）：494 tok vs 403 tok。

这是 MNN 多线程浮点归约顺序不定带来的 run-to-run 非确定性，被 greedy 在近似平局处放大。结论：

1. **「逐字节一致」不能作为正确性判据**——连 OFF 对 OFF 都不一致。早期用字节相等判 KV 复用「正确性红灯」是误判，分叉里混着引擎本身的非确定性。
2. 正确性应改用**质量指标**（`AGENTS.md` 六类：意图识别 / 意图数量 / 事件关系 / 证据归属 / 引用有效性 / 格式合法性），在**多样本**上比 ON/OFF 的分布，而非单次字节相等。
3. 本报告 n=1、方差大（输出 340/403/494 跨度），单次端到端百分比仅供方向参考，**最终结论需批量重复**。

---

## 6. prefill KV cache 的适用场景

KV 复用值不值，取决于负载形状。本场景在 mode-8 下「值得开」，但收益主要在首 token；一般判据：

**值得开：**
1. **共享前缀长且占比高**：长 system / 大量 few-shot / RAG 长文档前缀，prefill 被前缀主导，复用省得多。
2. **多轮 / 增量上下文**：history 随轮次增长，共享前缀越来越大，复用收益随轮次放大。
3. **TTFT 敏感的交互应用**：用户只感知首 token，后续 decode 流式输出可掩盖总耗时——本测 −33% 首 token 正是这类价值。
4. **prefill ≫ decode 的负载**：超长输入 + 极短输出（分类/槽位抽取），prefill 主导，复用直接转化为端到端收益。
5. **引擎内核成熟且数值稳定**：复用内核 decode 不慢于默认、KV 裁剪保证位置一致。本测 mode-8 float KV 满足 decode 不慢。

**不值 / 需谨慎：**
1. **单轮独立样本 + 短前缀**：本场景每条 user 不同、共享前缀仅 system（V5 已压到占 prefill ~33%），复用天花板有限，端到端净收益 ~20% 而非首 token 的 33%。
2. **decode 主导 + 输出长度波动大**：端到端百分比被输出长度运气主导，单次对比不可靠。
3. **引擎把 reuse 与 int8-K 绑死**：若被迫用 int8-K（如 mode 10→9），GQA decode 批处理被关，decode 变慢会吃掉 prefill 收益——**务必用 float KV（mode 8）规避**。
4. **要求逐字节确定性**：引擎多线程非确定性下无法满足，需改用质量指标验收。

一句话：**前缀越长越共享、输出越短、越只在乎首 token、引擎越稳——KV 复用越值。本场景靠 mode-8 float KV 拿到了首 token 的实收益，端到端净收益约 20%，开启前需批量质量验证。**

---

## 7. 后续

- **默认暂保持 `reuseKv=false`**，开关保留。
- 开启前做**批量质量+计时 A/B**：多样本（如 48 条 test）分别 ON(mode8)/OFF，按六类指标比质量、比平均耗时与方差，确认质量不回退、收益稳定。
- 引擎层可进一步查：多线程浮点归约是否可固定顺序以恢复确定性；`eraseHistory` 后 RoPE/KV 布局是否引入额外漂移。
- MNN 升级后按 §8 重测。

---

## 8. 复现步骤

```bash
cd scene/aidesk/predictIntentApp
./scripts/build_hap.sh                      # 注入本地签名 + 组装签名 HAP
# hdc 安装（显式 -t 设备号；推送后比对字节数再 bm install -r，保留沙箱数据）

# 真机 A/B（同一条样本，float KV / mode-8）：
#   1. KV复用 开 → 推理样本A（首次暖机，全量）→ 再推理样本A（第二次，增量）
#   2. KV复用 关 → 推理样本A（全量）
# 每次推理自动追加 filesDir/kv_ab_runs.jsonl（含 kv_mode：8=ON float KV，0=OFF）

# 拉取 + 分析
hdc -t <设备> file recv \
  /mnt/debugtmp/100/debug_hap/com.example.predictintentapp/data/storage/el2/base/haps/entry/files/kv_ab_runs.jsonl \
  results/kv_ab_runs.jsonl
python3 scripts/analyze_kv_ab.py results/kv_ab_runs.jsonl
```

协议一致性回归（改转换器/还原器后必跑）：`node scripts/test_protocol_node.js`（12 向量 + 7 边界）。