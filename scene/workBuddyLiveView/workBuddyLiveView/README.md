# WorkBuddy 实况窗（鸿蒙）

在电脑终端里照常使用 CodeBuddy CLI，手机自动同步它正在执行的任务，并以实况窗（状态栏胶囊 + 通知中心卡片）展示进度。任务从电脑发起，手机只展示进度。

```bash
cd workBuddyLiveView/workBuddyLiveView
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home
export PATH="$JAVA_HOME/bin:/Applications/DevEco-Studio.app/Contents/tools/node/bin:/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin:/Applications/DevEco-Studio.app/Contents/tools/ohpm/bin:$PATH"
unset NODE_OPTIONS   # WorkBuddy 注入的 --use-system-ca 会让 DevEco 自带 Node 启动失败

hvigorw assembleHap -p product=default --mode module -p buildMode=debug --no-daemon
hdc install -r entry/build/default/outputs/default/entry-default-signed.hap
```

## 系统签名（构建后自动执行）

构建完成后，`hw_sign/sign.js` 会自动用 OpenHarmony 公开示例签名材料为 HAP 签名，产物仍是 `entry-default-signed.hap`。

- **作用**：让应用以系统应用身份运行。普通签名时系统不显示实况窗的服务按钮，系统签名后可以显示并单独点击（当前代码的决策卡片没有使用服务按钮）。
- **前置条件**：环境变量 `DEVECO_SDK_HOME` 指向 DevEco 的 sdk 目录（签名工具使用 SDK 自带的 `hap-sign-tool.jar`），`JAVA_HOME` 指向 JDK。上面的构建命令已包含。
- **适用范围**：仅限本机调试，不能用于上架发布。已在 HUAWEI SGT-AL10（API 26）上验证，其他机型或系统版本是否接受这种签名未验证。
- **更换签名后先卸载旧版本**：签名变化后直接安装会失败，先执行 `hdc uninstall com.example.workbuddyliveview`，应用内保存的电脑地址会随之清空。
- **配置位置**：证书与别名在 `hw_sign/sign-config.json5`，Profile 在 `hw_sign/profile-template.json`（包名、权限级别 `system_core`）。

DevEco Studio 的自动签名仍会在构建时执行，随后被系统签名的结果覆盖。

### 附：用 IDE 调试证书手动签名

`build-profile.json5` 里的自动签名配置不在仓库中。没有该配置时，构建产物只有 `entry-default-unsigned.hap`，可以用本机调试证书手工签名：

```bash
CERT=~/.ohos/config/default_workBuddyLiveView_u6rhqilM2k2WOsMm-llW1izcO675vR4D2eAoJJsUHeo=
"$JAVA_HOME/bin/java" -jar "$DEVECO_SDK_HOME/default/openharmony/toolchains/lib/hap-sign-tool.jar" \
  sign-app -mode localSign -keyAlias debugKey -keyPwd <密码> -keystorePwd <密码> \
  -appCertFile "$CERT.cer" -profileFile "$CERT.p7b" -profileSigned 1 \
  -keystoreFile "$CERT.p12" -inForm zip -compatibleVersion 22 -signAlg SHA256withECDSA \
  -inFile entry/build/default/outputs/default/entry-default-unsigned.hap \
  -outFile entry/build/default/outputs/default/entry-default-signed.hap
```

密码即 DevEco Studio 自动签名时设置的 keystore 密码（不入库）。忘记密码时可从 IDE 缓存解密找回：hvigor 的 `decipher-util.js` 用 `~/.ohos/config/material/fd/{0,1,2}` 三组件 XOR 常量后 PBKDF2（salt=`material/ac`，10000 轮，sha256）得 rootKey，AES-128-GCM 解 `material/ce` 得工作密钥，再解 `~/Library/Caches/Huawei/DevEcoStudio6.0/caches/content.dat` 中缓存的 build-profile 密文（前 4 字节大端 contentLen，末 16 字节 GCM tag）。

# 使用步骤

> 电脑可以是 macOS / Linux（Bridge 只依赖 Python 3 标准库，USB 转发只在 macOS 下自动建立）；手机必须是 HarmonyOS（实况窗是鸿蒙系统能力）。

## 1. 电脑上启动 Bridge

```bash
cd <项目目录>
./agent/start-agent.sh            # 默认 USB；加 --lan 使用局域网
```

启动后输出示例：

```
✓ USB 转发已建立：手机 App 填 http://127.0.0.1:8787
启动 ACP Bridge（Ctrl+C 停止）
11:05:18 Bridge 已启动，手机 APP 填写电脑地址：
11:05:18   USB 转发  http://127.0.0.1:8787
11:05:18   局域网    http://<电脑IP>:8787
11:05:18 已接入 CodeBuddy pid=68832
11:05:18 task.discovered | started | idle | CodeBuddy 已启动，等待任务
```

- **USB 转发**：检测到数据线连接的鸿蒙手机时自动建立，手机 App 填 `http://127.0.0.1:8787`。不依赖 Wi-Fi，在隔离网络下也能用。
- **局域网**：手机与电脑连同一个允许设备互访的 Wi-Fi，手机 App 填「局域网」一行打印的地址。
- Bridge 会自动发现终端里运行的 CodeBuddy，与 Bridge 的启动先后无关；之后启动或退出的 CodeBuddy 也会自动接入、移除。

### 重启 Bridge

Bridge 在启动时加载代码，修改代码后需要重启才会生效。直接再执行一次 `./agent/start-agent.sh` 会报 `OSError: [Errno 48] Address already in use`，因为旧进程仍占用 8787 端口。重启（或换手机后重新连接）先停掉旧进程再启动：

```bash
pkill -f wb-acp-bridge.py         # 停掉旧 Bridge
sleep 1
./agent/start-agent.sh            # 重新启动
```

一行写法：

```bash
pkill -f wb-acp-bridge.py; sleep 1; ./agent/start-agent.sh
```

## 2. 手机上打开 App

1. 首次启动会弹窗申请通知权限，点“允许”（实况窗依赖通知能力）。
2. 数据来源选 **同步 CodeBuddy**（默认），在输入框填写电脑地址（见上一步），地址会被记住。
3. 点 **开始监听**，界面显示「已连接电脑」后，按 Home 键回到桌面——状态栏胶囊只在没有应用前台时显示。

连不上电脑时按顺序检查：

1. USB：数据线插着，Bridge 启动时打印了 `✓ USB 转发已建立`。
2. 局域网：手机和电脑在同一个 Wi-Fi，且两边 IP 前缀相同。前缀不同说明路由器隔离了设备，改用 USB 转发或手机热点。

## 3. 在终端的 CodeBuddy 里发任务

任务运行期间，手机状态栏出现胶囊，下拉通知中心可看到卡片：任务标题 / 当前阶段 / 当前工具 / 步骤进度。一轮结束后卡片保留「已完成」；提交新任务时自动刷新；CodeBuddy 退出后实况窗收起。

遇到需要授权的操作时，手机显示授权卡片：要执行的操作、风险等级和可选项（允许 / 本次会话都允许 / 拒绝）。在手机上点选，或直接在电脑上批准或拒绝，效果相同。

### 使用 DeepSeek 精简实况窗文案

在 DevEco Studio 打开的 App 工程根目录 `scene/workBuddyLiveView/workBuddyLiveView/` 下，填写 `.env` 中的 `WB_CARD_MODEL_API_KEY`，然后正常编译并安装 HAP。应用内自绘卡片展开时，手机 Demo 直接请求模型，生成一行标题和一行摘要。

网关路径为 `/v1/chat/completions`，DeepSeek v4.1 flash 对应的模型 ID 为 `volcengine/deepseek-v4.1-flash`。进度卡首次展开时总结原始任务，同一轮保留该标题和摘要，执行过程中只更新进度条。配置和生成资源均已加入 Git 忽略规则；含 Key 的 HAP 仅用于本地联调。

用 `hdc shell hilog -T WbCardCopy` 实时观察模型日志，或用 `hdc shell hilog -x -T WbCardCopy` 查看已有日志。`[请求]` 含阶段和模型 ID，`[成功]` 含实际标题与摘要，`[回退]` 含失败原因。Key 为空或请求失败时，卡片显示本地文案。

### 用模拟微信截图回答 CodeBuddy 的问题

在 `scene/workBuddyLiveView` 目录运行 USB Bridge。如果 8787 已被旧 Bridge 使用，先在它的终端按 Ctrl+C 再启动。

```bash
./agent/start-agent.sh
```

1. 手机上选「同步 CodeBuddy」，填 `http://127.0.0.1:8787`，开启「应用内自绘实况窗」并开始监听，再进入「微信场景演示」。自绘卡片只在模拟微信页显示。
2. 在普通终端启动 CodeBuddy，输入「进行月度账单核实」。手机收到新任务后显示卡片，可以先准备草稿。当电脑通过普通回复或 `AskUserQuestion` 要求补充资料后，即可发送。
3. 用键盘、麦克风转写或微信截图准备草稿，再点发送箭头。语音在设备上转为普通话文字，可在发送前编辑。电脑确认接收后手机才显示「已收到」。失败时保留草稿。
4. 在原终端确认回复是否出现。截图会保存为本机 JPEG，原会话收到路径并通过 `ViewImage` 读取。CLI 回复接口只接收文本，因此终端显示的是路径。联调期间保持 Bridge 运行。

截图回传在 USB 和局域网模式下都可用。局域网模式下 Bridge 没有访问校验，同一网络内的设备都可以提交截图并代替你回答电脑上的问题，请只在手机热点这类可信网络里使用。

## 查看手机收到的数据

手机每收到一条电脑推送，都会把原始内容写入系统日志，标记为 `WbMacRx`；连接和断开也记录在内。在电脑上筛选：

```bash
hdc shell hilog -T WbMacRx       # 实时输出
hdc shell hilog -x -T WbMacRx    # 读取已有日志后退出
```

系统日志很密集，应用日志缓冲区默认只有 512 KB，几秒后就会被覆盖。任务结束后再一次性查看时，先调大缓冲区（重启手机后恢复默认）：

```bash
hdc shell hilog -t app -G 4M
```

日志里包含任务标题、命令摘要、回复摘要的片段。不需要时，把 `source/MacConnectionService.ets` 中的 `LOG_RAW_MESSAGES` 改为 `false`。

### 排查权限请求和手机回控

日志分两处：电脑上 Bridge 的终端输出，和手机上的系统日志。

Bridge 终端里需要关注的行：

| 日志内容 | 含义 |
| --- | --- |
| `已接入 CodeBuddy pid=…` | 发现了正在运行的 CodeBuddy。没有这行说明没发现进程 |
| `task.update \| waiting \| permission \| …` | 电脑上出现了权限请求，并已推给手机 |
| `手机选择 … → 已回传…，服务端返回 {…}` | 手机上的选择已交给 CodeBuddy。返回值里的 `resolved: false` 不代表失败，原因见 `docs/问题记录.md` |
| `回传决定失败：…` | 回传时出错，后面是原因；这时需要在电脑上处理 |

手机上点选后 Bridge 没有任何输出，说明消息没有到达 Bridge，通常是 Bridge 没有重启到新版本，或者手机没有连接上。

手机日志只看权限请求和回控相关的部分：

```bash
hdc shell hilog -x -T WbMacRx | grep -E "permission|decision|发送|结果|连接"
hdc shell hilog -T WbMacRx | grep --line-buffered -E "permission|decision|发送|结果|连接"   # 实时
```

| 标记 | 含义 |
| --- | --- |
| `[连接] 已连接` / `[连接] 已断开` | 手机与 Bridge 的连接状态 |
| `[数据] … "stage": "permission"` | 收到权限请求。同一条里有 `"options"` 才说明带了问题和选项 |
| `[发送] decision.response id=… option=…` | 手机已发出选择 |
| `[发送] 失败` / `[发送] 未连接电脑` | 选择没有发出去 |
| `[结果] ok=true …` / `[结果] ok=false …` | 电脑的处理结果，后面是原因 |

一次正常的回控，手机日志里依次出现：

```
[连接] 已连接 …
[数据] … "stage": "permission" … "options": [ … ]
[发送] decision.response id=ir-call_xxx option=deny
[数据] {"type": "decision.result", "decisionId": "ir-call_xxx", "ok": true, …}
[数据] … "stage": "executing" …
```

同时 Bridge 终端输出 `手机选择 deny → 已接受`。

## 推荐用来测试的任务

挑一个 **步骤多、耗时 30 秒以上** 的任务，实况窗才有足够时间展示多次更新。推荐：

| 任务 | 为什么合适 |
| --- | --- |
| “帮我统计 `~/Downloads` 里各类文件的占用空间，按类型排序输出一张表” | 会连续调用多次 Bash，持续 30~60 秒 |
| “读取 `test/` 目录下所有 md 文件，总结成一份报告写到 `test/summary.md`” | 多次 Read + Write，阶段清晰（规划 → 执行 → 完成） |
| “帮我看看当前目录占多少空间，用 du 命令统计一下” | 只执行一条命令，很快结束；用来测试权限确认（见下一节） |

默认权限模式下，执行命令需要在电脑上确认；确认前手机显示授权卡片。

## 验证权限请求同步到手机

修改 Bridge 或 App 后，按下面的步骤确认权限请求的问题和选项能显示在手机上，并且可以在手机上处理。

1. **重启 Bridge**：按上文「重启 Bridge」先停旧进程再启动。Bridge 只在启动时加载代码，改完不重启不会生效。
2. **安装新 App**：执行 `hdc install -r workBuddyLiveView/entry/build/default/outputs/default/entry-default-signed.hap`。
3. **手机开始监听**：打开 App，点「开始监听」，显示「已连接电脑」后回到桌面。
4. **在电脑上触发一次权限请求**：新开一个终端启动 CodeBuddy，发送「帮我看看当前目录占多少空间，用 du 命令统计一下」。电脑弹出确认框后先不要点。
5. **查看手机**：App 首页应出现授权卡片，标题是「需要你的授权」，下方是这条命令的操作摘要和三个选项（允许 / 本次会话都允许 / 拒绝）。
6. **在手机上点「拒绝」**：卡片下方显示「已回传，电脑继续执行」（绿色），卡片随即消失。电脑上的确认框关闭，CodeBuddy 提示操作被拒绝。
7. **再触发一次，这次在手机上点「允许」**：电脑上的确认框关闭，命令开始执行，手机回到进度展示，最后显示「已完成」。

也可以在电脑上直接看 Bridge 推给手机的内容：

```bash
hdc shell hilog -x -T WbMacRx | grep decision
```

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 有输出，且含 `"options"` | Bridge 已推送权限请求 | 手机没显示卡片说明 App 是旧版本，回到第 2 步 |
| 有 `task.update`，但 `stage` 为 `permission` 的那条里没有 `decision` | Bridge 仍是旧版本 | 回到第 1 步 |
| 完全没有输出 | 手机没连上 Bridge | 回到第 3 步 |
| 点选项后显示「这个请求已经失效」 | 手机上的卡片是旧的，电脑上已经不是这个请求 | 看手机上最新的卡片，或在电脑上处理 |
| 点选项后显示「回传失败：…」 | Bridge 调用 CodeBuddy 接口时出错，后面是原因 | 在电脑上处理，并把 Bridge 终端的输出发给开发者 |
| 点选项后一直显示「正在发给电脑…」 | Bridge 是旧版本，不认识手机发来的消息 | 回到第 1 步 |

# 事件格式（Bridge → App）

Bridge 通过 WebSocket（`ws://<电脑地址>/ws`）推送三种事件，字段相同。手机连上后先收到一条当前快照。

```json
{
  "type": "task.update",
  "taskId": "01a2a087-0a89-7692-bd5c-3e72980ed0ba",
  "sessionId": "01a2a087-0a89-7692-bd5c-3e72980ed0ba",
  "project": "workBuddyLiveView",
  "title": "实现登录功能",
  "status": "working",
  "stage": "editing",
  "stageName": "正在修改代码",
  "detail": "Edit Index.ets",
  "currentTool": "Edit",
  "steps": { "done": 3, "total": 5 },
  "tasks": [],
  "decision": null,
  "outcome": null,
  "updatedAt": 1797991232660
}
```

| 字段 | 说明 |
| --- | --- |
| type | `task.discovered` 开始跟踪一个会话；`task.update` 状态变化；`task.ended` 会话退出 |
| status | `started` 已启动、还没有任务；`thinking` 分析中；`working` 执行中；`waiting` 一轮结束或等待权限确认；`ended` 会话结束 |
| stage | 阶段：`analysis`、`thinking`、`reading`、`editing`、`executing`、`responding`、`permission`、`turn_done` 等；`stageName` 是对应文案 |
| steps | done 为已返回的工具调用数，total 为已发起的工具调用数。total 会边执行边增长，不能当完成度用；App 运行中显示「已执行 N 步」 |
| tasks | Agent 建立的任务清单（如果有），每项含 id、content、status |
| decision | 待处理的权限请求；仅在 `stage` 为 `permission` 且 Bridge 拿到请求内容时有值，其余为 null。字段见下方 |
| outcome | 一轮结束的原因：`end_turn`、`cancelled`、`error`；执行中为 null |

`decision` 的结构：

```json
{
  "decisionId": "ir-call_71281ae12cdd4a71",
  "type": "approve_reject",
  "prompt": "CodeBuddy 请求执行以下操作，是否允许？",
  "risk": "高",
  "arguments": "Clean and rebuild the project",
  "options": [
    { "id": "allow", "label": "允许", "description": "" },
    { "id": "allowAll", "label": "本次会话都允许", "description": "" },
    { "id": "deny", "label": "拒绝", "description": "" }
  ]
}
```

| 字段 | 说明 |
| --- | --- |
| type | `approve_reject` 工具授权；`choice` CodeBuddy 向用户提问（AskUserQuestion），此时 prompt 是问题本身，options 是各个回答 |
| risk | 低 / 高。只读类工具（Read、Glob、Grep、联网搜索）为低，其余为高 |
| arguments | 操作摘要。Bash 取命令的说明文字，不发完整命令；其他工具为「工具名 路径或搜索词」；提问类为空 |
| options | 可选项，id 用于回传，label 是显示文案，最多 8 项 |

手机发给 Bridge 的消息（WebSocket 文本帧）：

```json
{ "type": "decision.response", "decisionId": "ir-call_71281ae12cdd4a71", "option": "allow" }
```

`option` 取所选选项的 `id`。Bridge 处理后只向这一台手机回复：

```json
{ "type": "decision.result", "decisionId": "ir-call_71281ae12cdd4a71", "ok": true, "message": "已回传，电脑继续执行" }
```

`ok` 为 false 时，`message` 说明原因（没有等待处理的请求、请求已失效、选项无效、回传失败等）。

# 工作原理

1. **发现**：终端里启动的 CodeBuddy 会把自己登记到 `~/.codebuddy/sessions/<pid>.json`，其中含它的本地 HTTP 端点。Bridge 每 3 秒扫描一次登记表。
2. **即时触发**：对每个端点建立只读 ACP 订阅（`POST /api/v1/acp/connect` → `initialize` → `GET /api/v1/acp`），收到「提交任务」「权限请求 / 解除」通知时立即更新状态。
3. **完整进度**：终端里的 CodeBuddy 不广播工具调用和回复，这些记录在它的只读回放接口 `GET /api/v1/sessions/{id}/replay` 里。Bridge 在任务执行期间每 1.5 秒、空闲时每 5 秒用回放重算一次状态。
4. **一轮是否结束**：回放里没有结束事件，用「已提交的任务数」与「会话摘要 `GET /api/v1/sessions/{id}/history` 里已有最终回复的轮次数」比较来判断。

> 不要对正在使用的会话调用 `session/load`：第二个连接调用后，该会话的 `writerOccupied` 会变为 `true`。

# 文件结构

```
agent/
├── wb-acp-bridge.py      Bridge 入口
├── wb_bridge/            Bridge 实现
│   ├── codebuddy_client.py    CodeBuddy 本地端点的只读客户端（connect / initialize / 订阅）
│   ├── worker_discovery.py   发现终端里的 CodeBuddy 进程及其当前会话
│   ├── task_state.py         状态机：事件 → 统一任务状态
│   ├── event_broker.py       WebSocket 广播
│   └── server.py             HTTP / WebSocket 服务与编排
└── start-agent.sh        一键启动（含 hdc 端口转发）
workBuddyLiveView/entry/src/main/ets/
├── model/TaskState.ets              统一状态模型
├── source/MacConnectionService.ets  与 Bridge 的 WebSocket 连接，断线重连
├── source/TaskStateManager.ets      Bridge 事件 → TaskState
├── source/TaskRepository.ets        状态缓存（去重）
├── source/MockStatusSource.ets      模拟数据源（离线验证实况窗）
├── source/BackgroundKeepAlive.ets   后台保活：申请 / 释放 DATA_TRANSFER 长时任务
├── liveview/WbLiveView.ets          实况窗封装
└── pages/Index.ets                  首页：通知权限申请、模式切换、任务卡片、事件日志
```

# 已知限制

- **实况窗权益**：当前为调试签名直装。正式上架或换设备前需在 AppGallery Connect 为 PROGRESS 场景申请权益，否则可能报 `1003500005`。
- **前台不显示**：应用在前台时状态栏不显示胶囊、通知中心也无卡片，需退到桌面。
- **静默更新**：只有创建实况窗时提醒一次（`isMute:false`），之后所有进度更新一律静默（`isMute:true`），不会每次刷新都震动/响铃。
- **完成态保留**：一轮结束不调用 `stopLiveView`，改为以 100% + “已完成”更新并常驻（胶囊 `status:1`）；`keepTime:3600` 仅在系统侧结束时生效。切换到其他会话时先 `close()` 再重建。
- **content 段数限制**：`primary.content` 的 RichText **固定 3 段**（阶段 / 工具+步数 / 详情）。系统对段数与总长有隐式限制，4 段会报 `401 Parameter error`，且失败后实例可能被系统清理——`updateLiveView` 失败时会自动走 `startWithRetry` 重建兜底。
- **胶囊 status 取值**：只有 `1`（显示）与 `-1`（结束）合法，终态传其他值报 401。
- **分层图标规范**：`background.png` 必须满幅、无圆角、无透明留白（系统自行裁圆角）；`foreground.png` 只放主体并缩放到约 72% 安全区。把含留白的成品图直接塞进两层会产生灰边/透明边框。进度条节点图标（`lv_node_*.png`）需为实心圆，空心圆会让连接线从圆心穿出。
- **权限确认可以在手机上处理**：点授权卡片上的选项，决定会回传到电脑。Bridge 只处理电脑上当前挂起的那个请求，过期或不匹配的选择会被拒绝。Bridge 目前没有访问口令，同一网络内能连上 Bridge 的设备都可以批准电脑上的操作；在不熟悉的网络里使用时，建议用 USB 转发而不是局域网地址。
- **同时运行多个 CodeBuddy**：手机显示最近一次提交任务的那个会话。
- **后台保活**：点击“开始监听”时申请 DATA_TRANSFER 长时任务，App 退到后台后实时连接和实况窗更新依赖它。需要注意：
  - 必须在前台点击“开始监听”，退到后台后无法补申请；
  - 申请成功后通知栏会出现一条“WorkBuddy 实况窗”常驻通知，这是系统强制要求；用户手动删除该通知会导致长时任务被终止；
  - 点“结束实况窗”或退出页面时会释放长时任务；
  - 实现位置：`source/BackgroundKeepAlive.ets`，需 `ohos.permission.KEEP_BACKGROUND_RUNNING` + `backgroundModes: ["dataTransfer"]`。
- **Bridge 要在普通终端里运行**：由 WorkBuddy / CodeBuddy 会话启动的进程会随会话结束被回收。
- **公司/校园网可能隔离设备**：部分 Wi-Fi 开启了“AP 隔离”或“客户端隔离”，手机无法直接访问电脑。此时可以用 USB 转发，或让电脑连接手机热点后使用局域网地址。
