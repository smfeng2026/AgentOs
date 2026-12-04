import os as _os, sys as _sys
_FT = _os.path.dirname(_os.path.dirname(_os.path.abspath(__file__)))
_sys.path.insert(0, _FT)
_sys.path.insert(0, _os.path.join(_os.path.dirname(_FT), "6h_cross_app_intent"))

import json
import tempfile
import unittest

from src.taxonomy import Taxonomy
from ftsrc.protocol_io import (
    check_protocol_guard, finalize_record, system_prompt_for, user_content_for,
)


def _model_input():
    return {"sample_id": "s1", "task": "cross_app_intent_reasoning",
            "window": {"start": "2026-12-03T18:20:00+08:00",
                       "end": "2026-12-04T00:20:00+08:00", "duration_hours": 6.0},
            "history_intents": [],
            "events": [{"event_id": "e001", "timestamp": "2026-12-03T18:32:00+08:00",
                        "app": "mail_app", "action": "search", "content": {"query": "测试"}}]}


def _derived():
    return {"intents": [{"intent_id": "i001", "intent_name": "测试", "category": "travel",
                         "purpose": "tourism", "status": "considering", "confidence_level": "medium",
                         "rel": {"r": ["e001"]},
                         "inferred_facts": [{"fact": "推断", "src": ["e001"]}]}]}


class ProtocolIOTest(unittest.TestCase):
    def setUp(self):
        self.tax = Taxonomy.load()
        self.mi = _model_input()

    def test_v5_prompt_shorter_than_v4(self):
        self.assertLess(len(system_prompt_for(self.tax, "v5")),
                        len(system_prompt_for(self.tax, "v4")) // 2)

    def test_v5_user_content_is_compact(self):
        content = json.loads(user_content_for(self.mi, "v5"))
        self.assertIn("win", content)
        self.assertEqual(content["ev"][0]["app"], "mail")
        self.assertNotIn("sample_id", content)

    def test_guard(self):
        with tempfile.TemporaryDirectory() as d:
            check_protocol_guard(d, "v4")  # absent file = legacy v4
            with self.assertRaises(SystemExit):
                check_protocol_guard(d, "v5")
            with open(_os.path.join(d, "protocol.json"), "w") as f:
                json.dump({"protocol_version": "v5.0"}, f)
            with self.assertRaises(SystemExit):
                check_protocol_guard(d, "v4")

    def test_finalize_v5_restores_business_json(self):
        derived = _derived()
        rec, ok, fb = finalize_record("s1", derived, json.dumps(derived), self.mi, "v5", self.tax)
        self.assertTrue(ok)
        self.assertEqual(rec["prediction"]["event_labels"],
                         [{"event_id": "e001", "relation": "related_interest", "intent_ids": ["i001"]}])
        self.assertEqual(rec["prediction"]["intents"][0]["related_interest_event_ids"], ["e001"])
        self.assertEqual(rec["prediction"]["intents"][0]["inferred_facts"],
                         [{"fact": "推断", "source_event_ids": ["e001"]}])
        self.assertEqual(rec["protocol_raw"], derived)
        self.assertEqual(rec["prediction"]["global_observations"],
                         {"intent_count": 1, "unrelated_event_count": 0})

    def test_finalize_v5_invalid_counts_as_format_failure(self):
        bad = _derived()
        bad["intents"][0]["rel"]["r"] = ["e999"]
        rec, ok, _ = finalize_record("s1", bad, json.dumps(bad), self.mi, "v5", self.tax)
        self.assertFalse(ok)
        self.assertIn("protocol_error", rec)
        self.assertNotIn("prediction", rec)

    def test_finalize_none_and_v4_passthrough(self):
        rec, ok, _ = finalize_record("s1", None, "garbage", self.mi, "v5", self.tax)
        self.assertFalse(ok)
        self.assertEqual(rec["raw"], "garbage")
        obj = {"intents": [{"category": "travel", "purpose": "tourism"}]}
        rec, ok, fb = finalize_record("s1", obj, json.dumps(obj), self.mi, "v4", self.tax)
        self.assertTrue(ok)
        self.assertEqual(rec["prediction"], obj)
        self.assertEqual(fb, 0)


if __name__ == "__main__":
    unittest.main()