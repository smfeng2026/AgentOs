# GPU（Vulkan）与 CPU（6 线程）实测对比

## 结论

本机 GPU 不能作为加速器使用。同一份权重、同一热状态下，Vulkan 后端解码慢 5 倍、预填充慢 250 倍。原因是驱动能力缺失导致 ggml 退回 f32 路径，加上单 token 推理的派发开销，合并抵消了 GPU 的算力优势。默认配置因此走 CPU。

## 测试条件

| 项 | 值 |
|---|---|
| 设备 | SGT-AL10，Maleoon 935，HarmonyOS 7.1.0.18 |
| 热状态 | SoC 60 °C，`scaling_max_freq` 1.53 GHz（两组测量间隔不超过 3 分钟） |
| 模型 | gemma-4-E2B Q4_0，2.84 GB，mmproj Q8_0 |
| 上下文 | 4096，每次测量前强制重启（干净上下文） |
| 线程 / 视觉预算 | `N_THREADS = 6`，`IMAGE_MAX_TOKENS = 140` |
| 问题 | 「用三句话解释什么是端侧大模型」（文本，无图） |
| 采样 | CPU 2 次，GPU 2 次，取并列值 |

## 数据

| 后端 | 预填充 | 首字 | 解码 | 每次测量 |
|---|---|---|---|---|
| CPU（6 线程，dotprod+fp16） | 0.2 s | 0.8 s | 15.1 / 15.5 tok/s | 一致 |
| GPU（Vulkan，全层上卡，KV 也上卡） | 50.9 / 51.6 s | 53.7 / 54.4 s | 3.1 tok/s | 一致 |

差值：解码 4.9×，预填充约 250×。

## 为什么 GPU 更慢

### 1. 驱动缺三项关键能力，ggml 退回 f32 路径

设备能力探测（写成 Vulkan 程序在机上跑，输出见下）：

| 能力 | 本机 | 影响 |
|---|---|---|
| `VK_KHR_cooperative_matrix` | 无 | 用不了矩阵核心，matmul 走 SIMD |
| `shaderFloat16` | 0 | **`device->fp16 = false`**，权重缓冲退成 fp32 |
| `storageBuffer16BitAccess` / `storageBuffer8BitAccess` | 0 | 同上，无法用 16/8 位存储 |
| `shaderIntegerDotProduct` | 0 | Q4_0 的 int8 点积加速不可用 |
| 共享内存 / 线程组 | 32 KB / 1024 | 可用 tile 小，occupancy 低 |
| 显存 | 15 GB + 0.8 GB（统一内存） | 放得下模型，但不带来带宽优势 |

`ggml-vulkan.cpp` 里的门控是硬条件：

```cpp
device->fp16 = !force_disable_f16 && fp16_storage && fp16_compute;
device->fp16 = device->fp16 && vk12_features.shaderFloat16;   // 本机为 0 → false
const uint32_t type_size = device->fp16 ? sizeof(ggml_fp16_t) : sizeof(float);
```

`fp16 = false` 的直接后果：张量和临时缓冲按 4 字节/元素分配，Q4_0 反量化后按 f32 参与运算。相对 fp16 路径，搬运量和寄存器压力接近翻倍，同时失去 f16 SIMD。

### 2. 解码是带宽受限的 GEMV，GPU 没有带宽优势

每个 token 必须把 2.84 GB 权重过一遍。按实测反推有效带宽：

```
CPU：2.84 GB × 15.3 tok/s ≈ 43 GB/s     （接近 LPDDR 上限，说明 CPU 已跑满带宽）
GPU：2.84 GB × 3.1  tok/s ≈ 8.8 GB/s    （仅到带宽上限的 1/5）
```

两边共用同一块统一内存，理论上限相同。GPU 只跑到 8.8 GB/s，说明瓶颈不在带宽，而在**每个算子的派发与同步**：35 层、每层十几个节点，`max_nodes_per_submit` 默认 100，单个 token 仍有多次提交与栅栏等待；f32 路径让每次派发的计算量变大，掩盖不掉固定开销。按 3.1 tok/s 折算约 322 ms/token。

### 3. 预填充 250 倍差距说明固定开销主导

40 token 的提示，CPU 只要 0.2 s（约 5 ms/token），GPU 要 50.9 s（约 1.27 s/token）。若是纯算力问题不会有 250 倍；这个量级只可能来自每 token 数十次提交、每次都等 GPU 完成，加上 f32 路径的额外搬运。

### 4. CPU 侧的条件本身很强

6 线程 + `armv8.2-a+dotprod+fp16`，量化内核走 int8 点积与 f16 SIMD。对一个 2.3B 有效参数、GEMV 为主的模型，CPU 已接近内存带宽上限，GPU 缺少上述指令支持时没有可赢得的部分。

## 什么情况下结论会翻转

- 驱动补上 `shaderFloat16` + `storageBuffer16BitAccess`（ggml 才能走 fp16 路径），或补 `cooperative_matrix`。
- 换用 GPU 原生推理栈（MindSpore Lite / CANN / HiAI），而不是 llama.cpp 的通用 Vulkan 后端。
- 大 batch 的 prefill 场景（长文档、多图）在算力上更吃 GPU；但本机连 prefill 都慢 250 倍，先决条件仍是驱动。
- 减少提交次数：调大 `GGML_VK_MAX_NODES_PER_SUBMIT` 可能缩小差距，未实测。

## 复现与切换

```bash
# 开 GPU 构建
brew install shaderc
scripts/fetch_vulkan_headers.sh
# entry/build-profile.json5: externalNativeOptions.arguments = "-DGEMMA_VULKAN=ON"
# entry/src/main/ets/pages/Index.ets: USE_GPU = true
```

运行时可切换，不必重编：`LoadConfig.useGpu` 控制 `n_gpu_layers`（-1 全上卡）与 mtmd 的 `use_gpu`，加载失败自动回退 CPU。界面模型行会显示 `GPU` 或 `CPU`。

代价：`libgemma.so` 41 MB → 52 MB，HAP 12 MB → 56 MB，首编多约 3.5 分钟（1740 个 shader 走 glslc）。

## 测量注意事项

热降频会污染结论：连跑十几分钟后 `scaling_max_freq` 会被压到 650 MHz，同一份配置的解码从 15.5 掉到 9 tok/s。两组数据必须在同一热状态、交错测量。
