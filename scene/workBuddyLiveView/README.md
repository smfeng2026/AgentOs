# WorkBuddy 实况窗

手机（HarmonyOS）实时显示电脑端 CodeBuddy 的任务进度，并在实况窗里做决策、补充依据，决定回传后原会话继续。

| 目录 | 内容 |
|---|---|
| `agent/` | 电脑侧 Bridge：发现 CodeBuddy、整理任务状态、推送手机、接收回传 |
| `workBuddyLiveView/` | 鸿蒙 App（DevEco 工程） |
| `agent-reconciliation-bill-files/` | 联调用财务数据：账单、流水、报销台账、原始凭证（xlsx / docx / pdf） |
| `.codebuddy/skills/` | CodeBuddy 项目技能 `workbuddy-live-decisions` |
| `ux/` | 设计参考 |

链路：`CodeBuddy CLI ──ACP──> Bridge ──WebSocket──> 手机 App`

## 1. 只下载本目录

仓库是 monorepo，用 sparse-checkout 只取 `scene/workBuddyLiveView`：

```sh
git clone --filter=blob:none --sparse --branch feat/workbuddy-floating-window \
  git@github.com:smfeng2026/AgentOs.git
cd AgentOs
git sparse-checkout set scene/workBuddyLiveView
```

HTTPS 把地址换成 `https://github.com/smfeng2026/AgentOs.git`。后续更新直接 `git pull`。

已克隆整仓时不必重下：

```sh
git sparse-checkout init --cone
git sparse-checkout set scene/workBuddyLiveView
```

下文命令均在 `scene/workBuddyLiveView` 目录执行。

## 2. 电脑：启动 Bridge

```sh
pkill -f wb-acp-bridge.py; sleep 1; ./agent/start-agent.sh --lan
```

先 `pkill` 是因为旧进程占着 8787 端口，直接重启会报 `Address already in use`。

| 模式 | 命令 | 监听 | 手机填的地址 |
|---|---|---|---|
| 局域网（热点） | `./agent/start-agent.sh --lan` | `0.0.0.0:8787` | 启动时打印的「局域网」地址 |
| USB | `./agent/start-agent.sh` | `127.0.0.1:8787` | `http://127.0.0.1:8787` |

USB 模式会自动执行 `hdc rport tcp:8787 tcp:8787`。两种模式都支持截图与文件回传。

Bridge 与 CodeBuddy 的启动先后无关，会自动发现。

## 3. 手机：安装并监听

```sh
hdc install -r workBuddyLiveView/entry/build/default/outputs/default/entry-default-signed.hap
```

构建与签名见 [workBuddyLiveView/README.md](workBuddyLiveView/README.md)。

打开 App →「同步 CodeBuddy」→ 填地址 →「开始监听」，显示「已连接电脑」即可。

| 连接方式 | 做法 |
|---|---|
| USB | 数据线连接，Bridge 用默认模式，填 `http://127.0.0.1:8787` |
| 手机热点 | 手机开热点、电脑连上该热点，Bridge 加 `--lan`，填打印的局域网地址（通常 `192.168.x.x`） |

**实况窗形态**由首页「应用内自绘实况窗」开关决定：

- **关闭** → 全局悬浮窗，退到桌面也显示。
- **开启** → 只在 App 的微信场景页内显示。

开始监听只建立连接。电脑发起新任务后先出现进度胶囊，收到结构化问题才展开决策卡。

## 4. 电脑：开启 CodeBuddy 会话

```sh
cd scene/workBuddyLiveView
codebuddy
```

从本目录启动，CodeBuddy 才会载入 `.codebuddy/skills/` 里的项目技能；数据放在子目录，用 `@` 引用。

输入：

```
/workbuddy-live-decisions @agent-reconciliation-bill-files/ 帮我完成 2026 年 9 月月结，核对账单回款和差旅报销，出一份财务汇总。需要我定口径的地方先问我。
```

技能识别出需要财务定口径的地方，用 `AskUserQuestion` 暂停会话，手机随即弹出决策卡。手机提交后，决定汇总成一条文本回传，原会话继续核算。

只验证资料补充（键盘、语音、截图、拍照、相册、文件）时改用：

```
/workbuddy-live-decisions 帮我核对 6 月订单、7 月到账的退款。没有双方约定就列出要补充的依据，等我提供后再续算
```

## 5. 验收基准

选「按退款到账日」「合并为 1 笔」「按城市」「日期、金额」，阈值 ¥1,200：

- ¥2,800 冲减计入 7 月
- 报销 4 座城市、8 笔、合计 ¥8,088，大额 3 笔
- 9 月账单与回款差额 ¥620

改选「留待核对」：两笔来源登记暂缓，报销 7 笔、合计 ¥7,720。

## 排查

| 现象 | 原因与处理 |
|---|---|
| `Address already in use` | 旧 Bridge 未退，先 `pkill -f wb-acp-bridge.py` |
| 手机连接报错 200 | USB 转发丢失，`hdc fport ls` 检查，重跑 `hdc rport tcp:8787 tcp:8787` |
| 热点下连不上 | 确认电脑连的是手机热点、Bridge 用了 `--lan`、地址取启动打印值 |
| 卡片不弹 | 本轮已结束不补弹；等电脑发起新一轮或发出待决策问题 |
| `/workbuddy-live-decisions` 不识别 | 需从 `scene/workBuddyLiveView` 启动，且 `.codebuddy/skills/workbuddy-live-decisions/SKILL.md` 存在 |
| 悬浮窗初始化失败 201 | 安装包缺系统悬浮窗权限，见 App README 的系统签名说明 |

局域网模式下 Bridge 无访问校验，同网设备都能读取进度并提交回传，仅在可信网络使用。

## 参考

- `workBuddyLiveView/docs/实况窗02-实施与联调.md`：决策流程各步与完整验收（本地文档，未入库）
- [App README](workBuddyLiveView/README.md)：构建、签名、事件格式、已知限制
