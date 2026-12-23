我建议采用 **“Mac 端 ACP Bridge + 鸿蒙端 Companion App + Live View”** 这套架构。它最适合先做 Demo：**不修改 CodeBuddy CLI 源码，让 Mac 端负责监听 ACP 任务事件，鸿蒙 App 负责接收状态并更新实况窗。**

关键点是：不要让鸿蒙手机直接去读取 CodeBuddy 的终端输出，也不要假设 `codebuddy --acp` 会自动开放一个局域网端口。更稳妥的方式是在 Mac 上启动一个轻量桥接进程，由它启动和管理 CodeBuddy ACP 会话。

**MacBook**

**CodeBuddy CLI**

`codebuddy --acp` · ACP 会话与任务执行

**Mac ACP Bridge**

启动 CLI、读写 ACP JSON-RPC、提取任务状态、维护会话

**WebSocket（局域网 / VPN / 云端中转）**

**HarmonyOS 手机**

**鸿蒙 Companion App**

接收事件、维护任务状态、处理用户操作

**Live View / 实况窗**

展示任务阶段、进度、最近事件和决策入口

这套方案还有一个好处：后面即使局域网不通，也可以把 Mac Bridge 和手机之间的传输层换成 VPN 或云端 WebSocket 中转，ACP 事件解析和鸿蒙 UI 不用推倒重做。

## **1. 先确定一个关键技术边界**

CodeBuddy CLI 官方支持通过 `--acp` 启动 ACP 服务端，默认使用 **stdio NDJSON** 传输，也就是通过进程标准输入、标准输出交换 JSON-RPC 消息。官方文档还列出了 `streamable-http` 传输方式。参考：[CodeBuddy ACP 协议文档](https://www.codebuddy.ai/docs/zh/cli/acp?utm_source=chatgpt.com) 和 [CLI 参数参考](https://www.codebuddy.cn/docs/cli/cli-reference?utm_source=chatgpt.com)。

这里有一个容易踩的坑：

**如果你是在 Mac 的终端里手动启动普通 CodeBuddy 交互会话，另开一个&#x20;**`codebuddy --acp`**&#x20;进程，并不会自动获得原来那个会话的实时状态。**

所以我建议 Demo 第一版先让手机端通过 Mac Bridge 创建和启动 ACP 会话。这样任务从启动到结束都在同一条可观测链路里，最容易跑通。后续再研究如何接入已经由桌面端启动的会话。

## **2. Mac Bridge 应该做什么**

它不是简单的转发代理，而是一个很薄的 ACP Host：

1. 启动 `codebuddy --acp` 子进程。
2. 完成 ACP 初始化，创建 Session。
3. 将用户任务发送给 CodeBuddy。
4. 监听 ACP 返回的 Session Update 通知。
5. 把 ACP 原始事件转换成手机端统一的数据格式。
6. 接收手机端操作，再转换成对应的 ACP 请求或响应。

建议第一版用 **Python 或 Node.js** 实现。它们都适合做子进程管理、标准输入输出读写和 WebSocket 服务。

### **事件转换建议**

| ACP 侧事件/信息                   | 手机端展示      |
| ---------------------------- | ---------- |
| `session/update` 中的任务消息      | 最近动态       |
| `tool_call` / 工具状态更新         | 正在执行的操作    |
| `tool_call_update`           | 操作状态变化     |
| `agent_message_chunk`        | Agent 输出摘要 |
| `current_mode_update`        | 当前工作模式     |
| `session/request_permission` | 权限确认入口     |
| 任务结束或失败                      | 完成 / 失败状态  |

这里要注意：ACP 事件不一定包含可信的整体百分比。**不要把工具调用次数直接换算成任务百分比**。第一版用“正在分析 → 正在修改 → 正在验证 → 已完成”这样的阶段状态更可靠；有真实进度数据时再显示百分比。

## **3. 鸿蒙端如何显示实况窗**

我会把手机 App 拆成两个部分：

- \*\*主 App：\*\*负责 WebSocket 连接、接收事件、维护任务状态、处理用户点击和回传选择。
- \*\*Live View：\*\*负责把主 App 已经处理好的任务状态展示出来。

鸿蒙官方 Live View Kit 提供创建、更新、结束实况窗的生命周期接口。参考：[Live View Kit 简介](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/liveview-introduction?ha_source=hms1\&utm_source=chatgpt.com) 和 [liveViewManager API](https://developer.huawei.com/consumer/cn/doc/doccenter-references/api/liveview-liveviewmanager/?utm_source=chatgpt.com)。

特别注意：API 26 的 `LiveViewCardExtensionAbility` 是独立子进程，不允许访问网络，每次运行还有 80ms 限制。因此，**不要把 WebSocket 或 ACP 连接放进实况窗扩展区**，网络和状态处理必须留在主 App。

[image](https://www.google.com/s2/favicons?domain=https://developer.huawei.com\&sz=32)

developer.huawei.com+2



## **4. 手机和 Mac 之间传什么数据**

不要把完整 ACP JSON-RPC 原封不动地传到手机。建议 Bridge 定义一套自己的轻量事件协议。

例如：

**任务状态事件**

```
{
  "type": "task.update",
  "taskId": "task-001",
  "sessionId": "session-001",
  "status": "running",
  "stage": "editing",
  "stageName": "正在修改代码",
  "detail": "正在修改登录页面",
  "updatedAt": 1798000000
}
```

**用户决策事件**

```
{
  "type": "task.choice",
  "taskId": "task-001",
  "requestId": "request-001",
  "title": "是否允许执行这个操作？",
  "options": [
    {
      "id": "allow",
      "label": "允许"
    },
    {
      "id": "deny",
      "label": "拒绝"
    }
  ]
}
```

**手机回传事件**

```
{
  "type": "task.choice.response",
  "taskId": "task-001",
  "requestId": "request-001",
  "selectedOption": "allow"
}
```

Bridge 收到回传后，负责将选择转换成对应的 ACP 操作。

这里有个重要的协议细节：ACP 的 `session/request_permission` 和 Agent 调用 `AskUserQuestion` 并不是一回事。

- 权限请求：需要针对原始 JSON-RPC 请求返回相应的授权结果。
- 用户问答：需要按照对应工具的输入结构返回用户答案。

不能把它们都当成普通的“允许/拒绝”按钮处理，否则可能出现手机选了选项，但 Agent 没有继续执行的情况。

## **5. 实况窗界面建议**

我建议做两种状态，统一使用一个任务卡片。

**CodeBuddy · MacBook**

执行中

# **正在开发鸿蒙 Demo**

项目：Harmony Companion

**当前阶段**

第 3 / 4 阶段

**正在修改代码**

最近动态：正在更新 LiveView 状态管理模块

Mac 连接正常 · 实时同步

**CodeBuddy · 需要你的决定**

等待操作

**是否允许 Agent 执行这项操作？**

Agent 请求执行一项需要确认的操作。

**需要权限确认**

具体操作内容由 Mac Bridge 传入

**拒绝**

**允许**

示意界面：第一版可以点击实况窗进入 App 完成决策，不必先实现卡片内部按钮。

## **6. 局域网连接怎么设计**

结合你之前遇到的手机和 Mac 同 Wi-Fi 却无法互通的问题，我建议从第一天就把传输层设计成可替换的：

| 连接方式            | 适合阶段     | 建议   |
| --------------- | -------- | ---- |
| 局域网 WebSocket   | 第一版 Demo | 首选   |
| Tailscale / VPN | 跨网络使用    | 第二阶段 |
| 云端 WebSocket 中转 | 正式产品     | 后续扩展 |

第一版可以这样做：

- Mac Bridge 在指定端口启动 WebSocket 服务。
- Mac 显示二维码，包含连接地址和一次性配对信息。
- 手机扫码建立连接。
- 双方使用随机配对密钥进行身份校验。
- 断线后自动重连，重新获取任务快照。
- 手机只连接已配对的 Mac，不允许任意局域网设备控制 Agent。

注意不要把 ACP 服务直接暴露到整个局域网。局域网 WebSocket 只是手机与 Bridge 的通信入口，ACP 子进程仍由 Bridge 自己管理。

## **7. 我建议的开发顺序**

1. **第一阶段：Mac ACP 验证**

   写一个最小 Python/Node.js 程序，启动 `codebuddy --acp`，创建会话并监听事件。先在 Mac 终端打印事件。
2. **第二阶段：WebSocket 桥接**

   将 ACP 事件转换成统一 JSON，通过 WebSocket 推给手机。先用浏览器或简单客户端验证。
3. **第三阶段：鸿蒙 App**

   使用 ArkTS 实现连接、任务列表、状态卡片、断线重连和事件处理。
4. **第四阶段：实况窗**

   接入 Live View Kit，实现任务开始、任务更新、任务完成和任务失败的生命周期。
5. **第五阶段：手机反向控制**

   实现权限确认和用户问答，验证手机选择可以正确返回 Mac，并让 Agent 继续执行。

## **8. 最终我推荐的 Demo 技术选型**

| 模块         | 技术                  |
| ---------- | ------------------- |
| Mac Bridge | Python + asyncio    |
| Agent 接入   | CodeBuddy CLI + ACP |
| Mac/手机通信   | WebSocket           |
| 手机端        | HarmonyOS ArkTS     |
| 实况窗        | Live View Kit       |
| 消息格式       | JSON                |
| 任务状态       | 本地状态机 + 事件日志        |

**第一版先不要追求读取 Mac 上所有已经运行的 CodeBuddy 会话。** 先做到手机创建任务 → Mac 执行 → 手机看到实时状态 → 手机处理用户决策 → Mac Agent 继续执行，这条完整闭环跑通后，整个 Demo 的技术风险就会低很多。

## **我想先确认一个影响架构的关键问题**

你希望手机端 Demo 如何接管电脑端任务？

**1. 任务从哪里启动？**

手机 App 发起任务，Mac 上的 CodeBuddy CLI 执行

我在 Mac 终端手动启动 CodeBuddy CLI，手机自动发现并同步任务

两种方式都要支持

**2. 第一版希望支持什么？**

只显示任务进度

进度 + User Choice 决策 + 手机回控

确认需求，继续设计

这两个选择会决定 Mac Bridge 是一个“主动创建任务的 ACP Host”，还是一个“已有桌面任务的接入层”。后者复杂度明显更高，值得提前区分。