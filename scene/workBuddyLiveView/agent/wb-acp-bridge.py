#!/usr/bin/env python3
"""wb-acp-bridge 入口：把终端里手动启动的 CodeBuddy CLI 的任务进度同步到手机。

用法：
  python3 agent/wb-acp-bridge.py [--port 8787] [--token 配对口令] [--poll 3]

先在终端照常运行 codebuddy，再启动本脚本。实现见 wb_bridge/。
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from wb_bridge.server import main  # noqa: E402

if __name__ == "__main__":
    sys.exit(main())
