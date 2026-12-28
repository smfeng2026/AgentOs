import base64
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock

from wb_bridge.evidence import EvidenceError
from wb_bridge.server import Bridge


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
