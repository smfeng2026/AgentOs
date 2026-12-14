# web — laya 决策模型测试网站

输入状态文本(或上传图片/音频/视频),提交 `choice / score / noul` 三类决策问题,展示校准概率。

## 环境与依赖

- Python 3.10 ~ 3.13（3.14 无 torch 轮子）。
- 内存 ≥ 2 GB，无 GPU 可运行：文本路径 CPU fp16 推理，峰值约 650 MB，单题 1–2 秒；多模态路径约需 4 GB 内存与 `torchvision`，Apple Silicon 自动用 MPS。

```bash
python3.12 -m venv .venv && source .venv/bin/activate
pip install fastapi uvicorn laya python-multipart torchvision
```

`python-multipart` 必装：`/api/predict` 的表单接口依赖它，缺失时服务启动即失败。国内网络可加 `-i https://pypi.tuna.tsinghua.edu.cn/simple`。

权重单独下载，见 [models/README.md](../models/README.md)：纯文本只需 `laya-en/`；图片/音频/视频另需 `vega-U/`、`whisper-small/`。

## 运行

```bash
cd web
python3 server.py               # http://localhost:8030
python3 server.py --port 8031   # 自定义端口
```

模型来自 [NandhaKishorM/laya](https://github.com/NandhaKishorM/laya):
pip 包 `laya`(代码,`models/laya` 为完整源码副本)+ `convaiinnovations/laya` 英文
checkpoint(`models/laya-en`)。

## 输入模态

| 标签页 | 引擎 | 说明 |
|---|---|---|
| 文本 | laya(ModernBERT) | 状态文本 + 问题,单次前向出全部答案,英文/中文均可 |
| 图片 | vega(Qwen3.5-0.8B) | 截图、照片等;首次上传时自动加载引擎(需 `models/vega-U/`,见根 README) |
| 音频 | whisper-small + vega | 先转写(中文)再决策;需 `models/whisper-small/` |
| 视频 | whisper + vega | 有声轨走转写,无声抽 4 帧走图片路径 |

`GET /api/info` 的 `multimodal` 字段报告 vega 是否可用。

## 文件

| 文件 | 作用 |
|---|---|
| `server.py` | FastAPI 服务:`/api/info`、`/api/predict`(state 或 file + questions) |
| `index.html` | 测试页:四种模态标签页、拖拽上传、6 个中文示例、概率条形图、置信度条、route 标记、原始 JSON |
| `lowmem.py` | 低内存加载(fp16 + safetensors mmap + assign),1.9GB 无 GPU 机器可用 |

## 问题格式

```json
{
  "q1": {"type": "choice", "instructions": "Which department?", "criteria": ["billing", "technical", "other"]},
  "q2": {"type": "score", "instructions": "How urgent?", "criteria": ["not urgent", "soon", "blocking"]},
  "q3": {"type": "noul", "instructions": "Does the user threaten to cancel?"}
}
```

中文同样支持:指令与候选都可以用中文(实测:中文客服邮件 → 「账务」96%)。

返回 `choice` / `score` / `noul` + `probabilities`(校准概率)+ `answer_confidence`;
vega 路径额外返回 `prediction_set`(conformal 集)、`abstain`、`route`(auto/review)与语音转写文本。

> 文本路径在低配机(1.9GB 无 GPU)上 CPU fp16 可跑,单题约 1-2 秒;多模态路径需要
> 约 4GB 内存与 `torchvision`,Apple Silicon 自动用 MPS 加速。

## 常见问题

| 现象 | 解决 |
|---|---|
| `pip install` 装 torch 失败 | Python 版本过新（如 3.14），换 3.10~3.13 建 venv |
| 启动报 `Form data requires "python-multipart"` | `pip install python-multipart` |
| 图片/音频报 `requires torchvision` | `pip install torchvision` |
| git/curl 访问 GitHub、HuggingFace 卡住（`HTTP2 framing layer`） | 走本地代理：`git -c http.proxy=http://127.0.0.1:7890 ...`，curl 加 `-x http://127.0.0.1:7890`；或改用 `hf-mirror.com` |
| 下载中断 | 重复执行同一 `curl -C -` 命令 |
