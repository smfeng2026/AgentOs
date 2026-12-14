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
scripts/fetch_llama_cpp.sh     # third_party/llama.cpp，固定 v1.1.1，不依赖 git
scripts/fetch_models.sh        # 电脑端 models/ 下两个 gguf，sha256 校验，可断点续传
```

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

## 6. 已知限制

- 视频只送抽帧（最多 8 帧，每帧约 70 个视觉 token），不送音轨。
- 语音活动检测是能量阈值，噪声环境下可能提前结束。
- 语音转写多跑一次音频编码，会增加首字延迟；可在设置里关掉。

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
- 文本推理实测：首字 0.8s，**16.4 tok/s**（基线 NEON 约 5 tok/s，dotprod/fp16 提速约 3.3×）。
- 视觉推理实测：摄像头帧送入（264 媒体 token），能描述画面；视觉 prefill 约 17s（CPU 视觉编码器），解码 12 tok/s。
- 思考内容正确分离：模型输出的推理进 `thinking` 字段（暗色、最多 4 行截断），正文是干净答案，不会混入回答。思考开/关都如此。

未做：

- 音频模态在新设备上的实测（与视觉同走 mtmd 路径，未单独录音验证）。
- 视觉 prefill 17s 偏慢，后续可考虑降低视觉 token 预算或 NPU/GPU 加速。
- 本机 git 和 clang 被 Xcode license 拦住，主机侧冒烟测试跑不了。接受 license 后，可以用同一份 `gemma_engine.cpp` 编一个 macOS 版 CLI，用 `tools/mtmd/` 里的测试素材跑四种模态。
