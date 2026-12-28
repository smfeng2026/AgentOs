"""Bridge 编排与 HTTP / WebSocket 服务。

链路：
  终端里的 CodeBuddy CLI ──(ACP 订阅 + 只读回放)──> Bridge ──(USB 转发 / 局域网)──> 鸿蒙 App

终端里启动的 CodeBuddy 只广播「用户提交了任务」「请求/解除权限确认」这类通知，
工具调用和回复只记录在它的只读回放接口里。所以这里两条通道配合使用：
  订阅  收到通知立即刷新，并把权限变化即时推给手机
  回放  任务执行期间每 1.5 秒、空闲时每 5 秒重算一次完整状态

对手机提供：
  GET /health   存活检查
  GET /ws       WebSocket，推送 task.discovered / task.update / task.ended
  POST /evidence  USB 模式下接收截图并回复当前问答
"""
import argparse
import json
import os
import socket
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse

from .codebuddy_client import CodeBuddyClient
from .evidence import EvidenceError, MAX_REQUEST_BYTES, decode_reply, new_evidence_directory, save_reply
from .event_broker import EventBroker, serve as serve_websocket
from .task_state import (STATUS_THINKING, STATUS_WORKING, TaskState, decision_of_session_info, first_line,
                         question_of, text_of)
from .worker_discovery import (DEFAULT_SESSIONS_DIR, WorkerRegistry, completed_turns, live_session,
                               replay, snapshot)


class Attach:
    """对一个 CodeBuddy 进程的只读 ACP 订阅，断线后自动重连。"""

    def __init__(self, endpoint, on_notification):
        self.endpoint = endpoint
        self.on_notification = on_notification
        self.acp = CodeBuddyClient(endpoint)
        self.stop = threading.Event()
        threading.Thread(target=self._run, daemon=True).start()

    def _run(self):
        while not self.stop.is_set():
            try:
                self.acp.connect()
                self.acp.initialize()
                for msg in self.acp.events():
                    if self.stop.is_set():
                        return
                    self.on_notification(self.endpoint, msg)
            except Exception:
                pass  # 进程退出或连接中断：稍后重连，由发现周期决定是否清理
            self.acp.close()
            if self.stop.is_set():
                return
            time.sleep(2)

    def close(self):
        self.stop.set()
        self.acp.close()

    def resolve(self, session_id, tool_call_id, decision, answers=None):
        """用这条已初始化的连接回传决定。"""
        return self.acp.resolve_interruption(session_id, tool_call_id, decision, answers)

    def reply(self, session_id, text):
        return self.acp.reply(session_id, text)


class Bridge:
    """发现 CodeBuddy 进程，跟踪其中一个活动会话，并把状态变化广播出去。"""

    REFRESH_ACTIVE_SEC = 1.5  # 任务执行期间的回放刷新间隔
    REFRESH_IDLE_SEC = 5.0    # 空闲时的刷新间隔（兜底；任务开始由订阅通知即时触发）

    def __init__(self, registry, broker, poll_sec=3.0, log=None):
        self.registry = registry
        self.broker = broker
        self.poll_sec = poll_sec
        self.log = log or (lambda message: None)
        self.lock = threading.Lock()
        self.state = None          # 当前向手机展示的会话状态
        self.active_endpoint = None
        self.cwds = {}             # endpoint → 工作目录
        self.attaches = {}         # endpoint → Attach
        self.names = {}            # (endpoint, sessionId) → 会话名
        self.permission_sid = None # 正在等待权限确认的会话
        self.permission_decision = None # 该权限请求的完整内容（发给手机展示）
        self.permission_request = None # 该权限请求的原始数据（toolCallId / 问题文本，用于回传决定）
        self.reply_lock = threading.Lock()
        self.evidence_receipts = {}
        self.evidence_in_flight = set()
        self.shrink_since = None   # (会话 id, 首次发现回放变短的时刻)
        self.wake = threading.Event()
        self.stop = threading.Event()

    # ---- 周期任务 ----
    def run(self):
        threading.Thread(target=self._refresh_loop, daemon=True).start()
        self.discover()
        while not self.stop.wait(self.poll_sec):
            self.discover()

    def close(self):
        self.stop.set()
        self.wake.set()
        with self.lock:
            attaches = list(self.attaches.values())
        for attach in attaches:
            attach.close()

    def _refresh_loop(self):
        while not self.stop.is_set():
            self.wake.wait(self._refresh_interval())
            if self.stop.is_set():
                return
            self.wake.clear()
            self.refresh()

    def _refresh_interval(self):
        with self.lock:
            state = self.state
        running = state is not None and state.status in (STATUS_THINKING, STATUS_WORKING)
        return self.REFRESH_ACTIVE_SEC if running else self.REFRESH_IDLE_SEC

    def refresh(self):
        """用只读回放重新计算活动会话的状态。"""
        with self.lock:
            state, endpoint = self.state, self.active_endpoint
            if state is None:
                return
            session_id = state.session_id
            cwd = self.cwds.get(endpoint, "")
            name = self.names.get((endpoint, session_id), "")
        try:
            events = replay(endpoint, session_id)
            done = completed_turns(endpoint, session_id)
        except Exception:
            return  # CodeBuddy 接口暂时无响应：下个周期再试
        with self.lock:
            if self.state is None or self.active_endpoint != endpoint \
                    or self.state.session_id != session_id:
                return  # 刷新期间活动会话已切换
            pending = self.permission_sid == session_id
            fresh = TaskState(session_id, cwd)
            fresh.restore(name, events, done, pending)
            fresh.decision = self.permission_decision if pending else None
            fresh.snapshot_ok = True
            fresh.replay_len = len(events)
            previous_followup = self.state.billing_followup()
            if self._replay_is_behind(fresh, len(events)):
                if self._shrink_is_transient(session_id):
                    return  # 会话可能压缩或回滚，等回放稳定后再接受
            elif fresh.turns_started == self.state.turns_started:
                # 同一轮的回放可能还在写入，尤其是实时回复的增量文本。
                if fresh.last_event_ms < self.state.last_event_ms:
                    if not self.state.recover_billing_reply(fresh):
                        return
                    fresh = self.state
                if previous_followup and not fresh.billing_followup():
                    return  # 保留已经发给手机的同轮问答目标
            self.shrink_since = None
            changed = (self.state.key(), previous_followup) != (
                fresh.key(), fresh.billing_followup())
            self.state = fresh
        if changed:
            self._emit(fresh.to_event("task.update"))

    def _replay_is_behind(self, fresh, event_count):
        """回放是否落后于已知情况：事件变少，或任务数少于实时收到的任务数。调用方需持有 lock。"""
        return event_count < self.state.replay_len or fresh.turns_started < self.state.turns_started

    def _shrink_is_transient(self, session_id):
        """回放持续落后超过 30 秒（会话被压缩或回滚）才接受。调用方需持有 lock。"""
        now = time.time()
        since = self.shrink_since
        if since is None or since[0] != session_id:
            self.shrink_since = (session_id, now)
            return True
        return now - since[1] < 30

    def discover(self):
        """扫描登记表：建立订阅、切换到当前活会话、清理已退出的进程。"""
        alive = {}
        for worker in self.registry.scan():
            alive[worker.endpoint] = worker
        found = {}
        for endpoint, worker in alive.items():
            session_id = live_session(endpoint)
            if session_id:
                found[endpoint] = (worker, session_id)
        events = []
        with self.lock:
            for endpoint in list(self.attaches):
                if endpoint not in alive:  # 只有进程确实退出才算结束；接口暂时无响应时保留订阅
                    self.attaches.pop(endpoint).close()
                    if self.active_endpoint == endpoint:
                        self.state.mark_ended()
                        events.append(self.state.to_event("task.ended"))
                        self.state = None
                        self.active_endpoint = None
            for endpoint, worker in alive.items():
                self.cwds[endpoint] = worker.cwd
                if endpoint not in self.attaches:
                    self.attaches[endpoint] = Attach(endpoint, self._on_notification)
                    self.log("已接入 CodeBuddy pid=%s" % worker.pid)
            if self.state is None:
                # 尚未跟踪任何会话：取最近活跃进程的当前会话
                for endpoint, (_, session_id) in found.items():
                    events.append(self._activate(endpoint, session_id).to_event("task.discovered"))
                    break
            elif self.active_endpoint in found:
                current = found[self.active_endpoint][1]
                if current != self.state.session_id:
                    # 用户在这个 CodeBuddy 进程里切换了会话
                    self.log("会话切换 %s → %s" % (self.state.session_id[:8], current[:8]))
                    events.append(self._activate(self.active_endpoint, current).to_event("task.discovered"))
                elif not self.state.snapshot_ok:
                    events.append(self._activate(self.active_endpoint, current).to_event("task.discovered"))
        for event in events:
            self._emit(event)

    # ---- 事件处理 ----
    def _activate(self, endpoint, session_id):
        """开始跟踪一个会话：用只读快照还原状态。调用方需持有 lock。"""
        state = TaskState(session_id, self.cwds.get(endpoint, ""))
        snap = snapshot(endpoint, session_id)
        self.names[(endpoint, session_id)] = snap["name"]
        state.snapshot_ok = snap["ok"]
        state.replay_len = len(snap["events"])
        state.restore(snap["name"], snap["events"], snap["completed"], self.permission_sid == session_id)
        if self.permission_sid == session_id:
            state.decision = self.permission_decision
        self.state = state
        self.active_endpoint = endpoint
        return state

    def _on_notification(self, endpoint, msg):
        """收到 CodeBuddy 广播的通知：立即更新并触发一次回放刷新。"""
        if msg.get("method") != "session/update":
            return
        params = msg.get("params") or {}
        session_id = params.get("sessionId")
        update = params.get("update")
        if not session_id or not isinstance(update, dict):
            return
        events = []
        with self.lock:
            state = self.state
            tracking = (state is not None and state.session_id == session_id
                        and self.active_endpoint == endpoint)
            if not tracking:
                # 其他会话的通知不展示；只有用户在那里提交了新任务才切换过去
                if update.get("sessionUpdate") != "user_message_chunk":
                    return
                prompt = first_line(text_of(update.get("content")))
                if not prompt or prompt.startswith("/"):
                    return
                state = self._activate(endpoint, session_id)
                events.append(state.to_event("task.discovered"))
            meta = update.get("_meta") or {}
            if meta.get("codebuddy.ai/interruptionRequest"):
                self.permission_sid = session_id
                request = meta["codebuddy.ai/interruptionRequest"]
                self.permission_decision = decision_of_session_info(meta)
                self.permission_request = request
            elif meta.get("codebuddy.ai/permissionResolved") is True:
                self.permission_sid = None
                self.permission_decision = None
                self.permission_request = None
            if state.apply(update):
                events.append(state.to_event("task.update"))
        for event in events:
            self._emit(event)
        self.wake.set()

    def _emit(self, event):
        self.log("%s | %s | %s | %s" % (event["type"], event["status"], event["stage"], event["detail"]))
        self.broker.broadcast(event)

    # ---- 手机回控 ----
    def handle_phone_message(self, text):
        with self.reply_lock:
            return self._handle_phone_message(text)

    def _handle_phone_message(self, text):
        """处理手机发来的决定：只对电脑上当前挂起的权限请求生效。

        手机消息：{"type": "decision.response", "decisionId": "...", "option": "allow"}
        返回给手机：{"type": "decision.result", "decisionId": "...", "ok": true, "message": "..."}
        """
        try:
            msg = json.loads(text)
        except ValueError:
            return {"type": "decision.result", "ok": False, "message": "消息格式不正确"}
        if not isinstance(msg, dict) or msg.get("type") != "decision.response":
            return {"type": "decision.result", "ok": False, "message": "不支持的消息类型"}
        decision_id = str(msg.get("decisionId") or "")
        option = str(msg.get("option") or "")
        with self.lock:
            pending = self.permission_decision
            request = self.permission_request or {}
            session_id = self.permission_sid
            endpoint = self.active_endpoint
            attach = self.attaches.get(endpoint)
        if not pending:
            return {"type": "decision.result", "decisionId": decision_id, "ok": False,
                    "message": "电脑上没有等待处理的请求"}
        if decision_id != pending["decisionId"]:
            # 只处理手机上看到的那一个请求，过期或不匹配的一律拒绝
            return {"type": "decision.result", "decisionId": decision_id, "ok": False,
                    "message": "这个请求已经失效，请看电脑上的最新状态"}
        if option not in [o["id"] for o in pending["options"]]:
            return {"type": "decision.result", "decisionId": decision_id, "ok": False,
                    "message": "选项无效"}
        if not session_id or attach is None:
            return {"type": "decision.result", "decisionId": decision_id, "ok": False,
                    "message": "电脑上的 CodeBuddy 连接已断开"}
        tool_call_id = str(request.get("toolCallId") or "")
        try:
            if pending["type"] == "choice":
                # 问答：回答以「问题文本 → 选项文案」的形式提交
                question = question_of(request)
                label = next(o["label"] for o in pending["options"] if o["id"] == option)
                result = attach.resolve(session_id, tool_call_id, "allow", {question: label})
            else:
                result = attach.resolve(session_id, tool_call_id, option)
        except Exception as err:
            self.log("回传决定失败：%s" % err)
            return {"type": "decision.result", "decisionId": decision_id, "ok": False,
                    "message": "回传失败：%s" % err}
        # 接口正常返回即视为已回传。不能只看 result.resolved：Bridge 的连接不是终端会话的
        # 所有者时，CodeBuddy 会把决定转交给管理该会话的组件处理，但仍返回 resolved:false，
        # 这个 false 表示“不是由本连接直接处理”，并不代表失败。
        result_note = ""
        if isinstance(result, dict) and result.get("queued"):
            result_note = "（已排队）"
        self.log("手机选择 %s → 已回传%s，服务端返回 %s" % (option, result_note, json.dumps(result, ensure_ascii=False)))
        # 请求已处理：立即清掉，避免在 CodeBuddy 发来「权限已解除」通知之前，
        # 回放重算时又把这张旧卡片推给手机
        with self.lock:
            if self.permission_decision is pending:
                self.permission_sid = None
                self.permission_decision = None
                self.permission_request = None
        return {"type": "decision.result", "decisionId": decision_id, "ok": True,
                "message": "已回传，电脑继续执行"}

    def submit_evidence(self, payload):
        key, note, images = decode_reply(payload)
        session_id, decision_id = key
        with self.reply_lock:
            if key in self.evidence_receipts:
                return self.evidence_receipts[key][0]
            if key in self.evidence_in_flight:
                raise EvidenceError("电脑正在处理这条回复，请稍后查看回执")
            with self.lock:
                request, attach = self._check_evidence_target(session_id, decision_id)
            self.evidence_in_flight.add(key)
        directory = None
        try:
            if images:
                directory = new_evidence_directory()
            answer = save_reply(directory.name, note, images) if directory else note
            if request is None:
                with self.lock:
                    self._check_evidence_target(session_id, decision_id)
                if not attach.reply(session_id, answer):
                    raise EvidenceError("CodeBuddy 未确认接收这条回复")
                with self.reply_lock:
                    receipt = self._remember_evidence(key, directory, images)
            else:
                with self.reply_lock:
                    with self.lock:
                        request, attach = self._check_evidence_target(session_id, decision_id)
                    result = attach.resolve(session_id, request["toolCallId"], "allow", {question_of(request): answer})
                    if not isinstance(result, dict) or not (result.get("resolved") is True or result.get("queued") is True):
                        raise EvidenceError("CodeBuddy 未确认接收，请检查电脑上的问答状态")
                    with self.lock:
                        if self.permission_request is request:
                            self.permission_sid = self.permission_decision = self.permission_request = None
                    receipt = self._remember_evidence(key, directory, images)
            self.wake.set()
            return receipt
        except Exception:
            if directory:
                directory.cleanup()
            raise
        finally:
            with self.reply_lock:
                self.evidence_in_flight.discard(key)

    def _remember_evidence(self, key, directory, images):
        receipt = {"ok": True, "message": "电脑已收到回复"}
        self.evidence_receipts[key] = (receipt, directory)
        self.log("已回传手机回复（%d 张截图）" % len(images))
        return receipt

    def _check_evidence_target(self, session_id, decision_id):
        pending = self.permission_decision
        request = self.permission_request or {}
        attach = self.attaches.get(self.active_endpoint)
        if self.state is None or self.state.session_id != session_id or attach is None:
            raise EvidenceError("这个问题已失效，请查看手机上的最新任务")
        if pending is None:
            followup = self.state.billing_followup()
            if followup and followup["decisionId"] == decision_id:
                return None, attach
        inputs = request.get("toolInput") or {}
        questions = inputs.get("questions") or []
        if (self.permission_sid != session_id or not pending
                or pending["decisionId"] != decision_id or pending["type"] != "choice"
                or request.get("toolName") != "AskUserQuestion" or not request.get("toolCallId") or attach is None):
            raise EvidenceError("这个问题已失效，请查看手机上的最新任务")
        if len(questions) != 1 or not question_of(request) or questions[0].get("multiSelect"):
            raise EvidenceError("截图回复只支持一次回答一个问题")
        return request, attach

    # ---- 对外快照 ----
    def snapshot_event(self):
        """手机刚连上（或断线重连）时下发的当前快照。"""
        with self.lock:
            state = self.state
        return (state or TaskState()).to_event("task.update")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    bridge = None
    broker = None
    usb_only = False

    def do_POST(self):
        url = urlparse(self.path)
        if url.path != "/evidence" or not self.usb_only:
            self.close_connection = True
            self._send(404, {"ok": False, "message": "请启动 USB 专用 Bridge"})
            return
        if (not self.broker.authorize(url.query, self.headers) or self.headers.get("X-WB-Evidence") != "1"
                or self.headers.get_content_type() != "application/json"):
            self._send(403, {"ok": False, "message": "截图上传请求未获授权"})
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            size = 0
        if not 0 < size <= MAX_REQUEST_BYTES:
            self.close_connection = True
            self._send(413, {"ok": False, "message": "截图请求为空或过大"})
            return
        try:
            self.connection.settimeout(10)
            payload = json.loads(self.rfile.read(size))
            self._send(200, self.bridge.submit_evidence(payload))
        except EvidenceError as err:
            self._send(422, {"ok": False, "message": str(err)})
        except (ValueError, OSError):
            self.close_connection = True
            self._send(400, {"ok": False, "message": "无法读取或保存截图"})
        except Exception:
            self._send(502, {"ok": False, "message": "CodeBuddy 未确认接收，请检查电脑会话"})

    def do_GET(self):
        url = urlparse(self.path)
        if url.path == "/ws":
            if self.broker.authorize(url.query, self.headers) and serve_websocket(
                    self, self._on_websocket_open, self.broker.remove, self._on_websocket_message):
                return
            self._send(401 if self.broker.token else 400, {"error": "websocket required"})
            return
        if not self.broker.authorize(url.query, self.headers):
            self._send(401, {"error": "unauthorized"})
        elif url.path == "/health":
            self._send(200, {"ok": True})
        else:
            self._send(404, {"error": "not found"})

    def _on_websocket_open(self, client):
        self.broker.add(client)
        client.send_text(json.dumps({**self.bridge.snapshot_event(), "snapshot": True}, ensure_ascii=False))

    def _on_websocket_message(self, client, text):
        """手机发来决定：交给 Bridge 处理，并把处理结果只回给这一台手机。"""
        try:
            result = self.bridge.handle_phone_message(text)
        except Exception as err:  # 处理出错也要回一条结果，否则手机会一直显示“提交中”
            result = {"type": "decision.result", "ok": False, "message": "Bridge 处理出错：%s" % err}
        client.send_text(json.dumps(result, ensure_ascii=False))

    def _send(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):
        pass


def lan_addresses():
    """电脑的局域网 IPv4 地址（192.168 / 10 / 172.16-31 网段在前），启动时打印给用户填写。"""
    addresses = []
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            addresses.append(info[4][0])
    except OSError:
        pass
    try:
        output = subprocess.run(["ifconfig"], capture_output=True, text=True, timeout=3).stdout
        for line in output.splitlines():
            parts = line.split()
            if len(parts) >= 2 and parts[0] == "inet":
                addresses.append(parts[1])
    except (OSError, subprocess.SubprocessError):
        pass  # 系统没有 ifconfig 时只用主机名解析到的地址
    unique = []
    for ip in addresses:
        if ip != "127.0.0.1" and not ip.startswith("169.254.") and ip not in unique:
            unique.append(ip)
    unique.sort(key=lan_first)
    return unique


def lan_first(ip):
    second = int(ip.split(".")[1]) if ip.count(".") == 3 and ip.split(".")[1].isdigit() else -1
    return 0 if ip.startswith(("192.168.", "10.")) or (ip.startswith("172.") and 16 <= second <= 31) else 1


def main(argv=None):
    ap = argparse.ArgumentParser(
        description="把终端里运行的 CodeBuddy CLI 任务进度同步到手机（只读，不发起任务）。")
    ap.add_argument("--port", type=int, default=8787, help="手机连接端口（USB 转发 / 局域网），默认 8787")
    ap.add_argument("--usb-only", action="store_true", help="只监听本机，启用 USB 截图回传")
    ap.add_argument("--sessions-dir", default=DEFAULT_SESSIONS_DIR, help="CodeBuddy 会话登记目录")
    ap.add_argument("--token", default=os.environ.get("WB_BRIDGE_TOKEN"),
                    help="访问口令（可选）。注意：手机 App 目前没有填写口令的入口，开启后将无法连接")
    ap.add_argument("--poll", type=float, default=3.0, help="发现周期（秒）")
    args = ap.parse_args(argv)

    def log(message):
        print(time.strftime("%H:%M:%S"), message, flush=True)

    broker = EventBroker(args.token)
    bridge = Bridge(WorkerRegistry(args.sessions_dir), broker, args.poll, log)
    Handler.bridge = bridge
    Handler.broker = broker
    Handler.usb_only = args.usb_only
    threading.Thread(target=bridge.run, daemon=True).start()

    server = ThreadingHTTPServer(("127.0.0.1" if args.usb_only else "0.0.0.0", args.port), Handler)
    log("Bridge 已启动，手机 App 填写电脑地址：")
    log("  USB 转发  http://127.0.0.1:%d" % args.port)
    for ip in ([] if args.usb_only else lan_addresses()):
        log("  局域网    http://%s:%d" % (ip, args.port))
    if args.token:
        log("已启用访问口令")
    elif args.usb_only:
        log("只监听本机，已启用 USB 截图回传")
    else:
        log("未启用访问校验：同一网络内的设备都能读取进度")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        bridge.close()
        server.server_close()
    return 0
