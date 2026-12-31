"""状态机：把一个 CodeBuddy 会话的事件归一成统一任务状态。

状态（status）：
  started  CodeBuddy 已启动，还没有任务
  thinking 正在分析任务 / 思考
  working  执行工具、读写文件、回复
  waiting  一轮结束等待下一步，或等待权限确认
  ended    会话结束

输入有两路：ACP 订阅实时推送的通知，以及只读回放接口返回的事件列表（两者的事件结构相同）。
只提取进度信息：不读取工具的输入输出和思考内容，回复文本只取最后一行作为「最近动态」。
"""
from datetime import datetime, timezone
import os
import re
import time

STATUS_STARTED = "started"
STATUS_THINKING = "thinking"
STATUS_WORKING = "working"
STATUS_WAITING = "waiting"
STATUS_ENDED = "ended"

BILLING_TASK = re.compile(
    r"(?:月[度结]|全年|年度|今年|20\d{2}\s*年).*(?:账单|对[账帐]|账务|核对)|"
    r"(?:核对|核实|比对|对一遍|对一下|对一对).*(?:账单|回款|应收|实收|账务)|"
    r"(?:账单|对[账帐]|账务|回款|应收|实收).*(?:核对|核实|比对|对一遍|对一下|对一对|重新计算|按月)|"
    r"按月.*(?:账单|对[账帐]|回款|应收|实收|核对)|"
    r"(?:monthly|month.end|annual|year.end).*(?:billing|reconcil)", re.I)

# 阶段 → 展示名
STAGE_NAMES = {
    "idle": "CodeBuddy 已启动，等待任务",
    "analysis": "正在分析任务",
    "thinking": "正在思考",
    "reading": "正在阅读代码",
    "editing": "正在修改代码",
    "executing": "正在执行命令",
    "planning_tasks": "正在整理任务",
    "responding": "正在回复",
    "other_tool": "正在执行工具",
    "permission": "等待权限确认",
    "turn_done": "本轮执行完成，等待下一步",
    "turn_interrupted": "本轮已中断",
    "turn_error": "本轮执行出错",
    "ended": "会话结束",
}

# 工具名关键字 → 阶段（按顺序匹配）
TOOL_STAGES = (
    ("read", "reading"), ("grep", "reading"), ("glob", "reading"), ("search", "reading"),
    ("edit", "editing"), ("write", "editing"),
    ("bash", "executing"), ("shell", "executing"), ("terminal", "executing"),
    ("task", "planning_tasks"), ("todo", "planning_tasks"),
)


def now_ms():
    return int(time.time() * 1000)


def project_name(cwd):
    cwd = (cwd or "").rstrip("/")
    return os.path.basename(cwd) if cwd else ""


def text_of(content):
    """ACP 内容块（字符串 / {type,text} / 数组）→ 纯文本。"""
    if isinstance(content, str):
        return content
    if isinstance(content, dict):
        return str(content.get("text") or "")
    if isinstance(content, list):
        return "".join(text_of(c) for c in content)
    return ""


def clip(text, limit):
    text = re.sub(r"\s+", " ", str(text or "")).strip()
    return text if len(text) <= limit else text[:limit - 1] + "…"


def first_line(text):
    for line in str(text or "").splitlines():
        line = line.strip()
        if line:
            return line
    return ""


def stage_for_tool(tool):
    tool = (tool or "").lower()
    for key, stage in TOOL_STAGES:
        if key in tool:
            return stage
    return "other_tool"


def short_title(tool, title):
    """'Read /a/b/c.py' → 'Read c.py'；其余原样截断。"""
    title = str(title or "").strip()
    if tool and title.startswith(tool + " "):
        path = title[len(tool) + 1:].strip()
        return "%s %s" % (tool, os.path.basename(path)) if path else tool
    return clip(title or tool or "操作", 80)


# 需要授权的只读类工具，风险等级低一些
RISK_LOW_TOOLS = {"Read", "Glob", "Grep", "WebFetch", "WebSearch", "Skill"}
# 权限请求里的选项文案
PERMISSION_LABELS = {
    "allow": "允许",
    "allowAll": "本会话内允许",
    "deny": "拒绝",
    "rejectAndExitPlan": "拒绝并退出计划模式",
}
# 发给手机的参数摘要长度上限
ARGUMENTS_LIMIT = 400


def risk_of(request):
    """权限请求的风险等级：低 / 中 / 高。"""
    meta = request.get("toolRiskMetadata") or {}
    if not isinstance(meta, dict):
        meta = {}
    level = str(meta.get("riskLevel") or meta.get("level") or "").lower()
    if level in ("low", "medium", "high"):
        return {"low": "低", "medium": "中", "high": "高"}[level]
    return "低" if request.get("toolName") in RISK_LOW_TOOLS else "高"


def decision_of(request):
    """interruptionRequest → 发给手机的 decision 对象；无法识别时返回 None。"""
    if not isinstance(request, dict):
        return None
    tool = str(request.get("toolName") or "")
    inputs = request.get("toolInput")
    if not tool or not isinstance(inputs, dict):
        return None
    decision_id = str(request.get("interruptionId") or "ir-" + str(request.get("toolCallId") or ""))
    if tool == "AskUserQuestion":
        questions = inputs.get("questions")
        if not isinstance(questions, list):
            return None
        questions = [q for q in questions if isinstance(q, dict)]
        if not questions:
            return None
        first = questions[0]
        options = [{"id": str(o.get("label") or ""), "label": str(o.get("label") or ""),
                    "description": str(o.get("description") or "")}
                   for o in (first.get("options") or []) if isinstance(o, dict) and o.get("label")]
        prompt = str(first.get("question") or "")
        if not prompt or not options:
            return None
        return {
            "decisionId": decision_id,
            "type": "choice",
            "prompt": clip(prompt, 300),
            "risk": "低",
            "arguments": "",
            "options": options[:8],
        }
    options = [{"id": str(o), "label": PERMISSION_LABELS.get(o, str(o)), "description": ""}
               for o in (request.get("options") or [])]
    if not options:
        return None
    # 只发摘要，不发完整命令：手机屏幕小，也避免把敏感内容推到手机
    summary = summarize_tool_input(tool, inputs)
    return {
        "decisionId": decision_id,
        "type": "approve_reject",
        "prompt": "CodeBuddy 请求执行以下操作，是否允许？",
        "risk": risk_of(request),
        "arguments": clip(summary, ARGUMENTS_LIMIT),
        "options": options[:8],
    }


def summarize_tool_input(tool, inputs):
    """工具入参 → 一行可读摘要。"""
    if tool == "Bash":
        desc = str(inputs.get("description") or "")
        if desc:
            return desc
    cmd = inputs.get("command") or inputs.get("file_path") or inputs.get("pattern") or ""
    return clip("%s %s" % (tool, cmd), ARGUMENTS_LIMIT)


def question_of(request):
    """问答类权限请求的第一道问题文本（回传回答时作为键）。"""
    inputs = (request or {}).get("toolInput")
    questions = inputs.get("questions") if isinstance(inputs, dict) else None
    if isinstance(questions, list) and questions and isinstance(questions[0], dict):
        return str(questions[0].get("question") or "")
    return ""


def decision_of_session_info(meta):
    """由 _meta 直接构造 decision；meta 里没有权限请求时返回 None。"""
    if not isinstance(meta, dict):
        return None
    request = meta.get("codebuddy.ai/interruptionRequest")
    if not request:
        return None
    return decision_of(request)


class TaskState:
    """一个 CodeBuddy 会话的任务状态。"""

    def __init__(self, session_id="", cwd=""):
        self.session_id = session_id
        self.project = project_name(cwd)
        self.title = ""
        self.status = STATUS_STARTED
        self.stage = "idle"
        self.detail = STAGE_NAMES["idle"]
        self.current_tool = ""
        self.steps_done = 0
        self.steps_total = 0
        self.outcome = None          # 一轮结束原因：end_turn / cancelled / error / refusal
        self.updated_at_ms = 0
        self.turns_started = 0       # 本会话里用户提交的任务数（不含斜杠命令）
        self.last_event_ms = 0       # 最近一个事件的时间（取自事件的 _meta.timestamp）
        self.tasks = []              # Agent 建立的任务清单 [{id, content, status}]
        self.decision = None         # 待用户处理的权限请求（waiting/permission 时有值）
        self.snapshot_ok = False     # 是否已成功用只读快照还原
        self.replay_len = 0          # 最近一次回放的事件数（用于识别不完整的回放）
        self._tools = {}             # toolCallId → (工具名, 展示标题)
        self._reply = ""             # 本轮回复文本缓冲
        self._billing_task = False
        self._billing_prompt = ''
        self._last_user_event = None
        self._last_kind = None       # 最近处理的事件类型

    # ---- 事件处理 ----
    def apply(self, update):
        """处理一条 session/update，返回状态是否发生变化。"""
        kind = update.get("sessionUpdate")
        meta = update.get("_meta") or {}
        if kind == "user_message_chunk":
            prompt = text_of(update.get("content"))
            stamp = meta.get("timestamp")
            # The discovery snapshot can already include this live notification.
            if stamp and self._last_user_event == (stamp, prompt):
                return False
            self._last_user_event = (stamp, prompt)
        before = self.key()
        self._last_kind = kind
        self._note_event_time(meta)
        if kind == "user_message_chunk":
            self._on_user_prompt(prompt)
        elif kind == "agent_thought_chunk":
            if self.status not in (STATUS_WAITING, STATUS_STARTED):
                self._set(STATUS_THINKING, "thinking")
        elif kind == "tool_call":
            self._on_tool_call(update)
        elif kind == "tool_call_update":
            self._on_tool_update(update)
        elif kind == "agent_message_chunk":
            self._on_agent_text(text_of(update.get("content")))
        elif kind == "interruption_request":
            self._set(STATUS_WAITING, "permission")
        elif kind == "session_info_update":
            self._on_session_info(update.get("_meta") or {})
        elif kind == "session_end":
            self._on_session_end(update)
        return before != self.key()

    def apply_ext(self, event):
        """处理回放里的 extNotification（不是 session/update 的事件），返回状态是否变化。"""
        before = self.key()
        params = event.get("params") or {}
        method = event.get("method") or params.get("method")
        artifact = params.get("artifact") or {}
        if method == "_codebuddy.ai/artifact" and artifact.get("type") == "tasks" \
                and isinstance(artifact.get("tasks"), list):
            self.tasks = [{"id": t.get("id"), "content": clip(t.get("content"), 80), "status": t.get("status")}
                          for t in artifact["tasks"] if isinstance(t, dict)][:50]
        return before != self.key()

    def _on_user_prompt(self, text):
        text = (text or "").strip()
        if not text or text.startswith("/"):
            return  # 斜杠命令（如 /model）不是任务
        self.turns_started += 1
        self._tools = {}
        self._reply = ""
        self.steps_done = 0
        self.steps_total = 0
        self.current_tool = ""
        self.decision = None
        self.title = clip(first_line(text), 40) or self.title
        self._billing_task = bool(BILLING_TASK.search(" ".join(text.split())))
        self._billing_prompt = clip(text, 600) if self._billing_task else ""
        self._set(STATUS_THINKING, "analysis", outcome=None)

    def _on_tool_call(self, update):
        meta = update.get("_meta") or {}
        raw_title = str(update.get("title") or "")
        tool = meta.get("codebuddy.ai/toolName") or raw_title.split(" ", 1)[0] or "tool"
        title = short_title(tool, raw_title)
        call_id = update.get("toolCallId")
        if call_id:
            self._tools[call_id] = (tool, title)
        self.steps_total += 1
        self.current_tool = tool
        self._set(STATUS_WORKING, stage_for_tool(tool), title)

    def _on_tool_update(self, update):
        status = update.get("status")
        call_id = update.get("toolCallId")
        tool, title = self._tools.get(call_id, ("", str(update.get("title") or "操作")))
        if status == "completed":
            self.steps_done += 1
            self._set(STATUS_WORKING, stage_for_tool(tool), "已完成 " + title)
        elif status == "failed":
            self.steps_done += 1
            self._set(STATUS_WORKING, stage_for_tool(tool), "执行失败 " + title)
        elif status in ("in_progress", "running") and self.status == STATUS_WAITING:
            self._set(STATUS_WORKING, stage_for_tool(tool), title)

    def _on_agent_text(self, text):
        if self.status in (STATUS_WAITING, STATUS_STARTED):
            return  # 一轮已结束或还没有任务：命令回执（如切换模型）不算任务进度
        self._reply += text or ""
        lines = [line.strip(" `") for line in self._reply.splitlines()]
        lines = [line for line in lines if line]
        if lines:
            self._set(STATUS_WORKING, "responding", clip(lines[-1], 90))

    def _on_session_info(self, meta):
        if meta.get("codebuddy.ai/interruptionRequest"):
            self.decision = decision_of_session_info(meta)
            self._set(STATUS_WAITING, "permission")
        elif meta.get("codebuddy.ai/permissionResolved") is True and self.stage == "permission":
            self.decision = None
            self._set(STATUS_WORKING, "executing", "已授权，继续执行")

    def _on_session_end(self, update):
        reason = update.get("stopReason")
        if reason == "end_turn":
            self._set(STATUS_WAITING, "turn_done", outcome="end_turn")
        elif reason == "cancelled":
            self._set(STATUS_WAITING, "turn_interrupted", outcome="cancelled")
        else:
            self._set(STATUS_WAITING, "turn_error", outcome=reason or "error")

    def mark_ended(self):
        self._set(STATUS_ENDED, "ended")

    def _set(self, status, stage, detail=None, outcome=None):
        self.status = status
        self.stage = stage
        self.outcome = outcome
        self.detail = clip(detail if detail is not None else STAGE_NAMES.get(stage, stage), 90)
        self.updated_at_ms = now_ms()

    def key(self):
        """用于判断状态是否发生变化。"""
        return (self.status, self.stage, self.detail, self.title, self.turns_started, self._billing_task,
                self.steps_done, self.steps_total, self.outcome, self.current_tool,
                self.decision["decisionId"] if self.decision else None,
                tuple((t["id"], t["status"]) for t in self.tasks))

    def _note_event_time(self, meta):
        stamp = meta.get("timestamp")
        if not stamp:
            return
        try:
            parsed = datetime.fromisoformat(str(stamp).replace("Z", "+00:00"))
            if parsed.tzinfo is None:
                parsed = parsed.replace(tzinfo=timezone.utc)
            self.last_event_ms = max(self.last_event_ms, int(parsed.timestamp() * 1000))
        except (ValueError, OverflowError):
            pass

    # ---- 快照还原 ----
    def restore(self, name, events, completed_turns=None, permission_pending=False):
        """按只读快照还原：用会话名和事件回放重放出当前状态。

        回放里没有「一轮结束」事件。是否仍有任务在执行，用「已提交的任务数」和
        「会话摘要里已有最终回复的轮次数」比较来判断（completed_turns 取不到时为 None）。
        """
        name = str(name or "").strip()
        if name and not name.startswith("/"):
            self.title = clip(name, 40)
            self._billing_task = bool(BILLING_TASK.search(" ".join(name.split())))
        for event in events or []:
            if not isinstance(event, dict):
                continue
            if event.get("type") == "extNotification":
                self.apply_ext(event)
                continue
            update = event.get("update")
            if isinstance(update, dict):
                self.apply(update)
        if not self.title:
            self._set(STATUS_STARTED, "idle")  # 会话里还没有真实任务
        elif self.status in (STATUS_THINKING, STATUS_WORKING):
            if permission_pending:
                self._set(STATUS_WAITING, "permission")
            elif completed_turns is None:
                # 摘要取不到：最后一个事件是最终回复且之后 6 秒没有新事件，视为结束
                if self._last_kind == "agent_message_chunk" and now_ms() - self.last_event_ms > 6000:
                    self._set(STATUS_WAITING, "turn_done", outcome="end_turn")
            elif self.turns_started > completed_turns:
                # 还有任务没产出最终回复：保持「分析中 / 执行中」
                if self._last_kind != "tool_call" and now_ms() - self.last_event_ms > 90_000:
                    self._set(STATUS_WAITING, "turn_interrupted", outcome="cancelled")
            else:
                self._set(STATUS_WAITING, "turn_done", outcome="end_turn")
        # 时间以最后一个事件为准：没有新事件时保持不变，手机端据此判断状态是否变化
        self.updated_at_ms = self.last_event_ms if self.last_event_ms > 0 else now_ms()

    def is_billing_task(self):
        return self._billing_task

    def billing_followup(self):
        """把账单任务结束时的自然语言补充请求投给自绘实况窗。"""
        if self.stage != "turn_done" or self.turns_started < 1 or self.decision:
            return None
        if not self.is_billing_task():
            return None
        lines = [line.strip() for line in self._reply.splitlines() if line.strip()]
        requests = [line for line in lines if re.search(
            r"请.{0,16}(?:提供|告知|确认|补充)|(?:需要|能否|可以).{0,12}(?:提供|告知|确认|补充)|"
            r"提供.{0,40}(?:后[，,]|我可以)|[？?]$|(?:please|could you) (?:provide|confirm|share)",
            line, re.I)]
        for index, line in enumerate(lines):
            if not re.search(r"补充(?:账单|对账)?(?:资料|材料)(?:的)?请求[：:]$", line):
                continue
            items = []
            for item in lines[index + 1:]:
                match = re.match(r"^(?:[-*•]|\d+[.)、])\s+(.+)$", item)
                if not match:
                    break
                items.append(match[1].strip("*"))
                if len(items) == 6:
                    break
            if items and re.search(r"账单|对[账帐]|核实月份|比对依据|退款|凭证", " ".join(items)):
                requests.append("请补充：" + "、".join(items))
        if not requests:
            return None
        return {"decisionId": "billing-reply-%d" % self.turns_started,
                "prompt": clip("\n".join(requests[-4:]), 500), "type": "billing_reply",
                "options": []}

    def recover_billing_reply(self, replayed):
        """回放补齐同一轮已经结束的回复，保留实时状态和时间戳。"""
        if (self.stage != "turn_done" or self.title != replayed.title or self.decision
                or self.billing_followup() or not replayed.billing_followup()):
            return False
        self._reply = replayed._reply
        return True

    # ---- 输出 ----
    def to_event(self, event_type):
        """发给手机的统一事件：task.discovered / task.update / task.ended。"""
        return {
            "type": event_type,
            "taskId": self.session_id,
            "sessionId": self.session_id,
            "turn": self.turns_started,
            "project": self.project,
            "title": self.title or "CodeBuddy 任务",
            "billingTask": self.is_billing_task(),
            "billingPrompt": self._billing_prompt or None,
            "status": self.status,
            "stage": self.stage,
            "stageName": STAGE_NAMES.get(self.stage, self.stage),
            "detail": self.detail,
            "currentTool": self.current_tool,
            "steps": {"done": self.steps_done, "total": self.steps_total},
            "tasks": self.tasks,
            "decision": self.decision,
            "billingFollowup": self.billing_followup(),
            "outcome": self.outcome,
            "updatedAt": self.updated_at_ms,
        }
