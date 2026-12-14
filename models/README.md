# models — 决策模型与多模态依赖

权重不入库（`.gitignore` 已排除），按下方命令下载。`laya/` 为源码副本，其余为权重目录。

| 目录 | 内容 | 体积 | 来源 |
|---|---|---|---|
| `laya/` | laya 决策模型源码副本（与 pip 包 `laya` 同源） | 入库 | [NandhaKishorM/laya](https://github.com/NandhaKishorM/laya) |
| `laya-en/` | 英文 checkpoint | 803 MB | [convaiinnovations/laya](https://huggingface.co/convaiinnovations/laya) |
| `vega-U/` | 多模态引擎 + Qwen3.5-0.8B reader | ~1.7 GB | [hf-mirror/nandakishorm/vega-U](https://hf-mirror.com/nandakishorm/vega-U)、[Qwen/Qwen3.5-0.8B](https://hf-mirror.com/Qwen/Qwen3.5-0.8B) |
| `whisper-small/` | 中文语音转写（音频/视频路径） | 920 MB | [openai/whisper-small](https://hf-mirror.com/openai/whisper-small) |

规划中：`laya-omni`、`laya-multilingual`、`siglip2-base-patch16-256`。

## 1. laya-en 权重

```bash
curl -L -C - -o models/laya-en/model.safetensors \
  https://huggingface.co/convaiinnovations/laya/resolve/main/model.safetensors
```

- 校验：应为 842,609,210 字节；文件头前 8 字节为小端 uint64 长度 21536，后跟含 206 个张量的 JSON 元数据。
- `-C -` 断点续传，中断后重复同一命令。

## 2. vega-U（图片/音频/视频）

```bash
mkdir -p models/vega-U/backbone
for f in config.json vega_config.json engine.safetensors port.safetensors stats.npz; do
  curl -L -C - -o "models/vega-U/$f" "https://hf-mirror.com/nandakishorm/vega-U/resolve/main/$f"
done
for f in config.json generation_config.json model.safetensors.index.json tokenizer.json tokenizer_config.json preprocessor_config.json chat_template.jinja merges.txt vocab.json model.safetensors-00001-of-00001.safetensors; do
  curl -L -C - -o "models/vega-U/backbone/$f" "https://hf-mirror.com/Qwen/Qwen3.5-0.8B/resolve/main/$f"
done
```

## 3. whisper-small（音频/视频转写）

```bash
mkdir -p models/whisper-small
for f in config.json generation_config.json model.safetensors preprocessor_config.json tokenizer.json tokenizer_config.json; do
  curl -L -C - -o "models/whisper-small/$f" "https://hf-mirror.com/openai/whisper-small/resolve/main/$f"
done
```

## 说明

- 国内直连 HuggingFace 易断：`hf-mirror.com` 一般可直连；也可加代理 `-x http://127.0.0.1:7890`。
- 全部 `-C -` 支持断点续传。
- 使用方为 [web/](../web/README.md)（多模态决策）；纯文本路径只需 `laya-en/`。
