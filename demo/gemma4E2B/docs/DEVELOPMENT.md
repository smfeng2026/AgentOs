# Gemma 4 E2B 开发说明

## 1. 组成

| 路径 | 内容 |
|---|---|
| `entry/src/main/cpp/` | 原生推理：`gemma_engine.*`（llama.cpp + libmtmd 封装）、`napi_init.cpp`（N-API 绑定）、`ohos_compat.h`（OHOS musl 适配）、`types/libgemma/Index.d.ts` |
| `entry/src/main/ets/model/` | `GemmaEngine` 封装、模型文件路径、界面数据模型 |
| `entry/src/main/ets/services/` | 摄像头、录音、TTS、选择器与抽帧、音视频播放 |
| `entry/src/main/ets/pages/Index.ets` | 界面：实时页 + 文本 / 音频 / 图片 / 视频四个能力页 |
| `scripts/` | 取 llama.cpp、取权重、把权重推到设备 |
| `third_party/llama.cpp/`、`models/` | 由脚本获取，不提交版本库 |

## 2. 构建

环境：DevEco Studio 6.0.2（SDK API 22，NDK clang 15）。

命令行构建用 IDE 自带的 hvigor 和 JBR：

```bash
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home
node /Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js \
  --mode module -p module=entry@default -p product=default -p buildMode=debug \
  assembleHap --no-daemon
```

三个坑：

- `DEVECO_SDK_HOME` 指向 `sdk`，不是 `sdk/default`；否则报 SDK component missing。
- 必须 `--no-daemon`；否则卡在 Starting hvigor daemon。
- `JAVA_HOME` 用 IDE 自带 JBR；否则 PackageHap 报找不到 Java。

产物：`entry/build/default/outputs/default/` 下的 `entry-default-signed.hap`（已在 IDE 里配置自动签名）或 `entry-default-unsigned.hap`（未配置签名）。未签名的包不能安装。

hvigor 的 debug 构建是 `CMAKE_BUILD_TYPE=Debug`（`-O0`）。`entry/src/main/cpp/CMakeLists.txt` 用 `add_compile_options(-O2)` 和 `NDEBUG` 强制优化，推理才跑得动。

## 3. 依赖与权重上设备

```bash
scripts/fetch_llama_cpp.sh            # third_party/llama.cpp，固定 v1.1.1，不依赖 git
SRC=google scripts/fetch_models.sh    # 当前使用：Google 官方 QAT 权重
SRC=ggml-org scripts/fetch_models.sh  # 旧版事后量化，仅作对照
```

权重清单（文本 QAT + 投影器 Q8_0 混合）：

| 文件 | 字节 | sha256 | 来源 |
|---|---|---|---|
| `gemma-4-E2B_q4_0-it.gguf` | 3,349,516,256 | `fa401b55…63a` | `google/gemma-4-E2B-it-qat-q4_0-gguf` |
| `mmproj-gemma-4-E2B-it-Q8_0.gguf` | 557,368,096 | `042cc256…429` | `ggml-org/gemma-4-E2B-it-GGUF` |

文本用 Google 官方 QAT（同 4-bit 精度更高，体积 3.35 GB，解码约慢 14%）。投影器不用官方 BF16：BF16 在 CPU 上走不到 int8 点积，视觉预填充实测 61.1 s，Q8_0 只要 8.7 s。两种投影器都能配 QAT 文本模型（mtmd 只校验 projector 类型与张量形状）。

应用内下载按文件分别取源：文本走 Google 仓库，投影器走 ggml-org 仓库。旧文件（2.84 GB Q4_0 + 986 MB BF16 投影器）在加载新权重时自动删除。

镜像行为：`google/` 仓库在 ModelScope 上返回 302，但跟随重定向后仍支持 Range（206），24 段并行实测约 2.5–3.3 MB/s；`hf-mirror` 同仓库限速明显，只作备用。

权重进设备有三条路：

- **应用内「从镜像下载」**：应用自己从 ModelScope（或 hf-mirror）流式下载到沙箱，支持续传和 sha256 校验。代码在 `services/ModelDownloader.ets`。
- **应用内「从电脑传输」**：电脑端运行 `scripts/serve_models.sh`。脚本用 `hdc rport` 把设备端口转发到本机的 `python3 -m http.server`，应用从 `http://127.0.0.1:18765` 下载。python 的 http.server 不支持 Range，这条路不能续传。
- **`scripts/deploy_models.sh`**：`hdc file send` 直写沙箱。只对 OpenHarmony 设备、模拟器或已 root 的设备有效。商用 HarmonyOS 设备上 hdc 以 shell 身份运行，沙箱目录属于应用 uid，会报 permission denied。

下载需要 `ohos.permission.INTERNET`，已在 `module.json5` 声明。

`ohos_compat.h` 通过 `-include` 注入，不改 llama.cpp 源码。它补两处 OHOS musl 的缺口：`_GNU_SOURCE`（否则 `cpu_set_t` 不可见）和 `pthread_setaffinity_np`（映射到 `sched_setaffinity`）。

## 4. 推理接口

`libgemma.so` 导出 8 个函数，类型见 `Index.d.ts`：

- `load(config, onProgress?) -> Promise<ModelInfo>`
- `generate(request, onToken) -> Promise<TurnStats>`：token 流式回调 `(piece, thinking)`；`TurnStats` 带最终 `answer`、`thinking` 和耗时
- `cancel()`、`reset()`、`unload()`、`getInfo()`、`isLoaded()`、`setSystemPrompt()`

所有推理在 `napi_async_work` 的工作线程串行执行，并发调用返回 `BUSY`。取消分两种：预填充阶段回滚本轮；生成阶段保留已输出部分，`stats.cancelled` 为 true。

## 5. 提示词与上下文

- 系统提示词在会话为空时注入一次。
- 每轮用户内容的顺序：图片或视频帧在前，文本居中，音频在后。
- 视频帧格式：`Video:` 前缀，帧之间每 5 秒插一个 `[XmY.YYs]` 时间戳，帧标记为 video frame。
- 上下文 4096 token。不够时先丢最早的轮次，再压缩本轮生成长度。
- 思考模式按会话固定，中途切换会清空对话。开关在设置里。
- 语音提问先做一遍转写（只送音频），再做一遍回答（画面 + 音频）。
- `format_single` 用「渲染历史+新消息 减去 历史」取新增一轮。渲染前必须清空历史助手的 `reasoning_content`：Gemma 模板按「最后一条 user 位置」决定是否渲染思考，不清空会让差值不是纯追加，把历史媒体标记混进文本轮，报「媒体数量与标记数量不一致」。历史只用于推导新轮提示词，KV 不重编码历史，清空思考无副作用。

## 6. 已知限制

- 视频只送抽帧（最多 8 帧，每帧约 70 个视觉 token），不送音轨。
- 语音活动检测是能量阈值，噪声环境下可能提前结束。
- 语音转写多跑一次音频编码，会增加首字延迟；可在设置里关掉。

### AVPlayer 播放（音频/视频回放）

- **不能在设置 `fdSrc` 后同步紧跟 `prepare()`**：`fdSrc` 置位后状态是异步才变 `initialized`，同步 `prepare()` 会因状态仍是 `idle` 报「Prepare operation only supports initialized」，播放器卡在 `initialized`，点播放报「Play only supports prepared/paused/completed」。
- 正确做法（`services/MediaPlayer.ets`）：在 `stateChange` 回调里，状态到 `initialized` 时才 `prepare()`；到 `prepared` 才置就绪。`load()`/`play()` 用就绪 Promise 等待（带 10s 超时兜底）。
- `surfaceId`（视频渲染窗口）也必须在 `initialized` 状态设置，不能提前到 `idle`。
- **视频比例**：默认 `VIDEO_SCALE_TYPE_FIT`(0) 名字带 FIT 但实际是**拉伸**（不保持比例）。要不变形用 `VIDEO_SCALE_TYPE_SCALED_ASPECT`(2)：按比例缩放、短边居中留黑边。在 `prepared` 状态对视频设置。固定 16:9 播放区 + 黑边，不改原视频比例。
- **音频名称/时长**：导入的文件名由 `MediaService.pickAudio` 返回（`PickedAudio.name`）；真实时长靠 `onDuration` 回调（prepare 后上报），不靠传入的 0。面板显示 `名称 · 时长`。
- **播放兜底**：`toggleAudio` 播放前若 `!isPrepared()` 或加载路径不符，先 `loadAudioPlayer()` 重载再播，避免导入后点播放没反应。

## 6.1 界面与全屏

- 图标用系统 `SymbolGlyph`（`components/AppIcon.ets` 集中做名字到 `sys.symbol` 的映射），不再手绘 SVG 路径。
- 视觉：近黑背景 `#06080C`，玻璃拟态面板（半透明 + `backdropBlur`），靛蓝→紫渐变主色（`#5B7CFF`→`#8B5CF6`）。
- 全屏沉浸：`EntryAbility.setupImmersive` 里 `setWindowLayoutFullScreen(true)` + `setSpecificSystemBarEnabled('status'/'navigation', false)` 隐藏状态栏和底部导航条，画面铺满整屏。
  - 踩坑：只靠组件级 `expandSafeArea` / `ignoreLayoutSafeArea` 无法把页面根节点顶到状态栏下面（底部能展开、顶部不行，两台设备都复现）。隐藏系统栏后安全区高度归零，页面自然占满全屏，`topInsetPx`/`bottomInsetPx` 也随之归零。
  - 窗口调用必须放在 `loadContent` 回调里，过早调用报 1300002（窗口状态异常）。
- 安全区高度（px）由 `EntryAbility` 写进 `AppStorage`，页面 `px2vp` 换算后给内容留白。

## 7. 验证状态

已做：

- HAP 构建通过。
- 两个权重 sha256 与发布页一致。
- `libgemma.so` 是 arm64 ELF，依赖 `libace_napi.z.so`、`libc++_shared.so`、`libc.so`。
- 真机（Mate 60 Pro，HarmonyOS 7.0.0.111）上：应用能安装、启动；界面布局正确（实时页、缺模型页、下载按钮）；系统 TTS 引擎创建成功；摄像头权限已授予。
- 应用内下载联调了三轮，修掉三个问题：缺 `INTERNET` 权限（错误 201）；`readTimeout` 60 秒管的是整个响应体，下载在 38 MB 处断流（错误 2300018）；响应头校验把 302 重定向当成了错误页。
- 应用内下载在真机上跑通：两个权重落盘，大小正确（2,841,481,184 和 557,368,096 字节）。下载器校验 sha256 通过后才改名，所以落盘的文件可信。速度约 3 MB/s。
- 换设备 SGT-AL10（HarmonyOS 7.1.0.18）：重装成功，重设计 UI + 全屏沉浸生效，摄像头预览铺满 `[0,0][1320,2848]`，无崩溃。
- 推理编译已开 ARM `armv8.2-a+dotprod+fp16`（之前只编基线 NEON）。
- 新设备权重下载完成并自动加载（`gemma4 E2B Q4_0 · 视觉/音频`）。
- 文本推理实测：首字 0.8s；ggml-org Q4_0（2.84 GB）15.1–15.5 tok/s，Google QAT（3.35 GB）12.9–13.4 tok/s，dotprod/fp16 相对基线 NEON 约 3.3×。
- 视觉推理实测：摄像头帧送入（140 预算 → 120 媒体 token），能描述画面。视觉预填充：Q8_0 投影器 6–8.7 s，官方 BF16 投影器 61.1 s。
- 思考内容正确分离：模型输出的推理进 `thinking` 字段（暗色、最多 4 行截断），正文是干净答案，不会混入回答。思考开/关都如此。

未做：

- 音频模态在新设备上的实测（与视觉同走 mtmd 路径，未单独录音验证）。
- 视觉 prefill 仍可再降（当前 140 token 约 6s），可选 NPU/GPU 加速。
- 本机 git 和 clang 被 Xcode license 拦住，主机侧冒烟测试跑不了。接受 license 后，可以用同一份 `gemma_engine.cpp` 编一个 macOS 版 CLI，用 `tools/mtmd/` 里的测试素材跑四种模态。

## 8. 性能调参结论（SGT-AL10，2026-12-14）

常量在 `entry/src/main/ets/pages/Index.ets`，当前取值 **`N_THREADS = 6`、`IMAGE_MAX_TOKENS = 140`**。

线程数（同一热状态交错 A/B，长问题、干净上下文，各 2 次）：

| N_THREADS | 解码 tok/s |
|---|---|
| 4 | 14.7 / 13.7 |
| 6 | 15.8 / 15.3 |
| 8 | 14.3 / 13.8（更早一组） |

6 线程比 4 线程快约 10%；8 线程反而下降（14 核设备上过订阅）。设备是 2×2.75 GHz + 6×2.27 GHz，取 6 与物理大核规模对齐。

视觉 token 预算（6 线程，同一场景，摄像头帧）：

| IMAGE_MAX_TOKENS | 实际媒体 token | prefill | 质量 |
|---|---|---|---|
| 280 | 264 | 15.5 s（热态 22 s） | 细节最全（认出微波炉、地面开口、瓷砖地板） |
| 140 | 120 | 6.0 s | 可用（认出黑色屏幕、瓷砖墙、厨房/客厅角落） |
| 70 | 66 | 4.5 s | 明显失真（把画面认成浴室/淋浴间） |

140 是折中点：prefill 从约 18 s 降到约 6 s（2.5×+），质量仍可接受。70 太粗。

**热降频必须注意**：连续跑十几分钟后 `scaling_max_freq` 被系统压到 650 MHz（硬件上限 2.75 GHz），同样配置的解码速度会从 15.5 掉到 9 tok/s。做性能对比必须在同等热状态下交错测量，否则结论会反过来。

## 9. Vulkan GPU 后端（已接好，但本机不划算）

完整对比与原因分析见 [`gpu-vs-cpu.md`](gpu-vs-cpu.md)。

设备支持 Vulkan 1.3（Maleoon 935，探测过：1 个物理设备，api 1.3.309，堆 15 GB + 0.8 GB）。后端已接好并跑通，但**实测比 CPU 慢很多**，所以默认关闭。

同热状态（SoC 60 °C，上限 1.53 GHz）对照：

| 后端 | 预填充 | 首字 | 解码 |
|---|---|---|---|
| GPU（Vulkan，全层上卡） | 50.9 s | 53.7 s | 3.1 tok/s |
| CPU（6 线程） | 0.2 s | 0.8 s | 15.1 tok/s |

解码慢 5×，预填充慢 250×。小 batch 的逐算子派发开销把收益吃光了，这不是热降频能解释的差距。

### 怎么打开

```bash
brew install shaderc                 # 提供 glslc
scripts/fetch_vulkan_headers.sh      # Vulkan-Hpp + SPIRV-Headers 到 third_party/vulkan
# entry/build-profile.json5 里把 externalNativeOptions.arguments 改成 -DGEMMA_VULKAN=ON
# entry/src/main/ets/pages/Index.ets 里 USE_GPU = true
```

构建期会为 1740 个 shader 跑 glslc，首编约 3.5 分钟；`libgemma.so` 41 MB → 52 MB，HAP 12 MB → 56 MB。

### 实现要点（踩过的坑）

- `find_package(Vulkan COMPONENTS glslc REQUIRED)` 会自动找到 NDK sysroot 的 `libvulkan.so`（报 1.4.309）和 Homebrew 的 glslc。
- `find_package(SPIRV-Headers CONFIG REQUIRED)` 需要自备配置包；`scripts/fetch_vulkan_headers.sh` 生成一个最小 `SPIRV-HeadersConfig.cmake`。
- 交叉编译时 OHOS 工具链把 `CMAKE_FIND_ROOT_PATH_MODE_PACKAGE` 设成 `ONLY`，宿主机上的 SPIRV-Headers 找不到，必须在项目里改成 `BOTH`。
- 构建期要跑宿主机工具 `vulkan-shaders-gen`：`GGML_VULKAN_SHADERS_GEN_TOOLCHAIN` 指向生成的 host toolchain，且 **`CMAKE_MAKE_PROGRAM` 必须写成 `CACHE`**，否则子工程报 `Make command was: -v`。
- NDK 的 vulkan 头没有 `vulkan.hpp` 和 `vk_video/`，两份都要从 Vulkan-Headers 取，且版本要与 NDK 的 `vulkan_core.h` 对齐（1.4.363）。

### 运行时开关

`LoadConfig.useGpu` 决定 `n_gpu_layers`（-1 全上卡）和 mtmd 的 `use_gpu`；加载失败会自动回退 CPU，界面模型行显示 `GPU` 或 `CPU`。同一份 HAP 可以随时切换，不用重编。
