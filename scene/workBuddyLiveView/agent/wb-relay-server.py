#!/usr/bin/env python3
"""
wb-relay-server：部署在公网服务器上的状态中转服务。

电脑端 agent（wb-live-agent.py --relay）把 WorkBuddy 任务状态推送到这里，
手机 App 通过公网轮询 GET /t/<token>/status 读取。

仅依赖 Python 标准库。数据只保存在内存中，重启即清空。

用法：
  python3 wb-relay-server.py --token <密钥> --port 8787

接口：
  PUT /t/<token>/status    agent 推送状态（JSON 体），需携带正确 token
  GET /t/<token>/status    App 读取最近一次推送的状态
  GET /health              存活检查（不需要 token）
"""

import argparse
import json
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_BODY = 256 * 1024  # 单次推送最大 256 KB，防止滥用
STALE_SEC = 30         # 超过该秒数没有推送，视为 agent 已离线


class RelayState:
    def __init__(self):
        self.lock = threading.Lock()
        self.token = ""
        self.body = b'{"phase":"idle"}'
        self.updated_at = 0.0

    def update(self, body: bytes):
        with self.lock:
            self.body = body
            self.updated_at = time.time()

    def snapshot(self) -> bytes:
        with self.lock:
            if time.time() - self.updated_at > STALE_SEC:
                return b'{"phase":"idle"}'
        return self.body


STATE = RelayState()


def make_handler():
    class Handler(BaseHTTPRequestHandler):
        def _send(self, code: int, body: bytes, ctype: str = "application/json"):
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            path = self.path.split("?", 1)[0]
            if path == "/health":
                self._send(200, b'{"ok":true}')
                return
            if path.startswith("/t/") and path.endswith("/status"):
                parts = path.split("/")
                if len(parts) < 4 or parts[2] != STATE.token:
                    self._send(403, b'{"error":"forbidden"}')
                else:
                    self._send(200, STATE.snapshot())
                return
            self._send(404, b'not found', "text/plain")

        def do_PUT(self):
            path = self.path.split("?", 1)[0]
            if not (path.startswith("/t/") and path.endswith("/status")):
                self._send(404, b'not found', "text/plain")
                return
            if path.split("/")[2] != STATE.token:
                self._send(403, b'{"error":"forbidden"}')
                return
            try:
                length = int(self.headers.get("Content-Length", "0") or 0)
            except ValueError:
                length = 0
            if length <= 0 or length > MAX_BODY:
                self._send(400, b'{"error":"bad length"}')
                return
            body = self.rfile.read(length)
            try:
                json.loads(body)
            except ValueError:
                self._send(400, b'{"error":"invalid json"}')
                return
            STATE.update(body)
            self._send(200, b'{"ok":true}')

    return Handler


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--token", required=True)
    ap.add_argument("--port", type=int, default=8787)
    ap.add_argument("--bind", default="0.0.0.0")
    args = ap.parse_args()
    STATE.token = args.token

    try:
        srv = ThreadingHTTPServer((args.bind, args.port), make_handler())
    except OSError as e:
        print(f"启动失败：{e}")
        sys.exit(1)
    print(f"wb-relay-server 已启动  port={args.port}  http://<服务器公网IP>:{args.port}/t/<token>/status")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\n已停止")


if __name__ == "__main__":
    main()
