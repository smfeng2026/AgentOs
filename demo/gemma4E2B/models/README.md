# gemma-4-E2B 权重

来源：`ggml-org/gemma-4-E2B-it-GGUF`（Hugging Face）。本目录的权重不提交版本库。

| 文件 | 大小 | sha256 | 用途 |
|---|---|---|---|
| `gemma-4-E2B-it-Q4_0.gguf` | 2,841,481,184 B | `8e30dff3ac4c8434c49a7036fa15564bdbb6044e42bf04550bf1a096ad7e6a52` | 语言模型，4-bit |
| `mmproj-gemma-4-E2B-it-Q8_0.gguf` | 557,368,096 B | `042cc2561806cd3b5cb5efb25cab76911e3100c43cc09d854904f921924b1429` | 视觉 + 音频编码器 |

选型依据：

- 手机端 4-bit，官方给出的移动端多模态内存约 1.1 GB；BF16（9.3 GB）和 Q8_0（5.0 GB）不适合手机。
- `mmproj` 选 Q8_0 而不是 BF16，省 0.43 GB，编码器体积小、精度损失可忽略。
- 不下载 `mtp-*`（多 token 预测草稿模型，投机解码用），当前未接入。

下载与校验（可断点续传）：

```bash
scripts/fetch_models.sh            # 默认从 ModelScope 镜像下载，失败回退 hf-mirror.com
```

上设备：

- 商用 HarmonyOS 设备：在应用里点「从镜像下载」，或点「从电脑传输」并先在电脑端运行 `scripts/serve_models.sh`。
- OpenHarmony 设备、模拟器、已 root 的设备：`scripts/deploy_models.sh`（`hdc file send` 直写沙箱）。

许可：Gemma 模型权重受 Google Gemma Terms of Use 约束，使用前请确认条款。
