# 端侧 CPU / 峰值内存基准报告（MNN-Pocket-0.3B INT4 · KV 复用 OFF vs ON）

> 日期：2026-12-09 · 设备：**华为 SGT-AL10（Kirin，14 核：小核 0–3 @1.72GHz / 大核 4–13 @2.27GHz），16GB RAM**，HarmonyOS 7.1
> 模型：`mnn-pocket-0.3b__v4.3__mnn-qat-int4__v5-a3`（INT4 QAT，权重 ~173MB）
> 协议：V5.1 训练版 prompt（sha `19dcdc7c…`）· greedy · non-thinking · cap 800 · MNN 4 线程
> 样本：`c09-s02-1a0fabed`，prompt **2518 tok**，共享 system 块 **912 tok**
> KV 复用 ON = `attention_mode=8`（float KV）+ `reuse_kv`，样本间 `eraseHistory` 只 prefill 用户增量

---

## 1. 测量方法（无需改 App / 无需 root）

- **峰值内存**：`/proc/<pid>/status` 的 `VmHWM`（进程启动以来最高 RSS）；`VmRSS` 当前值。
- **CPU**：`/proc/<pid>/stat` 的 `utime+stime`（ticks，CLK_TCK=100）差分 ÷ 时间差 ×100 = CPU%（多核可 >100）。
- **采样**：设备侧 shell 每 0.2s 读 /proc 写 CSV（`scripts/device_sampler.sh`），无逐次 hdc 开销。
- **阶段对齐**：App 落盘 `kv_ab_runs.jsonl`（`ts/prefill_us/ttfa_us/total_us/prefill_len/kv_path`）；
  用 `date -u +%s.%N − /proc/uptime` 求时钟偏移，把推理窗映射到采样 uptime，切 prefill / decode。
- 脚本：`analyze_perf.py`（分析）、`collect_one_run.sh`（同样本「重新推理」单次采集）。
- **峰值口径**：ON 组每次重启 App 清零 HWM 后采集；OFF 组同进程连跑，HWM 为累计峰值。跨组比峰值用「推理窗内 RSS 峰值」更公平。

---

## 2. KV 复用 OFF（默认，3 次同样本）

| run | 输出 tok | prefill s（tok/s） | decode s（tok/s） | 总耗时 s |
|---|---|---|---|---|
| 1 | 423 | 8.58（293） | 5.80（72.7） | 14.42 |
| 2 | 355 | 8.52（295） | 4.76（74.3） | 13.32 |
| 3 | 408 | 8.61（292） | 5.55（73.3） | 14.20 |
| **均值** | 395 | **8.57（294）** | **5.37（73.4）** | **13.98** |

CPU / 内存（OFF）：

| 阶段 | CPU 均值 | CPU 峰值 | RSS 峰值 |
|---|---|---|---|
| 空闲（加载后） | ~1% | — | ~300MB |
| Prefill | 366–367% | 412–451% | 452–492MB |
| Decode | 397–451% | 464–489% | 441–466MB |
| 整段 | 379–398% | **489%** | **492MB（HWM）** |

---

## 3. KV 复用 ON（mode-8 float KV）

| 档位 | 实际 prefill tok | prefill s | 实际 prefill tok/s | 首 token s | decode tok/s | 输出 tok | 总耗时 s |
|---|---|---|---|---|---|---|---|
| 首次（暖机 warm-full） | 2518（全量） | 8.41 | 299 | 8.45 | 73.4 | 423 | 14.20 |
| **第二次（增量 delta）** | **1606（省 912）** | **5.52** | 291 | **5.54** | 74.4 | 521 | 12.53 |

CPU / 内存（ON）：

| 档位 | prefill CPU | decode CPU | 整段 CPU 均/峰 | 推理窗 RSS 峰值 | HWM |
|---|---|---|---|---|---|
| 暖机 | 367% | 443% | 396% / 485% | 451MB | 455MB |
| 增量 | 379% | 452% | 418% / 476% | 472MB | 472MB |

---

## 4. OFF vs ON 对比（核心结论）

| 指标 | OFF | ON 增量 | 变化 | 说明 |
|---|---|---|---|---|
| **prefill 耗时** | 8.57s | **5.52s** | **−3.05s（−36%）** | 少算 912 system tok，干净可归因 |
| **首 token（TTFT）** | ~8.6s | **5.54s** | **−34%** | 同上，复用最大收益 |
| prefill 吞吐 | 294 tok/s | 291 tok/s | **≈不变** | 复用是「少算 token」，不是「每 token 更快」 |
| decode 吞吐 | 73.4 tok/s | 74.4 tok/s | **≈不变** | float KV 保住 GQA 批处理，decode 不受拖累 |
| **峰值内存** | ~492MB | ~472MB | **≈持平** | 全上下文 KV 仍要分配，复用不降峰值 |
| CPU 占用 | ~4 核（390%） | ~4 核（418%） | ≈不变 | 仍 4 线程满载，只是 prefill 阶段更短 |
| 端到端总耗时 | 13.98s | 12.53s | 表面 −10% | **不可直接比**：ON 这次输出 521 tok vs OFF 均值 395，输出长度非确定 |

**一句话**：KV 复用在本机**实打实省的是 prefill / 首 token（−34~36%）**；decode 速度、峰值内存、CPU 核数都不变；
端到端百分比被输出长度波动污染，不能拿单次总耗时当收益。**首次暖机无收益**（必须全量灌缓存），第二次起才省。

---

## 5. 论文参考值与差异解释

### 5.1 参考（arXiv:2611.12311 Table 4，MNN-Pocket-0.3B × 骁龙 8 Gen 5 × CPU）

> 4 CPU 线程 · INT4 · low-precision/low-memory · greedy · **512 tok** prefill/decode 基准
> **prefill 930 tok/s · decode 251 tok/s**

### 5.2 本机 vs 论文

| | 本机 Kirin（SGT-AL10） | 论文 骁龙 8 Gen 5 | 差距 |
|---|---|---|---|
| prefill | ~294 tok/s | 930 tok/s | ~3.2× |
| decode | ~73 tok/s | 251 tok/s | ~3.4× |
| 大核频率 | 2.27GHz | ~4GHz 级（Oryon） | ~2× |
| 上下文 | 2518 + ~400 | 512 | 本机更长 |
| 线程 / 量化 | 4 / INT4 | 4 / INT4 | **相同** |

### 5.3 差异原因（按影响排序）

1. **SoC 与内存带宽（主因）**：decode 是**权重内存带宽瓶颈**——batch=1 每生成 1 tok 要把 ~173MB 权重读一遍，
   速度 ≈ 有效带宽 ÷ 权重大小。
   - 本机：73 tok/s → 13.7ms/tok → **~12.6 GB/s** 有效带宽。
   - 论文：251 tok/s → 3.98ms/tok → **~43.5 GB/s**。
   带宽差 ~3.5×，精确对应 73 vs 251。Kirin（LPDDR5）对 8 Gen 5（LPDDR5X + 更高频 Oryon），硬件上限决定，软件抹不平。
2. **大核频率 ~2×**：2.27GHz vs ~4GHz 级，prefill 计算密集部分直接受影响（294 vs 930 里含频率+IPC+带宽综合）。
3. **无 SME2**：本机 CPU 特征有 i8mm/fp16/sve 但**无 sme2**，MNN 的 SME 混合矩阵 decode 快路径
   （`CPUAttention.cpp:380`，需 supportSME2）用不上，走 NEON i8mm 路径。
4. **上下文更长（次要）**：本机 2518+~400 ≈ 2900 tok vs 论文 512，KV cache 更大，每步 attention 多读 KV；
   但 decode 仍由权重读取主导，此项次要。

**排除项**：不是线程数（都 4）、不是量化（都 INT4）、不是 INT4 快路径缺失（i8mm/fp16 都在）、不是 App bug。
差距是**平台硬件**，非工程配置。

---

## 6. 局限

- **单样本**：未覆盖 prompt 长度对峰值内存/耗时的曲线（KV 随 prompt+输出线性增长，长样本峰值更高）。
- **输出非确定**：引擎多线程浮点归约顺序不定，greedy 放大 → 输出 355–521 tok 波动，端到端总耗时不可单次互比（详见 KV 报告 §5）。
- **设备 USB 偶发掉线**：采集曾断一次；长采集建议屏幕常亮/稳定供电。
- **跨机不可比**：本机 Kirin 与论文 8 Gen 5、与早期 KV 报告的 FMR 设备均不同，绝对 tok/s 不能互比。
- HWM 为进程累计峰值；ON 组已重启清零，OFF 组同进程累计。

---

## 7. 复现

```bash
cd scene/aidesk/predictIntentApp
# OFF：默认即关；ON：首页点「KV复用 关」胶囊切「开」（触发 mode-8 重载）
./scripts/collect_one_run.sh <标签>     # 同样本「重新推理」：启动采样→点击→等完成→拉CSV→分析
python3 scripts/analyze_perf.py results/perf_<标签>.csv results/kv_ab_runs_device2.jsonl <epoch-uptime偏移>
```

偏移：`hdc shell "date -u +%s.%N; cut -d' ' -f1 /proc/uptime"` 两者相减。
原始数据：OFF `results/perf_cpu_mem.csv`/`perf_run2.csv`/`perf_run3.csv`；
ON `results/perf_on_warm.csv`/`perf_on_delta.csv`；计时 `results/kv_ab_runs_device2.jsonl`。
---

## 8. 线程绑核调查与 power=high A/B（2026-12-09）

### 8.1 调查结论：默认确实不绑核

- 推理中抓 `/proc/<pid>/task/*/status`：所有线程 `Cpus_allowed_list=0–13`（全 14 核）→ **无亲和性绑定**。
- 根因：MNN `power` 默认 `"normal"`（`llmconfig.hpp:316`），`CPUBackend.cpp:195-205` 在 normal 下 `mCpuIds` 为空 →
  **不调用 `sched_setaffinity`**，线程由 OS 自由调度（可能落小核）。
- `perfCores:0` 是误导项：用 Apple 专属 `sysctlbyname`，鸿蒙必然 0；Linux 侧 MNN 靠 cpufreq 正确分组。
- 本机实为**三簇**：小核 0–3@1.72GHz / 大核 4–11@2.27GHz / **超大核 12–13@2.75GHz**。

### 8.2 修复：`power:"high"`（NAPI load 前 set_config）

- 生效后亲和性 `Cpus_allowed_list=4–13`（排除小核），计算线程落在 **12/13（2.75GHz）+ 11/8**。绑核确认成功。

### 8.3 A/B 实测（同样本，实际吞吐 tok/s）

| 配置 | prefill | decode | 绑核 |
|---|---|---|---|
| OFF normal | 294 | 73.4 | 否（0–13） |
| OFF high | 301 | 72.9 | 是（4–13） |
| ONΔ normal | 291 | 74.4 | 否 |
| ONΔ high | 284 | 73.3 | 是 |

**净效果 ≈ ±2–3%，在 run-to-run 噪声内，无一致速度收益。**

### 8.4 为什么绑了核却不提速

normal 模式下 **OS 调度器本就把计算线程大多放在大核**（快照见 normal 时线程已在 4/7/12）。
绑核只是把「碰巧在大核」变成「保证在大核」——**消除小核迁移的波动风险（稳定性收益），但不抬高平均吞吐**。
与 8 Gen 5 的 3.5× 差距是硬件带宽/频率，绑核改变不了。

### 8.5 处置

**保留 `power:"high"`**（已成为构建默认）：无速度损失，保证 ≥2.27GHz 大核、避免偶发小核调度导致的离群慢样本。
定位是**稳定性修复，不是提速手段**。原始数据：`results/perf_off_high1.csv`、`perf_on_high_warm.csv`、`perf_on_delta`（device2）。

---

## 9. 仅推理计量（剥离 App 运行时，2026-12-10）

### 9.1 方法（NAPI 桥内计量，不依赖设备采样器）

在 `Generate` 里包裹 response()：
- **CPU（精确）**：generate 前后枚举 `/proc/self/task/*`，对每线程 `utime+stime` 差分，只累加有增量的线程
  （即推理期间真正运行的 MNN 计算线程）→ `infer_cpu_pct = ticks/CLK_TCK / 墙钟秒 ×100`。
- **内存（推理窗）**：generate 前读 VmRSS 作基线；NAPI 内起 2ms 采样线程读 `/proc/self/statm` 取推理窗峰值；
  `mem_delta = 峰值 − 基线` ≈ KV cache + 激活 working set。
- **权重归属**：扫 `/proc/self/smaps` 找 `llm.mnn.weight` 文件映射 RSS。本机返回 **0** → 权重读进**匿名内存**
  （非 file-mmap），含在基线里，无法按文件名切分（符合预期）。
- 字段落盘 `kv_ab_runs.jsonl`：`infer_cpu_pct / rss_before_kb / rss_peak_kb / mem_delta_kb / weight_rss_kb`，结果页同步展示。

### 9.2 三档实测（同样本 c09-s02-1a0fabed，prompt 2518 / system 912）

| 模式 | 推理 CPU | 内存净增 | 推理窗峰值 | 推理前基线 | prefill s | decode tok/s | 输出 tok |
|---|---|---|---|---|---|---|---|
| OFF | 388% | 134MB | 446MB | 312MB | 8.56 | 74.2 | 398 |
| ON 暖机 | 392% | 129MB | 470MB | 342MB | 8.72 | 69.8 | 446 |
| ON 增量 | 400% | 146MB | 426MB | 280MB | 5.87 | 76.3 | 443 |

### 9.3 结论

1. **推理专属 CPU ≈ 388–400%（~4 核）**，与整 app 推理期 CPU（~390–398%）几乎一致 →
   **推理期 CPU 基本全是模型计算，UI/运行时可忽略**。剥离与否对 CPU 结论无实质影响。
2. **推理内存净增 ≈ 130–146MB**（KV+激活 working set），这是剥离 App 基线后模型推理真正多占的内存。
3. **推理窗峰值 426–470MB**（含基线）；基线 280–342MB 随历史 run 残留 KV 波动，故**净增比峰值更稳定可比**。
4. ON 增量峰值（426MB）略低于 OFF（446）/暖机（470）——复用少算 prefill 激活，峰值稍降，但幅度小。
5. 权重 ~173MB 在匿名内存（基线内），smaps 归属失效；要「模型总占用」≈ 权重(基线内) + 净增。

### 9.4 局限

- 内存净增含共享 allocator 碎片/复用开销，非纯 KV；基线随残留 KV 波动。
- `infer_cpu_ticks` 未落盘（仅 pct），如需原始 ticks 可补。
- 设备会锁屏导致 UI 自动化 tap 失效；采集前需唤醒解锁（`power-shell wakeup` + 上滑）。
- 原始数据：`results/kv_ab_inferonly.jsonl`。
