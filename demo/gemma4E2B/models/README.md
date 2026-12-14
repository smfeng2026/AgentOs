# gemma-4-E2B 权重

当前是混合方案：**文本用 Google 官方 QAT，视觉/音频投影器用 ggml-org 的 Q8_0**。

| 文件 | 大小（字节） | sha256 | 来源 |
|---|---|---|---|
| `gemma-4-E2B_q4_0-it.gguf` | 3,349,516,256 | `fa401b55…63a`（完整：`fa401b55b07ee70a54c6dae3903c783a6e65064312529ea57175cb5f8dec6634`） | `google/gemma-4-E2B-it-qat-q4_0-gguf` |
| `mmproj-gemma-4-E2B-it-Q8_0.gguf` | 557,368,096 | `042cc256…429`（完整：`042cc2561806cd3b5cb5efb25cab76911e3100c43cc09d854904f921924b1429`） | `ggml-org/gemma-4-E2B-it-GGUF` |

## 为什么这样配

**文本用 QAT**：Google 的量化感知训练权重在训练期就模拟量化误差，同 4-bit 宽度下精度高于事后量化。代价是文件从 2.84 GB 涨到 3.35 GB，解码速度按体积反比下降：

| 文本权重 | 解码（同热状态对照） |
|---|---|
| ggml-org Q4_0（2.84 GB） | 15.1–15.5 tok/s |
| Google QAT Q4_0（3.35 GB） | 12.9–13.4 tok/s |

慢约 14%，与体积比 1.18× 一致。

**投影器不用官方 BF16**：官方仓库带的是 `gemma-4-E2B-it-mmproj.gguf`（BF16，986 MB）。BF16 在 CPU 上走不到 int8 点积内核，实测视觉预填充 **61.1 s**；换 Q8_0（557 MB）后 **8.7 s**，差 7 倍。投影器参数量小，Q8_0 的精度损失可忽略，因此只换投影器、保留 QAT 文本模型。

两种投影器都可以直接配 QAT 文本模型，mtmd 只校验投影器类型（gemma4v / gemma4a）与张量形状，与文本权重来源无关。

## 下载

```bash
SRC=google scripts/fetch_models.sh      # 取 QAT 文本权重 + 官方 BF16 投影器
# 投影器改用 ggml-org Q8_0：
curl -fL -o models/mmproj-gemma-4-E2B-it-Q8_0.gguf \
  https://www.modelscope.cn/models/ggml-org/gemma-4-E2B-it-GGUF/resolve/master/mmproj-gemma-4-E2B-it-Q8_0.gguf
```

脚本按 20–24 段并行、逐段续传、整体 sha256 校验；已存在的截断文件会被切成前缀段复用。

镜像：`google/` 仓库在 ModelScope 上是 302 跳转，跟随重定向后支持 Range，实测 2.5–6 MB/s；`hf-mirror` 同仓库限速明显，只作备用。

## 上设备

- 商用 HarmonyOS 设备：应用内「下载模型」，文本走 Google 仓库、投影器走 ggml-org 仓库（下载器按文件配置来源）。
- OpenHarmony / 模拟器 / 已 root：`scripts/deploy_models.sh`。

换权重时应用会删掉不用的旧文件（旧 Q4_0 文本 + 官方 BF16 投影器，约 3.17 GB）。

## 许可

Gemma 权重受 Google Gemma Terms of Use 约束，使用前请确认条款。
