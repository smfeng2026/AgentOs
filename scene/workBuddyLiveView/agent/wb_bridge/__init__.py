"""wb-acp-bridge：把终端里手动启动的 CodeBuddy CLI 的任务进度，经局域网同步给鸿蒙 App。

模块划分：
  codebuddy_client.py  CodeBuddy 本地端点的只读客户端（connect → initialize → SSE 订阅）
  worker_discovery.py 发现终端里的 CodeBuddy 进程及其当前会话
  task_state.py       状态机：ACP 事件 → 统一任务状态
  event_broker.py     WebSocket 广播
  server.py           HTTP / WebSocket 服务与编排

只展示进度：不发起任务、不回传决策，也不调用会占用 writer 的 session/load。
"""
