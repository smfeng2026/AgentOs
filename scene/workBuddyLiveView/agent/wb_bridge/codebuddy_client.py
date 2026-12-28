"""CodeBuddy 本地 HTTP 服务的只读客户端（只订阅，不发起任务）。

终端里启动的 CodeBuddy CLI 会在本机开一个 HTTP 服务（默认需要 x-codebuddy-request 头），
其中的 /api/v1/acp 支持：
  POST /api/v1/acp/connect  建立 connectionId
  POST /api/v1/acp          发送 JSON-RPC 请求，响应为 SSE
  GET  /api/v1/acp          订阅该服务广播的 session/update 等通知

这里只用订阅能力，不调用 session/load：实测第二连接执行 session/load 后，
该会话的 writerOccupied 会变为 true。
"""
import json
import urllib.error
import urllib.request
from urllib.parse import quote

HDR = {
    "x-codebuddy-request": "1",
    "Content-Type": "application/json",
    "Accept": "application/json, text/event-stream",
}
SSE_IDLE_TIMEOUT = 3600


class AcpError(Exception):
    pass


def open_request(method, url, body=None, headers=None, timeout=30):
    h = dict(HDR)
    h.update(headers or {})
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, headers=h, method=method)
    return urllib.request.urlopen(req, timeout=timeout)


def iter_sse(resp):
    """逐条产出 SSE / NDJSON 响应里的 JSON-RPC 消息。"""
    for raw in resp:
        line = raw.decode("utf-8", "ignore").strip()
        if line.startswith("data:"):
            line = line[5:].strip()
        if not line.startswith("{"):
            continue
        try:
            yield json.loads(line)
        except ValueError:
            continue


def get_json(base, path, timeout=5):
    with open_request("GET", base + path, timeout=timeout) as resp:
        return json.loads(resp.read().decode())


class CodeBuddyClient:
    """面向一个 CodeBuddy 进程本地端点的只读连接。"""

    def __init__(self, base, name="wb-acp-bridge"):
        self.base = base.rstrip("/")
        self.name = name
        self.cid = None
        self._next_id = 0

    def connect(self):
        """建立 connectionId；后续请求都要带 acp-connection-id 头。"""
        with open_request("POST", self.base + "/api/v1/acp/connect", {}, timeout=10) as resp:
            self.cid = json.loads(resp.read().decode()).get("connectionId")
        if not self.cid:
            raise AcpError("acp/connect 未返回 connectionId")
        return self.cid

    def initialize(self):
        self._next_id += 1
        rid = self._next_id
        body = {
            "jsonrpc": "2.0", "id": rid, "method": "initialize",
            "params": {
                "protocolVersion": 1,
                "clientInfo": {"name": self.name, "version": "1.0"},
                "clientCapabilities": {"fs": {"readTextFile": False, "writeTextFile": False},
                                       "terminal": False},
            },
        }
        headers = {"acp-connection-id": self.cid}
        result = None
        with open_request("POST", self.base + "/api/v1/acp", body, headers, 30) as resp:
            for msg in iter_sse(resp):
                if msg.get("id") == rid:
                    if "error" in msg:
                        raise AcpError("initialize 失败: %s" % json.dumps(msg["error"], ensure_ascii=False))
                    result = msg.get("result")
                    break
        if not isinstance(result, dict) or "protocolVersion" not in result:
            raise AcpError("initialize 未返回 result")
        return result

    def request(self, method, params, timeout=30):
        """发送一个 JSON-RPC 请求并返回 result；出错时抛 AcpError。"""
        if not self.cid:
            raise AcpError("尚未 connect")
        self._next_id += 1
        rid = self._next_id
        body = {"jsonrpc": "2.0", "id": rid, "method": method, "params": params}
        headers = {"acp-connection-id": self.cid}
        with open_request("POST", self.base + "/api/v1/acp", body, headers, timeout) as resp:
            for msg in iter_sse(resp):
                if msg.get("id") == rid:
                    if "error" in msg:
                        raise AcpError("%s 失败: %s" % (method, json.dumps(msg["error"], ensure_ascii=False)))
                    return msg.get("result")
        raise AcpError("%s 未返回响应" % method)

    def resolve_interruption(self, session_id, tool_call_id, decision, answers=None):
        """回传对权限请求 / 用户提问的决定。返回服务端结果，如 {resolved: true}。"""
        params = {"sessionId": session_id, "toolCallId": tool_call_id, "decision": decision}
        if answers:
            params["answers"] = answers
        return self.request("_codebuddy.ai/resolveInterruption", params, 15)

    def reply(self, session_id, text):
        """通过 CodeBuddy 的会话回复 API 投递到当前终端会话。"""
        url = self.base + "/api/v1/sessions/" + quote(session_id, safe="") + "/reply"
        with open_request("POST", url, {"text": text}, timeout=90) as response:
            result = json.load(response)
        if not isinstance(result, dict):
            return False
        data = result.get("data", result)
        return isinstance(data, dict) and data.get("delivered") is True

    def events(self):
        """阻塞迭代服务端广播的通知；连接断开时抛异常或正常结束，由调用方重连。"""
        if not self.cid:
            raise AcpError("尚未 connect")
        headers = {"acp-connection-id": self.cid}
        with open_request("GET", self.base + "/api/v1/acp", None, headers, SSE_IDLE_TIMEOUT) as resp:
            for msg in iter_sse(resp):
                if msg.get("method"):
                    yield msg

    def close(self):
        if not self.cid:
            return
        try:
            with open_request("DELETE", self.base + "/api/v1/acp", None,
                              {"acp-connection-id": self.cid}, 5) as resp:
                resp.read()
        except (urllib.error.URLError, OSError, ValueError):
            pass
        self.cid = None
