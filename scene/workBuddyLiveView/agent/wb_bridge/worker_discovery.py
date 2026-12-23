"""发现终端里手动启动的 CodeBuddy CLI。

交互式 CLI 启动后会把自身登记到 ~/.codebuddy/sessions/<pid>.json：
  pid / sessionId / cwd / kind / endpoint(http://127.0.0.1:<port>) / lastHeartbeat
其中 endpoint 就是它自己的本地 HTTP 服务。发现分两步：
  1. 扫描登记表，筛出进程仍存活的条目；
  2. 向其 endpoint 查询 /api/v1/sessions/live，确认服务可达并取得当前活会话。
"""
import json
import os
import time

from .codebuddy_client import get_json

DEFAULT_SESSIONS_DIR = os.path.expanduser("~/.codebuddy/sessions")


class Worker:
    """一个运行中的 CodeBuddy CLI 进程。"""

    __slots__ = ("pid", "session_id", "cwd", "endpoint", "heartbeat_ms", "kind")

    def __init__(self, pid, session_id, cwd, endpoint, heartbeat_ms, kind):
        self.pid = pid
        self.session_id = session_id
        self.cwd = cwd or ""
        self.endpoint = endpoint
        self.heartbeat_ms = heartbeat_ms
        self.kind = kind or ""


def pid_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def project_name(cwd):
    cwd = (cwd or "").rstrip("/")
    return os.path.basename(cwd) if cwd else ""


class WorkerRegistry:
    def __init__(self, sessions_dir=DEFAULT_SESSIONS_DIR):
        self.sessions_dir = sessions_dir

    def scan(self):
        """返回进程仍存活的 CodeBuddy CLI，按最近心跳在前。"""
        try:
            names = os.listdir(self.sessions_dir)
        except OSError:
            return []
        workers = []
        for name in names:
            if not name.endswith(".json"):
                continue
            try:
                with open(os.path.join(self.sessions_dir, name), encoding="utf-8") as f:
                    d = json.load(f)
            except (OSError, ValueError):
                continue
            pid = d.get("pid")
            endpoint = d.get("endpoint") or d.get("url")
            if not isinstance(pid, int) or not endpoint or not pid_alive(pid):
                continue
            workers.append(Worker(pid, d.get("sessionId"), d.get("cwd"), endpoint,
                                  d.get("lastHeartbeat") or d.get("updatedAt") or 0,
                                  d.get("kind")))
        workers.sort(key=lambda w: w.heartbeat_ms, reverse=True)
        return workers


def live_session(base):
    """该进程当前的活会话 id；服务不可达时返回 None。"""
    try:
        data = get_json(base, "/api/v1/sessions/live", timeout=3)
    except Exception:
        return None
    if not isinstance(data, dict):
        return None
    data = data.get("data") if isinstance(data.get("data"), dict) else data
    return data.get("sessionId") or None


def replay(base, session_id):
    """只读回放：返回会话的事件列表（与 ACP 订阅的事件结构相同）。不会占用 writer。"""
    data = get_json(base, "/api/v1/sessions/%s/replay" % session_id, 8).get("data") or {}
    events = data.get("events")
    return events if isinstance(events, list) else []


def completed_turns(base, session_id):
    """会话摘要里已有最终回复的轮次数；取不到返回 None。"""
    try:
        requests = get_json(base, "/api/v1/sessions/%s/history" % session_id, 5).get("data", {}).get("requests")
        return len(requests) if isinstance(requests, list) else None
    except Exception:
        return None


def snapshot(base, session_id):
    """接入时用的只读快照：会话名 + 事件回放 + 已完成轮次数。"""
    out = {"name": "", "events": [], "completed": None, "ok": False}
    try:
        data = get_json(base, "/api/v1/sessions/%s/history" % session_id, 5).get("data") or {}
        out["name"] = data.get("name") or ""
        out["completed"] = len(data["requests"]) if isinstance(data.get("requests"), list) else None
        out["ok"] = True
    except Exception:
        pass
    try:
        out["events"] = replay(base, session_id)
        out["ok"] = True
    except Exception:
        pass
    return out


def now_ms():
    return int(time.time() * 1000)
