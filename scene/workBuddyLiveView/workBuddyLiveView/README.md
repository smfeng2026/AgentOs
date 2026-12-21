# WorkBuddy 实况窗（鸿蒙）

电脑上跑 WorkBuddy 任务，手机以实况窗（状态栏胶囊 + 通知中心卡片）实时展示进度。

```bash
cd workBuddyLiveView/workBuddyLiveView
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home
export PATH="$JAVA_HOME/bin:/Applications/DevEco-Studio.app/Contents/tools/node/bin:/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin:/Applications/DevEco-Studio.app/Contents/tools/ohpm/bin:$PATH"
unset NODE_OPTIONS   # WorkBuddy 注入的 --use-system-ca 会让 DevEco 自带 Node 启动失败

hvigorw assembleHap -p product=default --mode module -p buildMode=debug --no-daemon
hdc install -r entry/build/default/outputs/default/entry-default-signed.hap
```

## 本地签名（仓库不带 signingConfigs）

按仓库约定 `build-profile.json5` 不含 `signingConfigs`，构建产物只有 `entry-default-unsigned.hap`，需用本机调试证书手工签名后再安装：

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

> 适用平台：**电脑** 可以是 macOS / Windows / Linux（agent 只依赖 Python 3 标准库）；**手机** 必须是 HarmonyOS（实况窗是鸿蒙系统能力）。

## 1. 电脑上启动 agent（必须在你自己的终端里运行，不要在 WorkBuddy 里跑）

```bash
# macOS / Linux
cd <项目目录>
./agent/start-agent.sh

# Windows (PowerShell)
python agent\wb-live-agent.py --port 8787
```

脚本会**同时**支持两种连接方式，哪一种能通用哪一种：

- **USB 转发**：如果检测到数据线连接的鸿蒙手机，会自动建立端口转发并打印 `✓ USB 转发已建立：手机 App 填 http://127.0.0.1:8787`。这种方式**不依赖任何 Wi-Fi**，在公司/园区等隔离网络下也能用，是最可靠的方式。
- **局域网**：同时会列出电脑的局域网地址（如 `http://192.168.1.5:8787`）。手机与电脑在同一个**允许设备互访**的 Wi-Fi 下时可用。
- **公网中转**（手机能上网即可，不需要与电脑同一 Wi-Fi）：见下文「公网中转」。

启动后输出示例：

```
✓ USB 转发已建立：手机 App 填 http://127.0.0.1:8787（不需要同一 Wi-Fi）
启动 agent（Ctrl+C 停止）
wb-live-agent 已启动  http://0.0.0.0:8787/status
监控目录：/Users/xxx/.workbuddy/projects
手机与电脑连同一 Wi-Fi，App 填入以下任一地址：
    http://192.168.1.5:8787
  （若手机连不上：确认手机连的是同一个 Wi-Fi；部分热点/访客网络会隔离设备）
```

> agent 会实时读取 WorkBuddy 会话目录（macOS/Linux：`~/.workbuddy/projects`；Windows：`%USERPROFILE%\.workbuddy\projects`），把最近活跃的会话解析成任务状态。目录不同时可用 `--projects <路径>` 指定。

## 公网中转（推荐在隔离网络下使用）

电脑和手机不在同一个可互访的网络时（例如公司访客 Wi-Fi 开启了设备隔离），可以让电脑把状态推送到一台公网服务器，手机从服务器读取。链路：`电脑 agent → 公网中转服务器 ← 手机 App`。

### 配置中转密钥（仓库不带密钥，需自行填写）

1. 复制配置模板：

   ```bash
   cp agent/relay.env.example agent/relay.env
   ```

2. 编辑 `agent/relay.env`，填入服务器地址与密钥（与服务器上 `wb-relay-server.py --token` 一致）：

   ```bash
   RELAY_URL="http://<服务器公网IP>:8787"
   RELAY_TOKEN="<访问密钥>"
   ```

   `agent/relay.env` 已被 `.gitignore` 忽略，不会提交到仓库。也可以不用文件，改为在终端里设置同名环境变量 `RELAY_URL` / `RELAY_TOKEN`（环境变量优先）。

3. 启动（macOS / Linux）：

   ```bash
   ./agent/start-agent.sh --relay
   ```

   手机 App 地址填 `http://<服务器公网IP>:8787/t/<密钥>`，在首页输入框填写一次后会被记住。

Windows (PowerShell)：

```powershell
python agent\wb-live-agent.py --port 8787 --relay http://<服务器公网IP>:8787 --token <访问密钥>
```

### 部署中转服务（自己的服务器）

服务器需要 Python 3（仅标准库），把 `agent/wb-relay-server.py` 拷过去后用 systemd 常驻：

```bash
python3 wb-relay-server.py --token <访问密钥> --port 8787
```

示例 unit 文件 `/etc/systemd/system/wb-relay.service`：

```ini
[Unit]
Description=WorkBuddy LiveView relay server
After=network.target

[Service]
ExecStart=/usr/bin/python3 /opt/wb-relay/wb-relay-server.py --token <访问密钥> --port 8787
Restart=always

[Install]
WantedBy=multi-user.target
```

```bash
systemctl daemon-reload && systemctl enable --now wb-relay
systemctl status wb-relay     # 查看运行状态
journalctl -u wb-relay -f     # 看日志
```

### 开机自启（macOS，可选）

不想每次手动开终端启动 agent，可以把它注册为 LaunchAgent（登录即启动、崩溃自动重启）：

```bash
./agent/install-launch-agent.sh          # 安装并立即启动
./agent/install-launch-agent.sh --uninstall   # 卸载
tail -f /tmp/wb-live-agent.log            # 查看日志
```

安装脚本与 `start-agent.sh` 读取同一份配置（环境变量或 `agent/relay.env`），生成 `~/Library/LaunchAgents/com.workbuddy.liveview-agent.plist`。修改了密钥后需要重新执行一次安装脚本。

接口说明：

| 接口 | 用途 |
| --- | --- |
| `PUT /t/<token>/status` | agent 推送状态（需正确 token，否则 403） |
| `GET /t/<token>/status` | 手机 App 读取最近一次推送的状态 |
| `GET /health` | 存活检查（不需要 token） |

> 数据只保存在服务器内存中，重启即清空；agent 超过 30 秒没有推送，接口返回 `{"phase":"idle"}`。App 收到 idle 时：若实况窗正处于**完成态保留**则不收起（继续显示"已完成"），否则收起实况窗。中转内容仅包含任务标题、当前工具名和进度，不包含文件内容。

## 2. 手机上打开 App

1. 首次启动会弹窗申请通知权限，点“允许”（实况窗依赖通知能力）。
2. 默认已是 **真实数据（电脑）** 模式。仓库不预置地址，**首次使用需在输入框填写一次**：公网中转填 `http://<服务器公网IP>:8787/t/<密钥>`，USB 转发填 `http://127.0.0.1:8787`，局域网填 agent 打印的地址（改一次后 App 会记住）。
3. 点 **开始监听**，然后 **按 Home 键回到桌面**——实况窗胶囊只在没有应用前台时显示在状态栏。

如果卡片上显示"连不上电脑"，按顺序检查：
1. 用的是 USB 转发？→ 确认数据线插着、agent 启动时打印了 `✓ USB 转发已建立`
2. 用的是局域网？→ 确认手机和电脑在同一个 Wi-Fi，且**两边 IP 前缀相同**（电脑看 agent 打印的地址，手机看「设置 > WLAN > 当前网络详情」）。前缀不同说明路由器隔离了设备，请改用 USB 转发或手机热点。

## 3. 在电脑上随便发一个 WorkBuddy 任务

任务运行期间，手机状态栏左上角会出现胶囊（WorkBuddy 图标 + 进度 + "已执行 N 步"），下拉通知中心可看到完整卡片：任务标题 / 当前阶段 / 当前工具 / 步骤进度。**任务结束后实况窗不删除**：卡片与胶囊保留"已完成 · 步骤 N/N · 100%"，让用户知道任务完成了；下一个任务（新 sessionId）到来时自动复用刷新，进度回落重新开始。App 界面与实况窗展示同一份内容（同标题、同文案、同绿色进度条）。

# 推荐用来测试的任务

挑一个 **步骤多、耗时 30 秒以上、不依赖你中途确认** 的任务，实况窗才有足够时间展示多次更新。推荐：

| 任务 | 为什么合适 |
| --- | --- |
| “帮我统计 `~/Downloads` 里各类文件的占用空间，按类型排序输出一张表” | 会连续调用多次 Bash，持续 30~60 秒，无需确认 |
| “读取 `test/` 目录下所有 md 文件，总结成一份报告写到 `test/summary.md`” | 多次 Read + Write，阶段清晰（规划 → 执行 → 完成） |
| “搜索 3 篇关于 HarmonyOS 实况窗的文章并摘要” | WebSearch + WebFetch 交替，步骤数多 |

避免：一句话就能答完的问答（秒结束）、需要你点确认的任务（会卡在“等待确认”，不过这正好可以验证 pending 状态）。

# 状态格式（agent → App）

```json
{
  "sessionId": "e270cd88-6001-4102-921c-2da6ea34b690",
  "title": "参考 test.md 说明执行测试",
  "phase": "working",
  "currentTool": "Bash",
  "detail": "Bash ls -la test/",
  "steps": { "done": 3, "total": 5 },
  "lastEventAt": 1797816779353,
  "idle": false
}
```

| 字段 | 说明 |
| --- | --- |
| phase | `planning` 思考中 / `working` 工具执行中 / `pending` 等待用户确认 / `completed` / `failed`（含用户中断） |
| steps | done = 已返回的工具调用数，total = 已发起的工具调用数。**注意 total 会边执行边增长，所以 done/total 恒接近 100%，不能当完成度用**；App 运行中改用渐近曲线（5%~90%，永不到 100%）并展示"已执行 N 步"，只有终态才显示 100% |
| idle | 该会话超过 3 分钟没有新记录 |

所有会话都空闲时接口返回 `{"phase":"idle"}`；若上一任务是完成态，实况窗保留显示"已完成"，否则收起。

# 文件结构

```
agent/
├── wb-live-agent.py      Mac 侧：tail 会话 JSONL → TaskState → HTTP /status，可 --relay 推送到公网
├── wb-relay-server.py    公网中转服务（部署在服务器上，systemd 常驻）
├── start-agent.sh        一键启动（含 hdc 端口转发；--relay 走公网中转）
├── relay.env.example     公网中转配置模板（复制为 relay.env 填密钥，relay.env 不入库）
├── install-launch-agent.sh                 macOS 开机自启（可选）
└── com.workbuddy.liveview-agent.plist.tmpl  LaunchAgent 模板
workBuddyLiveView/entry/src/main/ets/
├── model/TaskState.ets         统一状态模型与 JSON 解析
├── source/MockStatusSource.ets 模拟数据源（离线验证实况窗）
├── source/StatusClient.ets     真实数据源：轮询 agent /status，内容变化时回调
├── source/BackgroundKeepAlive.ets 后台保活：申请/释放 DATA_TRANSFER 长时任务
├── liveview/WbLiveView.ets     实况窗封装（PROGRESS，启动前清理系统侧残留）
└── pages/Index.ets             首页：通知权限申请、模式切换、任务卡片、事件日志
```

# 已知限制

- **实况窗权益**：当前为调试签名直装。正式上架或换设备前需在 AppGallery Connect 为 PROGRESS 场景申请权益，否则可能报 `1003500005`。
- **前台不显示**：应用在前台时状态栏不显示胶囊、通知中心也无卡片，需退到桌面。
- **静默更新**：只有创建实况窗时提醒一次（`isMute:false`），之后所有进度更新一律静默（`isMute:true`），不会每次刷新都震动/响铃。
- **完成态保留**：终态不调用 `stopLiveView`，改为以 100% + "已完成"更新并常驻（胶囊 `status:1`）；`keepTime:3600` 仅在系统侧结束时生效。新 sessionId 到来时先 `close()` 再重建。
- **content 段数限制**：`primary.content` 的 RichText **固定 3 段**（阶段 / 工具+步数 / 详情）。系统对段数与总长有隐式限制，4 段会报 `401 Parameter error`，且失败后实例可能被系统清理——`updateLiveView` 失败时会自动走 `startWithRetry` 重建兜底。
- **胶囊 status 取值**：只有 `1`（显示）与 `-1`（结束）合法，终态传其他值报 401。
- **分层图标规范**：`background.png` 必须满幅、无圆角、无透明留白（系统自行裁圆角）；`foreground.png` 只放主体并缩放到约 72% 安全区。把含留白的成品图直接塞进两层会产生灰边/透明边框。进度条节点图标（`lv_node_*.png`）需为实心圆，空心圆会让连接线从圆心穿出。
- **后台保活（已实现）**：点击"开始监听"时申请 DATA_TRANSFER 长时任务，App 退到后台后轮询继续运行、实况窗持续更新（真机验证：后台期间推送新状态，状态栏胶囊从 98 变为 25）。需要注意：
  - 必须在前台点击"开始监听"，退到后台后无法补申请；
  - 申请成功后通知栏会出现一条"WorkBuddy 实况窗"常驻通知，这是系统强制要求；用户手动删除该通知会导致长时任务被终止；
  - 点"结束实况窗"或退出页面时会释放长时任务。
  - 实现位置：`source/BackgroundKeepAlive.ets`，需 `ohos.permission.KEEP_BACKGROUND_RUNNING` + `backgroundModes: ["dataTransfer"]`。
- **agent 由 WorkBuddy 启动会被回收**：必须在普通终端里运行。
- **公司/校园网可能隔离设备**：部分 Wi-Fi 开启了"AP 隔离"或"客户端隔离"，手机无法直接访问电脑。此时有三个办法：
  1. **公网中转**（推荐）：`./agent/start-agent.sh --relay`，手机只需能上网。见上文「公网中转」。
  2. **手机开热点**：手机「设置 > 移动网络 > 个人热点」打开，让电脑连这个热点，两者就处在同一个网段（通常是 192.168.43.x），再运行 agent 即可。
  3. **USB 转发**：插上数据线执行 `hdc rport tcp:8787 tcp:8787`，App 地址填 `http://127.0.0.1:8787`。
