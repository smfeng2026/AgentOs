#!/usr/bin/env python3
"""
wb-live-agent：把 WorkBuddy 本地会话记录（~/.workbuddy/projects/**/*.jsonl）
解析为统一的 TaskState JSON，通过 HTTP 提供给鸿蒙 App 轮询。

仅依赖 Python 标准库。

用法：
  python3 wb-live-agent.py                 # 监听 0.0.0.0:8787，自动跟踪最近活跃的会话
  python3 wb-live-agent.py --port 8787     # 指定端口
  python3 wb-live-agent.py --relay http://IP:PORT --token XXX   # 同时推送到公网中转服务器
  python3 wb-live-agent.py --once          # 只打印一次当前状态，不启动服务（调试用）

接口：
  GET /status        最新 TaskState（JSON）
  GET /health        存活检查
"""

import argparse
import glob
import json
import os
import socket
import sys
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

def default_projects_dir() -> str:
    """WorkBuddy 会话目录：macOS/Linux 为 ~/.workbuddy/projects，Windows 通常在 %USERPROFILE%\\.workbuddy\\projects"""
    home = os.environ.get("USERPROFILE") or os.path.expanduser("~")
    return os.path.join(home, ".workbuddy", "projects")


PROJECTS_DIR = default_projects_dir()
# 会话超过该秒数没有任何新记录，视为“空闲/已结束”
IDLE_TIMEOUT_SEC = 180
# 认为用户已经离开、任务“等待确认”的工具（会阻塞等待输入）
PENDING_TOOLS = {"AskUserQuestion", "ExitPlanMode"}
# 终态后实况窗保留多久（与 App 端 keepTime 对齐，仅用于日志）
TERMINAL_KEEP_SEC = 5


def now_ms() -> int:
    return int(time.time() * 1000)


# ---------------------------------------------------------------------------
# JSONL 解析
# ---------------------------------------------------------------------------

def record_text(rec: dict) -> str:
    """提取 message / function_call_result 中的纯文本（最多两段）"""
    content = rec.get("content")
    if isinstance(content, list):
        parts = [b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") in ("input_text", "output_text", "text")]
        return "\n".join(p for p in parts if p)
    out = rec.get("output")
    if isinstance(out, dict) and isinstance(out.get("text"), str):
        return out["text"]
    return ""


def first_line(text: str, limit: int = 40) -> str:
    """取首行并截断，用于实况窗的单行描述"""
    text = (text or "").strip()
    if not text:
        return ""
    line = text.splitlines()[0].strip()
    return line if len(line) <= limit else line[: limit - 1] + "…"


def tool_display(rec: dict) -> str:
    """把一次工具调用转成一句可读的进度描述"""
    name = rec.get("name") or ""
    args = rec.get("arguments")
    if isinstance(args, str):
        try:
            args = json.loads(args)
        except Exception:
            args = {}
    if not isinstance(args, dict):
        args = {}
    pd = rec.get("providerData") or {}
    if name in ("Read", "Edit", "Write"):
        return f"{name} {os.path.basename(str(args.get('file_path', '')))}"
    if name == "Bash":
        cmd = pd.get("argumentsDisplayText") or str(args.get("command", ""))
        return f"Bash {first_line(cmd, 36)}"
    if name == "Grep":
        return f"Grep {first_line(str(args.get('pattern', '')), 30)}"
    if name == "Glob":
        return f"Glob {first_line(str(args.get('pattern', '')), 30)}"
    if name == "WebSearch":
        return f"搜索 {first_line(str(args.get('query', '')), 30)}"
    if name == "WebFetch":
        return f"抓取网页 {first_line(str(args.get('url', '')), 40)}"
    if name in PENDING_TOOLS:
        return "等待用户确认"
    return name or "处理中"


def build_decision(rec: dict, session_id: str) -> dict:
    """从 AskUserQuestion / ExitPlanMode 的 arguments 提取决策面板信息（问题/选项/风险）"""
    args = rec.get("arguments")
    if isinstance(args, str):
        try:
            args = json.loads(args)
        except Exception:
            args = {}
    if not isinstance(args, dict):
        args = {}
    name = rec.get("name") or ""
    call_id = rec.get("id") or rec.get("call_id") or str(now_ms())
    decision_id = f"{session_id}:{call_id}"
    if name == "AskUserQuestion":
        questions = args.get("questions") or []
        q = questions[0] if isinstance(questions, list) and questions else {}
        prompt = q.get("question") or "需要你的决定"
        opts = []
        for o in (q.get("options") or []):
            if isinstance(o, dict) and o.get("label"):
                opts.append({"label": o["label"], "description": o.get("description", ""), "action": o["label"]})
        return {"decisionId": decision_id, "type": "choice", "prompt": prompt, "risk": "中", "options": opts}
    if name == "ExitPlanMode":
        plan = args.get("plan") or ""
        prompt = first_line(plan, 80) or "是否批准执行该方案？"
        return {"decisionId": decision_id, "type": "approve_reject", "prompt": prompt, "risk": "中",
                "options": [{"label": "批准并继续", "description": "继续执行方案", "action": "approve"},
                            {"label": "拒绝本次修改", "description": "停止执行", "action": "reject"}]}
    return {"decisionId": decision_id, "type": "approve_reject", "prompt": "需要你的决定", "risk": "中",
            "options": [{"label": "继续", "description": "", "action": "approve"},
                        {"label": "停止", "description": "", "action": "reject"}]}


class SessionState:
    """单个会话文件解析出的状态"""

    def __init__(self, path: str, session_id: str):
        self.path = path
        self.session_id = session_id
        self.title = ""
        self.phase = "planning"
        self.current_tool = ""
        self.detail = "正在阅读需求"
        self.steps_done = 0
        self.steps_total = 0
        self.last_event_at = 0
        self.user_text = ""
        self._pending_calls = 0
        self._inode = None
        self.decision = None
        self.pending_tool = ""
        self._offset = 0
        self._open_fd = None

    # -- 增量读取 ---------------------------------------------------------
    def _open(self):
        if self._open_fd is None:
            self._open_fd = open(self.path, "rb")

    def poll(self) -> bool:
        """读取新增行；文件被截断/轮转时从头重读。返回是否有新事件。"""
        self._open()
        try:
            st = os.fstat(self._open_fd.fileno())
        except OSError:
            return False
        if self._inode is not None and (st.st_ino != self._inode or st.st_size < self._offset):
            # 文件被替换或截断，重置
            self._reset()
            self._open_fd.seek(0)
            self._inode = st.st_ino
            self._offset = 0
        self._inode = st.st_ino
        changed = False
        while True:
            line = self._open_fd.readline()
            if not line:
                break
            self._offset += len(line)
            if not line.endswith(b"\n"):
                # 半行（尚未写完），回退等下次
                self._open_fd.seek(self._offset - len(line))
                self._offset -= len(line)
                break
            try:
                rec = json.loads(line)
            except Exception:
                continue
            if self._apply(rec):
                changed = True
        return changed

    def _reset(self):
        """只重置解析进度，保留路径与 ID"""
        self.title = ""
        self.phase = "planning"
        self.current_tool = ""
        self.detail = "正在阅读需求"
        self.steps_done = 0
        self.steps_total = 0
        self.last_event_at = 0
        self.user_text = ""
        self._pending_calls = 0
        self.decision = None
        self.pending_tool = ""

    # -- 状态机 -----------------------------------------------------------
    def _apply(self, rec: dict) -> bool:
        t = rec.get("type")
        ts = int(rec.get("timestamp") or 0)
        if ts:
            self.last_event_at = max(self.last_event_at, ts)

        if t == "ai-title":
            title = (rec.get("aiTitle") or "").strip()
            if title:
                self.title = title
            return True

        if t == "message" and rec.get("role") == "user":
            text = record_text(rec)
            # 过滤掉注入的系统上下文，只保留用户真正输入的那段
            lines = [l for l in text.splitlines() if l.strip() and not l.strip().startswith("<")]
            self.user_text = first_line("\n".join(lines), 60) or self.user_text
            if not self.title:
                self.title = self.user_text or "WorkBuddy 任务"
            self.phase = "planning"
            self.current_tool = ""
            self.detail = "正在阅读需求并拆解步骤"
            self.steps_total = 0
            self.steps_done = 0
            return True

        if t == "reasoning":
            if self.phase != "pending":
                self.phase = "planning"
                self.current_tool = ""
                self.detail = "正在思考"
            return True

        if t == "function_call":
            self._pending_calls += 1
            self.steps_total += 1
            self.current_tool = rec.get("name") or ""
            if self.current_tool in PENDING_TOOLS:
                self.phase = "pending"
                self.detail = "等待用户确认"
                self.pending_tool = self.current_tool
                self.decision = build_decision(rec, self.session_id)
            else:
                self.phase = "working"
                self.detail = tool_display(rec)
                self.decision = None
            return True

        if t == "function_call_result":
            self._pending_calls = max(0, self._pending_calls - 1)
            self.steps_done += 1
            status = rec.get("status")
            if status and status != "completed":
                self.detail = f"{rec.get('name', '工具')} {status}"
            if self.phase == "pending" and rec.get("name") == self.pending_tool:
                self.phase = "working"
                self.decision = None
                self.pending_tool = ""
                self.detail = "已确认，继续执行"
            return True

        if t == "message" and rec.get("role") == "assistant":
            text = record_text(rec)
            status = rec.get("status")
            # status 实测取值：completed（正常回复）/ incomplete（用户中断）
            if status == "incomplete" or status == "failed":
                self.phase = "failed"
                self.current_tool = ""
                self.detail = "已中断" if "Interrupted" in text else "执行失败"
                return True
            # 收到最终回复且没有未返回的工具调用 → 任务完成
            if self._pending_calls == 0:
                self.phase = "completed"
                self.current_tool = ""
                self.detail = first_line(text, 40) or "任务完成"
            return True

        return False

    # -- 输出 -------------------------------------------------------------
    def is_idle(self) -> bool:
        if self.last_event_at == 0:
            return True
        return now_ms() - self.last_event_at > IDLE_TIMEOUT_SEC * 1000

    def to_json(self) -> dict:
        out = {
            "sessionId": self.session_id,
            "title": self.title or "WorkBuddy 任务",
            "phase": self.phase,
            "currentTool": self.current_tool,
            "detail": self.detail,
            "steps": {"done": self.steps_done, "total": max(self.steps_total, self.steps_done)},
            "lastEventAt": self.last_event_at,
            "idle": self.is_idle(),
        }
        if self.phase == "pending" and self.decision:
            out["decision"] = self.decision
        return out


class Agent:
    """跨所有项目目录，跟踪最近活跃的会话"""

    def __init__(self, projects_dir: str):
        self.projects_dir = projects_dir
        self.sessions: dict = {}

    def _scan(self):
        pattern = os.path.join(self.projects_dir, "*", "*.jsonl")
        for path in glob.glob(pattern):
            sid = os.path.splitext(os.path.basename(path))[0]
            if sid not in self.sessions:
                self.sessions[sid] = SessionState(path, sid)

    def refresh(self):
        self._scan()
        for s in self.sessions.values():
            s.poll()

    def current(self):
        """返回最近活跃且非空闲的会话；若全部空闲，返回最近的一个"""
        active = [s for s in self.sessions.values() if not s.is_idle()]
        if active:
            return max(active, key=lambda s: s.last_event_at)
        cand = [s for s in self.sessions.values() if s.last_event_at > 0]
        return max(cand, key=lambda s: s.last_event_at) if cand else None


# ---------------------------------------------------------------------------
# HTTP
# ---------------------------------------------------------------------------

def make_handler(agent: Agent):
    class Handler(BaseHTTPRequestHandler):
        def _send(self, code: int, body: bytes, ctype: str):
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Access-Control-Allow-Origin", "*")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            agent.refresh()
            if self.path.startswith("/health"):
                self._send(200, b'{"ok":true}', "application/json")
                return
            if self.path.startswith("/status"):
                cur = agent.current()
                if cur is None:
                    self._send(200, json.dumps({"phase": "idle"}, ensure_ascii=False).encode(), "application/json")
                    return
                self._send(200, json.dumps(cur.to_json(), ensure_ascii=False).encode("utf-8"), "application/json")
                return
            self._send(404, b"not found", "text/plain")

        def log_message(self, fmt, *args):
            sys.stderr.write("[http] %s %s\n" % (self.address_string(), fmt % args))

    return Handler


def local_ips() -> list:
    """列出本机所有非回环 IPv4 地址（跨 macOS / Windows / Linux）"""
    ips = []
    try:
        host = socket.gethostname()
        for info in socket.getaddrinfo(host, None, socket.AF_INET):
            ip = info[4][0]
            if not ip.startswith("127.") and ip not in ips:
                ips.append(ip)
    except Exception:
        pass
    if not ips:
        # 兜底：用一个假连接探测默认路由出口
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect(("8.8.8.8", 80))
            ip = s.getsockname()[0]
            s.close()
            if not ip.startswith("127."):
                ips.append(ip)
        except Exception:
            pass
    return ips


def is_private_lan(ip: str) -> bool:
    """判断是否为手机可能与之互通的网段。
    10/8、172.16-31、192.168 是标准私有网段；100.64-127 是运营商级 NAT（CGNAT）段，
    常见于手机热点、云电脑虚拟网络，也视为可用。"""
    try:
        a, b = int(ip.split(".")[0]), int(ip.split(".")[1])
    except Exception:
        return False
    if a == 10 or (a == 172 and 16 <= b <= 31) or (a == 192 and b == 168):
        return True
    if a == 100 and 64 <= b <= 127:
        return True
    return False


def print_local_ips(port: int):
    ips = local_ips()
    if not ips:
        print("⚠ 未检测到局域网 IP。请先把电脑连上 Wi-Fi，再重新启动。")
        return
    lan = [ip for ip in ips if is_private_lan(ip)]
    other = [ip for ip in ips if ip not in lan]
    if lan:
        print("手机与电脑连同一 Wi-Fi，App 填入以下任一地址：")
        for ip in lan:
            print(f"    http://{ip}:{port}")
        print("  （若手机连不上：确认手机连的是同一个 Wi-Fi；部分热点/访客网络会隔离设备）")
    if other:
        print("其他网络接口（通常不是手机所在的网段，一般不要用）：")
        for ip in other:
            print(f"    http://{ip}:{port}")
    if not lan:
        print("⚠ 未发现可用局域网地址，手机很可能无法直连，请检查电脑是否连上 Wi-Fi。")


# ---------------------------------------------------------------------------
# 公网中转推送
# ---------------------------------------------------------------------------

class RelayPusher:
    """把当前状态推送到公网中转服务器（wb-relay-server.py），供手机经公网读取。"""

    def __init__(self, relay_url: str, token: str):
        self.relay_url = relay_url.rstrip("/")
        self.token = token

    def push(self, state: dict) -> bool:
        url = f"{self.relay_url}/t/{self.token}/status"
        data = json.dumps(state, ensure_ascii=False).encode("utf-8")
        req = urllib.request.Request(url, data=data, method="PUT",
                                     headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return 200 <= resp.status < 300
        except (urllib.error.URLError, OSError) as e:
            print(f"⚠ 中转推送失败：{e}")
            return False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=8787)
    ap.add_argument("--bind", default="0.0.0.0")
    ap.add_argument("--once", action="store_true", help="只打印当前状态后退出")
    ap.add_argument("--projects", default=PROJECTS_DIR)
    ap.add_argument("--relay", default="", help="公网中转地址，如 http://<服务器公网IP>:8787")
    ap.add_argument("--token", default="", help="中转服务的访问密钥")
    args = ap.parse_args()

    agent = Agent(args.projects)
    agent.refresh()
    cur = agent.current()
    if args.once:
        print(json.dumps(cur.to_json() if cur else {"phase": "idle"}, ensure_ascii=False, indent=2))
        return

    srv = ThreadingHTTPServer((args.bind, args.port), make_handler(agent))
    print(f"wb-live-agent 已启动  http://{args.bind}:{args.port}/status")
    print(f"监控目录：{args.projects}")
    if not os.path.isdir(args.projects):
        print(f"⚠ 目录不存在，请确认这台电脑上已安装并运行过 WorkBuddy；否则可用 --projects 指定会话目录")
    print_local_ips(args.port)
    if args.relay and args.token:
        start_relay_pusher(agent, args.relay, args.token)
    print("Ctrl+C 停止")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\n已停止")


def start_relay_pusher(agent: "Agent", relay_url: str, token: str, interval: float = 2.0,
                       keepalive: float = 20.0):
    """后台线程：定期把最新状态推送到公网中转服务器。只在状态变化或需要保活时发送。"""
    pusher = RelayPusher(relay_url, token)
    last_json = ""
    last_sent = 0.0

    def loop():
        nonlocal last_json, last_sent
        while True:
            agent.refresh()
            cur = agent.current()
            state = cur.to_json() if cur else {"phase": "idle"}
            if cur is None or cur.is_idle():
                state = {"phase": "idle"}
            encoded = json.dumps(state, ensure_ascii=False, sort_keys=True)
            now = time.time()
            if encoded != last_json or now - last_sent >= keepalive:
                if pusher.push(state):
                    last_json = encoded
                    last_sent = now
            time.sleep(interval)

    import threading
    threading.Thread(target=loop, daemon=True).start()
    print(f"✓ 中转推送已开启：{relay_url}  （手机 App 填 {relay_url}/t/{token}）")


if __name__ == "__main__":
    main()
