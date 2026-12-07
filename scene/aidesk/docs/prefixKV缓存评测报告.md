# prefix KV cache 端侧评测报告与适用场景

> 日期：2026-12-07 · 设备：HarmonyOS arm64 真机（FMR0223916016245）
> 模型：`mnn-pocket-0.3b__v4.3__mnn-qat-int4__v5-a`（MNN-Pocket-0.3B，INT4 QAT，~173MB）
> 引擎：MNN 3.6.2 本机快照 · 协议：V5.1（短键输入 + 派生输出 + 短 system）
> 解码：greedy，non-thinking，`max_new_tokens=800`
> 结论：**默认关闭 KV 复用**。端到端仅 ~1% 收益，且输出不保证逐字节一致。开关保留待引擎层修复。

---

## 1. 机制

每条样本共享同一段 V5 system prompt（实测 787 tok）。KV 复用让这段 system 的 KV 常驻，
样本间只 prefill 用户增量：

- `attention_mode=10` + `reuse_kv=true`（必须在 `load()` 前 `set_config`，runtime hint 只在 load 时固定）；
  MNN 会把 attention hint 从 10 改成 9（`llm.cpp:273`）。
- 样本间用 `eraseHistory(sysLen, 0)` 丢掉 system 之后的 KV，**不能用 `reset()`**（reset 无条件清空
  `history_tokens`，system KV 一起没）。
- 首条样本仍全量 prefill（先把 system KV 灌进缓存），第二条起走增量。
- 三层运行时自校验（`prepareKvLayout`）：system 块必须是完整 prompt 的字符串前缀 → token 级前缀 →
  token 可拼接；任一失败整条降级为全量 prefill，只损速度不损正确性。
- MNN 内置 `prompt_cache` 帮不上本场景：它要求新 prompt 以旧 prompt 为前缀（续写），
  我们每条样本 user 内容不同，会直接回退全量（`llm.cpp:1396`）。

实现位置：`predictIntentApp/entry/src/main/cpp/napi_bridge.cpp`（`prepareKvLayout` / Generate 分支）、
`service/InferenceService.ets`（`reuseKv` 开关 + `setReuseKv` 重载）、首页「KV复用 开/关」胶囊。

---

## 2. A/B 实测数据

同一条样本 `c09-s02-1a0fabed`，完整 prompt 2393 tok，system 块 787 tok。三档各跑一次：

| 档位 | 实际 prefill | prefill tok/s | decode tok/s | 首 token | 总耗时 | 输出 tok | 格式 |
|---|---|---|---|---|---|---|---|
| OFF（默认内核） | 2393 | 220.5 | **44.8** | 10.91s | 20.10s | 413 | ✅ |
| ON 首条（warm-full） | 2393 | 210.3 | 41.6 | 11.42s | 21.01s | 400 | ✅ |
| ON 第二条（delta） | **1606** | 178.2 | 37.6 | **9.04s** | **19.91s** | 410 | ✅ |

派生量：

- prefill token 节省：2393 − 1606 = **787**（恰为 system 块，占 32.9%）→ 机制确实生效。
- 首 token：10.91s → 9.04s，**省 1.86s（−17.1%）**。
- prefill 耗时：10.85s → 9.01s，省 1.84s。
- decode 耗时：9.20s → 10.87s，**反增 1.67s**。
- 总耗时：20.10s → 19.91s，**仅省 0.19s（−0.95%）**。
- 理想线性 prefill 节省应为 787/2393 × 10.85 ≈ 3.57s，实际只省 1.84s（**次线性，约理想值 52%**）。

原始落盘：`predictIntentApp/results/kv_ab_runs.jsonl`（设备沙箱 `filesDir/kv_ab_runs.jsonl` 拉取）。

---

## 3. 为什么本场景不适合开启

1. **单轮独立样本，共享前缀占比小。** 每条样本 user 内容都不同，唯一共享的是 system。
   V5 协议已把 system 从 V4 的 2399 tok 压到 787 tok，占 prefill 仅 ~33%（V4 时 ~50%）。
   复用收益天花板被协议优化本身压低了。

2. **decode 主导端到端，prefill 收益被吃掉。** 输出 ~400 tok，decode 占总耗时 ~50%。
   prefill 省的 1.84s 被 decode 多花的 1.67s 几乎完全抵消，净收益 ~1%。

3. **reuse_kv 的 attention 内核 decode 更慢。** hint 10→9 后，decode 速率从 44.8 降到 37.6 tok/s（−16%）。
   OFF 是最后一次跑的却最快，排除发热降频——是 mode-9 内核本身的问题，不是 App 层能解决的。

4. **prefill 节省是次线性的。** 增量 token 仍要对全部 2393 上下文做 attention，只省了 system 部分的
   FFN/embedding，外加 `eraseHistory` 与 KV 操作开销。所以 1606 tok 花 9.01s 而非理想 ~7.3s。

5. **正确性不保证（红灯）。** 三档输出长度 413 / 400 / 410 全不相同：
   - ON-warm-full 与 OFF 都是全量 prefill 却不一致 → 换 attention 内核改变浮点累积顺序，greedy 在近似平局处分叉；
   - ON-delta 与 ON-warm-full 同内核同配置却不一致 → 增量路径存在位置/KV 布局漂移，非 bit-exact。
   按 `AGENTS.md` 六类指标口径（意图/证据归属/引用等），输出分叉可能改变质量指标，不能默认接受。

6. **工程成本高于收益。** 静态全局跨 worker 存活、模式切换需销毁重载、守卫降级逻辑、
   每次推理落盘诊断——维护复杂度远超 ~1% 的端到端收益。

---

## 4. prefill KV cache 的适用场景

KV 复用不是坏技术，只是不匹配本负载。它在以下条件成立时才是纯收益：

1. **多轮对话 / 增量上下文。** 共享前缀随轮次增长（history 越滚越长），复用比例越来越高，
   prefill 节省随轮次放大。本场景是单轮独立样本，前缀固定且占比小，正好相反。

2. **长 system / 大量 few-shot / RAG 长文档前缀。** 当共享前缀占 prefill 大头（如 V4 的 ~50%，
   或检索增强里几千 tok 的文档前缀），复用天花板高。V5 已把 system 压短，收益随之缩水。

3. **TTFT 敏感的交互应用。** 用户只感知首 token 延迟，后续 decode 流式输出可掩盖总耗时。
   此时本测的 −17% TTFT 是有价值的。本评测关注端到端总耗时 + 正确性，TTFT 收益被 decode 抵消。

4. **prefill ≫ decode 的负载。** 超长输入 + 极短输出（分类/槽位抽取只吐几 tok），prefill 主导，
   复用省时直接转化为端到端收益。本场景输出 ~400 tok，decode 占比高，不适用。

5. **服务化批量共享前缀。** vLLM / SGLang 式跨请求 prefix caching，引擎内核经过优化且保证数值一致。
   端侧 MNN mode-9 内核目前 decode 更慢、且不 bit-exact，未达此水平。

6. **引擎内核优化且 bit-exact 时。** 当复用内核 decode 不慢于默认、且 `eraseHistory` 后
   RoPE/KV 布局保证逐 token 一致，复用才是纯收益。当前 MNN 3.6.2 快照两条都不满足。

一句话：**前缀越长、越共享、越增长，输出越短、越只在乎首 token，引擎越成熟——KV 复用越值。
本场景恰好每条都反着来。**

---

## 5. 结论与后续

- **默认 `reuseKv=false`**（`InferenceService.ets`）。首页开关保留，便于引擎修好后重测。
- 真要拿 TTFT 收益，需下沉 MNN 引擎层：
  1. 查 attention mode-9 内核 decode 为何慢于默认；
  2. 查 `eraseHistory` 后 RoPE 位置 / KV 布局是否 bit-exact（消除 400 vs 410 分叉）；
  3. 或评估磁盘前缀缓存（`kvcache_mmap` + `setPrefixCacheFile`）是否比进程内 reuse 更稳——
     但同样要过「逐字节一致」正确性门。
- MNN 升级后按 §6 重测，再决定是否开启。

---

## 6. 复现步骤

```bash
cd scene/aidesk/predictIntentApp
./scripts/build_hap.sh                      # 注入本地签名 + 组装签名 HAP
# hdc 安装（显式 -t 设备号；推送后比对字节数再 bm install）

# 真机 A/B（同一条样本）：
#   1. KV复用 开 → 推理样本A（首条全量）→ 再推理样本A（增量）
#   2. KV复用 关 → 推理样本A（全量）
# 每次推理自动追加到沙箱 filesDir/kv_ab_runs.jsonl

# 拉取 + 分析
hdc -t <设备> file recv \
  /mnt/debugtmp/100/debug_hap/com.example.predictintentapp/data/storage/el2/base/haps/entry/files/kv_ab_runs.jsonl \
  results/kv_ab_runs.jsonl
python3 scripts/analyze_kv_ab.py results/kv_ab_runs.jsonl
```

协议一致性回归（改转换器/还原器后必跑）：`node scripts/test_protocol_node.js`（12 向量 + 7 边界）。