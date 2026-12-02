# predictIntentApp — 端侧意图推理评测 App

基于 `model_store/derived/qwen3-0.6b__v4.3__mnn__int8`（Qwen3-0.6B SFT v4.3，MNN INT8）的 HarmonyOS 评测应用。
48 条人工批准测试样本（12 场景 × 4），端侧 MNN CPU 推理，输出意图预测 + 证据关联 + 速率指标。

## 功能与页面

| 页面 | 功能 |
|---|---|
| `pages/Index` | 场景筛选（12 类，点已选类别取消筛选）+ 样本列表（48 条，普通测试集在前）+ 模型预热状态灯 |
| `pages/Detail` | 样本完整输入：6h 窗口 + 30 条事件（时间/App/动作/内容 JSON），「开始推理」 |
| `pages/Inference` | 流式生成 → 指标卡（输入/输出 tokens、Prefill/Decode tok/s、首 token 延迟、总耗时）→ 意图卡片（类别/目的/状态/置信度 + 直接证据/关联兴趣/反向证据事件 chips + 事实与未知项） |
| `pages/FullOutput` | 原始输出 / 结构化结果 两视图，支持复制 |

**模型生命周期**：应用启动（首页）即后台预热——首次复制 615MB 权重到沙箱 + 加载模型，首页显示状态；
推理页复用常驻 Worker，点推理即出首 token，「重新推理」不重复加载；退到后台/退出应用释放模型内存，回前台自动重新预热。
推理在 Worker 线程执行（不阻塞 UI）；输出经 schema guard（JSON 提取/修复），失败自动带提醒重试一次（与评测口径一致）。

## 架构

```
ArkTS pages ── router ──> InferenceWorker (worker 线程)
                              │ import libpredictintent.so (NAPI)
                              ▼
                    napi_bridge.cpp ──> MNN Llm (libMNN.so, INT8 CPU)
                              │ 流式 token / LlmContext 性能计数
                              ▼
                    JsonGuard (提取/修复/重试) ──> 结果页
```

- 权重打包在 rawfile（615MB），首次推理复制到沙箱 `filesDir/model/`（带进度），之后跳过。
- system prompt 与 6h SFT 模板一致（`rawfile/system_prompt.txt`）；non-thinking 模式（NAPI 侧 set_config）。
- 样本来自 `6h_cross_app_intent/data/splits/{test,challenge_test}.jsonl`，由 `scripts/prepare_samples.py` 生成（固定种子 42，每类 4 条，普通测试集排前）。

## 权重文件（`llm.mnn.weight` 不入库）

`entry/src/main/resources/rawfile/model/llm.mnn.weight` **615,127,458 字节（约 615 MB）**，超过 GitHub 单文件 100 MB 限制，未随仓库提供。
clone 后必须先补齐该文件，否则首次预热会失败（`rawfile/model/` 内其余 4 个文件已随仓库提供）。

| 项 | 值 |
|---|---|
| 文件 | `llm.mnn.weight` |
| 大小 | 615,127,458 字节（约 586.6 MiB / 615 MB） |
| SHA256 | `dcc3613ee6b44a1439098e378d10ffa2fe6065ca5888b698be48ce6d3dda4375` |
| 目标路径 | `entry/src/main/resources/rawfile/model/llm.mnn.weight` |

**方式一：从本仓库的 model_store 复制（推荐，同一份文件）**

```bash
cp ../model_store/derived/qwen3-0.6b__v4.3__mnn__int8/llm.mnn.weight \
   entry/src/main/resources/rawfile/model/llm.mnn.weight
```

**方式二：从魔塔下载**

模型仓库 `smfeng/qwen3-0.6b-6h-intent-v4-a-mnn` 的 `int8/llm.mnn.weight` 与上表同一份文件：

```bash
pip install modelscope
modelscope download --model smfeng/qwen3-0.6b-6h-intent-v4-a-mnn int8/llm.mnn.weight \
  --local_dir /tmp/mnn-int8
cp /tmp/mnn-int8/int8/llm.mnn.weight entry/src/main/resources/rawfile/model/llm.mnn.weight
```

**校验**

```bash
shasum -a 256 entry/src/main/resources/rawfile/model/llm.mnn.weight   # 应为 dcc3613ee6b44a1439098e378d10ffa2fe6065ca5888b698be48ce6d3dda4375
```

> `fp16` 基准包（1.1 GB）不参与本 App，仅在 `model_store/derived/qwen3-0.6b__v4.3__mnn__fp16/` 留作精度对照。

## 构建

命令行（已验证 BUILD SUCCESSFUL）：

```bash
T=/Applications/DevEco-Studio.app/Contents/tools
export PATH=$T/node/bin:$PATH
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home   # PackageHap 需要 Java
export PATH=$JAVA_HOME/bin:$PATH
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export HVIGOR_USER_HOME=$PWD/.hvigor_home        # 避免写 ~/.hvigor
export npm_config_cache=$PWD/.npm_cache          # 避免 ~/.npm 权限问题
$T/ohpm/bin/ohpm install --all
$T/node/bin/node $T/hvigor/bin/hvigorw.js --mode module -p product=default assembleHap --no-daemon
```

产物：`entry/build/default/outputs/default/entry-default-unsigned.hap`（~627MB）。

**安装到真机需要签名**：用 DevEco Studio 打开本工程 → File > Project Structure > Signing Configs 勾选自动签名 → Run。命令行产物未签名，不能直接安装。

## MNN 运行时（已预编译）

- 源码快照：`.native_build/MNN`（来自服务器 MNN 3.6.2，gitignore）。
- 交叉编译：DevEco SDK 自带 cmake/ninja + ohos.toolchain.cmake，`OHOS_ARCH=arm64-v8a`、`MNN_BUILD_LLM=ON`、`MNN_SUPPORT_TRANSFORMER_FUSE=ON`、`MNN_ARM82=ON`、`MNN_SEP_BUILD=OFF`（llm 并入 libMNN.so）。
- 运行库在 `entry/libs/arm64-v8a/`：libMNN.so、libc++_shared.so；libpredictintent.so 由 hvigor 从 `entry/src/main/cpp` 编译。
- 重新编译 MNN 后需把新的 libMNN.so 复制回 `entry/libs/arm64-v8a/`。

## 注意

- 仅 arm64 真机（MNN CPU 后端）；模拟器 x86 不支持。
- 首次推理含 615MB 沙箱复制 + 模型加载，耗时计入「准备」阶段，不计入推理指标。
- 指标来自 MNN LlmContext（prefill_us/decode_us/ttfa_us/prompt_len/gen_seq_len），总耗时为 NAPI 侧墙钟。
- 样本含参考 Gold（FullOutput 第三视图），仅供对照，不参与推理输入。