# demo — 鸿蒙应用原型

四个独立 HarmonyOS 工程，各自用 DevEco Studio 直接打开所在目录运行。

| 工程 | 内容 | 依赖 |
|---|---|---|
| `noteApp/` | 备忘录：列表 + 编辑器 | 无 |
| `messageApp/` | 消息：会话列表 + 详情 + 编辑 | 无 |
| `MNNPocket/` | 端侧大模型对话（MNN + MNN-Pocket-0.3B INT4），见 [README](MNNPocket/README.md)、[SETUP](MNNPocket/SETUP.md) | 权重需下载 |
| `gemma4E2B/` | Gemma Lens：llama.cpp + Gemma 4 E2B，摄像头/音频/图片/视频四能力，见 [DEVELOPMENT](gemma4E2B/docs/DEVELOPMENT.md) | GGUF 权重、llama.cpp 源码由 `scripts/` 获取 |

## 通用运行步骤

1. DevEco Studio `File → Open` 打开具体工程目录（不是 `demo/`）。
2. 等待 Sync 自动安装 `oh_modules`。
3. `Project Structure → Signing Configs` 勾选自动签名；未签名的 HAP 无法安装。
4. 连接 HarmonyOS 真机后 Run。

## 约定

- `node_modules/`、`oh_modules/`、`build/`、`.hvigor/`、`.cxx/`、`local.properties` 不入库。
- 各工程的权重、签名、构建坑写在自己目录的文档里；本文件只做索引。
