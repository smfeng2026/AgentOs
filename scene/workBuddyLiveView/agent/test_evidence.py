import base64
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from wb_bridge.evidence import EvidenceError
from wb_bridge.server import Bridge
from wb_bridge.task_state import TaskState


class BillingFollowupTest(TestCase):
    def test_completed_billing_reply_requests_details_in_same_session(self):
        state = TaskState("bill")
        state.apply({"sessionUpdate": "user_message_chunk", "content": {"type": "text", "text": "进行月度账单核实"}})
        state.apply({"sessionUpdate": "agent_message_chunk", "content": {
            "type": "text", "text": "提供账单文件路径和比对依据后，我可以帮你读取、逐项核对差异。"}})
        self.assertIsNone(state.to_event("task.update").get("billingFollowup"))
        state.apply({"sessionUpdate": "session_end", "stopReason": "end_turn"})
        followup = state.to_event("task.update").get("billingFollowup")
        self.assertIsNotNone(followup)
        self.assertIn("比对依据", followup["prompt"])

        bridge = Bridge(None, None)
        bridge.state = state
        bridge.active_endpoint = "local"
        attach = bridge.attaches["local"] = Mock()
        attach.reply.return_value = True
        payload = {"sessionId": "bill", "decisionId": followup["decisionId"],
                   "text": "退款计入 11 月。", "screenshots": []}
        self.assertTrue(bridge.submit_evidence(payload)["ok"])
        self.assertTrue(bridge.submit_evidence(payload)["ok"])
        attach.reply.assert_called_once_with("bill", "退款计入 11 月。")
        attach.resolve.assert_not_called()


    def test_lagging_replay_keeps_live_question_and_delivers_screenshot(self):
        bridge = Bridge(None, Mock())
        bridge.state = TaskState("bill")
        bridge.active_endpoint = "local"
        attach = bridge.attaches["local"] = Mock()
        attach.reply.return_value = True

        def notify(kind, stamp, **fields):
            update = {"sessionUpdate": kind, "_meta": {"timestamp": stamp}, **fields}
            bridge._on_notification("local", {
                "method": "session/update", "params": {"sessionId": "bill", "update": update},
            })
            return {"update": update}

        prompt = notify("user_message_chunk", "2026-12-28T19:33:09.010Z",
                        content={"type": "text", "text": "进行月度账单核实"})
        notify("agent_message_chunk", "2026-12-28T19:33:09.020Z",
               content={"type": "text", "text": "请提供账单文件路径、比对依据和核实月份"})
        with patch("wb_bridge.server.replay", return_value=[prompt]), \
                patch("wb_bridge.server.completed_turns", return_value=0):
            bridge.refresh()
            notify("agent_message_chunk", "2026-12-28T19:33:09.030Z",
                   content={"type": "text", "text": "。"})
            notify("session_end", "2026-12-28T19:33:09.040Z", stopReason="end_turn")
            bridge.refresh()

        followup = bridge.snapshot_event()["billingFollowup"]
        self.assertIsNotNone(followup)
        self.assertEqual(followup["prompt"], "请提供账单文件路径、比对依据和核实月份。")
        image = b"\xff\xd8\xff\xe0wechat-test\xff\xd9"
        payload = {"sessionId": "bill", "decisionId": followup["decisionId"],
                   "screenshots": [base64.b64encode(image).decode()]}
        self.assertTrue(bridge.submit_evidence(payload)["ok"])
        receipt, directory = bridge.evidence_receipts[("bill", followup["decisionId"])]
        self.addCleanup(directory.cleanup)
        screenshot = Path(directory.name) / "wechat-1.jpg"
        self.assertEqual(screenshot.read_bytes(), image)
        self.assertEqual(attach.reply.call_args.args[0], "bill")
        self.assertIn(str(screenshot), attach.reply.call_args.args[1])
        self.assertEqual(bridge.submit_evidence(payload), receipt)
        attach.reply.assert_called_once()


    def test_recognizes_billing_evidence_requested_as_a_list(self):
        state = TaskState("bill")
        state.apply({"sessionUpdate": "user_message_chunk", "content": "进行月度账单核实"})
        state.apply({"sessionUpdate": "agent_message_chunk", "content":
                     "现有目录没有账单。下面是补充资料请求：\n\n"
                     "- 账单文件路径\n- 比对依据\n- 核实月份"})
        state.apply({"sessionUpdate": "session_end", "stopReason": "end_turn"})
        followup = state.billing_followup()
        self.assertIsNotNone(followup)
        for field in ("账单文件路径", "比对依据", "核实月份"):
            self.assertIn(field, followup["prompt"])

    def test_billing_summary_does_not_open_another_question(self):
        state = TaskState("bill")
        state.apply({"sessionUpdate": "user_message_chunk", "content": "进行月度账单核实"})
        state.apply({"sessionUpdate": "agent_message_chunk", "content":
                     "对账已完成。\n- 账单文件路径已验证\n- 比对依据已核实"})
        state.apply({"sessionUpdate": "session_end", "stopReason": "end_turn"})
        self.assertIsNone(state.billing_followup())

    def test_final_replay_recovers_missing_question_without_rolling_back_live_timestamp(self):
        def event(kind, second, **fields):
            return {"sessionUpdate": kind, "_meta": {"timestamp": f"2026-12-28T11:48:{second:02d}Z"}, **fields}

        prompt = event("user_message_chunk", 1, content="进行月度账单核实")
        state = TaskState("bill")
        state.apply(prompt)
        state.apply(event("agent_message_chunk", 2, content="我先查一下账单。"))
        state.apply(event("session_end", 9, stopReason="end_turn"))
        bridge = Bridge(None, Mock())
        bridge.state, bridge.active_endpoint = state, "local"
        updated_at = state.updated_at_ms
        final_reply = event("agent_message_chunk", 8, content="请提供比对依据和核实月份。")
        with patch("wb_bridge.server.replay", return_value=[{"update": prompt}, {"update": final_reply}]), \
                patch("wb_bridge.server.completed_turns", return_value=1):
            bridge.refresh()

        sent = bridge.broker.broadcast.call_args.args[0] if bridge.broker.broadcast.called else {}
        self.assertIn("核实月份", (sent.get("billingFollowup") or {}).get("prompt", ""))
        self.assertEqual(sent["updatedAt"], updated_at)


class EvidenceTest(TestCase):
    def setUp(self):
        self.bridge = Bridge(None, None)
        self.bridge.state = SimpleNamespace(session_id="session")
        self.bridge.active_endpoint = "local"
        self.bridge.permission_sid = "session"
        self.bridge.permission_decision = {"type": "choice", "decisionId": "decision"}
        self.bridge.permission_request = {
            "toolName": "AskUserQuestion",
            "toolCallId": "call-1",
            "toolInput": {"questions": [{"question": "退款算在哪个月？"}]},
        }
        self.attach = Mock()
        self.attach.resolve.return_value = {"queued": True}
        self.bridge.attaches["local"] = self.attach
        self.image = b"\xff\xd8\xff\xe0jpeg-test\xff\xd9"
        self.payload = {"sessionId": "session", "decisionId": "decision", "text": "请查看约定。",
                        "screenshots": [base64.b64encode(self.image).decode()]}
        self.addCleanup(self.cleanup_evidence)

    def cleanup_evidence(self):
        for _, directory in self.bridge.evidence_receipts.values():
            if directory:
                directory.cleanup()

    def test_current_session_receives_saved_screenshot_once(self):
        self.assertTrue(self.bridge.submit_evidence(self.payload)["ok"])
        args = self.attach.resolve.call_args.args
        self.assertEqual(args[:3], ("session", "call-1", "allow"))
        answer = args[3]["退款算在哪个月？"]
        path = next(line for line in answer.splitlines() if line.endswith("wechat-1.jpg"))
        self.assertEqual(Path(path).read_bytes(), self.image)
        self.assertTrue(self.bridge.submit_evidence(self.payload)["ok"])
        self.attach.resolve.assert_called_once()

    def test_rejects_unknown_session_and_bad_images(self):
        for overrides in ({"sessionId": "another"}, {"decisionId": "old"}, {"screenshots": ["ZGF0YQ=="]}):
            with self.subTest(overrides=overrides), self.assertRaises(EvidenceError):
                self.bridge.submit_evidence({**self.payload, **overrides})
        self.attach.resolve.assert_not_called()

    def test_unconfirmed_reply_does_not_consume_pending_question(self):
        self.attach.resolve.return_value = {"resolved": False}
        with self.assertRaises(EvidenceError):
            self.bridge.submit_evidence(self.payload)
        self.assertEqual(self.bridge.permission_sid, "session")
        self.assertFalse(self.bridge.evidence_receipts)

    def test_active_question_accepts_text_without_screenshot(self):
        self.assertTrue(self.bridge.submit_evidence({**self.payload, "screenshots": []})["ok"])
        self.attach.resolve.assert_called_once_with("session", "call-1", "allow",
                                                   {"退款算在哪个月？": "请查看约定。"})
