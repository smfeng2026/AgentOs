"""WebSocket 广播：把统一事件推送给已连接的手机。

只用标准库实现服务端握手与收发帧，覆盖手机端会用到的情况：
客户端发送的带掩码单帧文本 / ping / close。不支持分片帧。
"""
import base64
import hashlib
import json
import struct
import threading
from urllib.parse import parse_qs

GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
OP_TEXT, OP_CLOSE, OP_PING, OP_PONG = 0x1, 0x8, 0x9, 0xA


def accept_key(key):
    return base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()


def encode_frame(opcode, payload):
    n = len(payload)
    if n < 126:
        head = struct.pack("!BB", 0x80 | opcode, n)
    elif n < 65536:
        head = struct.pack("!BBH", 0x80 | opcode, 126, n)
    else:
        head = struct.pack("!BBQ", 0x80 | opcode, 127, n)
    return head + payload


def read_exact(rfile, n):
    buf = b""
    while len(buf) < n:
        chunk = rfile.read(n - len(buf))
        if not chunk:
            raise ConnectionError("对端已关闭")
        buf += chunk
    return buf


def read_frame(rfile):
    """读一帧，返回 (opcode, payload)。"""
    b1, b2 = read_exact(rfile, 2)
    n = b2 & 0x7F
    if n == 126:
        n = struct.unpack("!H", read_exact(rfile, 2))[0]
    elif n == 127:
        n = struct.unpack("!Q", read_exact(rfile, 8))[0]
    mask = read_exact(rfile, 4) if b2 & 0x80 else b""
    payload = read_exact(rfile, n)
    if mask:
        payload = bytes(c ^ mask[i % 4] for i, c in enumerate(payload))
    return b1 & 0x0F, payload


def handshake(handler):
    """用 HTTP 处理器完成 WebSocket 握手。"""
    if "websocket" not in handler.headers.get("Upgrade", "").lower():
        return False
    key = handler.headers.get("Sec-WebSocket-Key")
    if not key:
        return False
    handler.send_response(101, "Switching Protocols")
    handler.send_header("Upgrade", "websocket")
    handler.send_header("Connection", "Upgrade")
    handler.send_header("Sec-WebSocket-Accept", accept_key(key))
    handler.end_headers()
    handler.close_connection = True
    return True


class Client:
    def __init__(self, handler):
        self.handler = handler
        self.lock = threading.Lock()

    def send_frame(self, opcode, payload=b""):
        with self.lock:
            self.handler.wfile.write(encode_frame(opcode, payload))
            self.handler.wfile.flush()

    def send_text(self, text):
        self.send_frame(OP_TEXT, text.encode())


def serve(handler, on_open, on_close, on_message=None):
    """握手后阻塞读帧直到对端断开。返回是否完成了 WebSocket 握手。

    on_message(client, text)：收到客户端文本帧时的回调，用来接收手机发来的决定。
    """
    if not handshake(handler):
        return False
    client = Client(handler)
    on_open(client)
    try:
        while True:
            opcode, payload = read_frame(handler.rfile)
            if opcode == OP_CLOSE:
                client.send_frame(OP_CLOSE, payload[:125])
                break
            if opcode == OP_PING:
                client.send_frame(OP_PONG, payload)
            elif opcode == OP_TEXT and on_message:
                on_message(client, payload.decode("utf-8", "ignore"))
    except (ConnectionError, OSError, ValueError):
        pass
    finally:
        on_close(client)
    return True


class EventBroker:
    """维护已连接的 WebSocket 客户端，并向所有客户端广播事件。"""

    def __init__(self, token=None):
        self.token = token
        self.clients = set()
        self.lock = threading.Lock()

    def authorize(self, query_string, headers):
        """配置了配对 Token 时，要求 ?token= 或 Authorization: Bearer。"""
        if not self.token:
            return True
        supplied = (parse_qs(query_string or "").get("token") or [""])[0]
        if not supplied:
            auth = headers.get("Authorization") or ""
            supplied = auth[7:].strip() if auth[:7].lower() == "bearer " else ""
        return supplied == self.token

    def add(self, client):
        with self.lock:
            self.clients.add(client)

    def remove(self, client):
        with self.lock:
            self.clients.discard(client)

    def count(self):
        with self.lock:
            return len(self.clients)

    def broadcast(self, event):
        text = json.dumps(event, ensure_ascii=False)
        with self.lock:
            clients = list(self.clients)
        for client in clients:
            try:
                client.send_text(text)
            except (ConnectionError, OSError):
                self.remove(client)
