# AgentOs

鸿蒙场景原型与端侧模型工程集合。入库文件约 89 MB；模型权重与构建产物不入库，按各目录 README 单独下载。

## 1. 只下载某个目录（稀疏克隆）

```bash
git clone --depth 1 --filter=blob:none --sparse https://github.com/smfeng2026/AgentOs.git
cd AgentOs
git sparse-checkout set scene/aidesk          # 工作区只落地该目录 + 根目录文件
```

- `--filter=blob:none`：文件内容按需下载；`--depth 1`：不带历史。
- 追加目录：`git sparse-checkout add demo/MNNPocket`；恢复全量：`git sparse-checkout disable`。
- GitHub 连不上时走本地代理（端口按实际调整）：
  `git -c http.proxy=http://127.0.0.1:7890 clone --depth 1 --filter=blob:none --sparse ...`

不需要 git 历史时，也可只解压某个目录（整包约 23 MB）：

```bash
curl -L https://github.com/smfeng2026/AgentOs/archive/refs/heads/main.tar.gz \
  | tar xz --strip-components=1 'AgentOs-main/scene/aidesk/*'
```

权重不在仓库里：各子工程 README 给出下载地址与校验值。

## 2. 权重下载总览

权重一律不入库，clone 后按下表补齐；每项的校验值与下载命令写在其文档里。

| 权重 | 体积 | 存放位置 | 下载入口 |
|---|---|---|---|
| laya-en checkpoint | 803 MB | `models/laya-en/` | [models/README.md](models/README.md) |
| vega-U + Qwen3.5-0.8B reader | ~1.7 GB | `models/vega-U/` | [models/README.md](models/README.md) |
| whisper-small | 920 MB | `models/whisper-small/` | [models/README.md](models/README.md) |
| MNN-Pocket-0.3B INT4（对话 demo） | 164 MB | `demo/MNNPocket/entry/src/main/resources/rawfile/model/` | [demo/MNNPocket/SETUP.md](demo/MNNPocket/SETUP.md) |
| Gemma 4 E2B GGUF + mmproj | 2.65 GB + 531 MB | `demo/gemma4E2B/models/` | [demo/gemma4E2B/docs/DEVELOPMENT.md](demo/gemma4E2B/docs/DEVELOPMENT.md) §3 |
| MNN-Pocket-0.3B QAT INT4 v5-a3（端侧评测 App） | 163 MB | `scene/aidesk/predictIntentApp/entry/src/main/resources/rawfile/model/` | [predictIntentApp/README.md](scene/aidesk/predictIntentApp/README.md)「权重文件」 |
| 训练基座与导出产物 | 按需 | `scene/aidesk/model_store/` | [model_store/README.md](scene/aidesk/model_store/README.md) |

大文件下载统一支持断点续传（`curl -C -` 或 `modelscope download` 重跑）；国内直连 HuggingFace 用 `hf-mirror.com` 或本地代理。

## 3. 目录结构

| 目录 | 职责 | 说明 |
|---|---|---|
| `demo/` | 鸿蒙应用原型 | noteApp、messageApp、MNNPocket（端侧对话）、gemma4E2B —— [demo/README.md](demo/README.md) |
| `scene/aidesk/` | 6H 跨 App 意图推理工程 | 数据生成 → 训练 → 评测 → 端侧部署 —— [scene/aidesk/README.md](scene/aidesk/README.md) |
| `models/` | 决策模型与多模态依赖 | laya 源码副本、laya-en checkpoint、vega-U、whisper-small —— [models/README.md](models/README.md) |
| `web/` | laya 决策模型测试网站 | FastAPI + 单页前端，支持文本/图片/音频/视频 —— [web/README.md](web/README.md) |

## 4. 分工与约定

`scene/aidesk/` 内部按所有权拆分，跨目录只通过 manifest 与 JSONL 交互：

| 目录 | 产权 | 不做什么 |
|---|---|---|
| `6h_cross_app_intent/` | 数据：生成、审批、切分、导出 | 不存权重 |
| `model_finetune/` | 训练：SFT、导出、量化、推理脚本 | 不产权重、不产数据 |
| `model_store/` | 权重：唯一存放点 + artifact manifest | 不跑评测 |
| `model_eval/` | 评测：run、指标、对比报告 | 不改数据、不存权重 |
| `predictIntentApp/` | 端侧：HarmonyOS 推理评测 App | — |
| `docs/` | 设计、选型、部署结论 | 不替代代码 README |

仓库级约定：

1. 模型权重、构建产物、虚拟环境一律不入库；`.gitignore` 按目录各自维护。
2. 各子工程的运行步骤只写在自身 README，本文档不重复。
3. 端侧 App 的签名配置（证书路径、密钥口令）不入库，用 DevEco Studio 自动签名本地生成。
