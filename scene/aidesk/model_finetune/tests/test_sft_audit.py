import json
import tempfile
import os as _os, sys as _sys
_FT = _os.path.dirname(_os.path.dirname(_os.path.abspath(__file__)))
_sys.path.insert(0, _FT)
_sys.path.insert(0, _os.path.join(_os.path.dirname(_FT), "6h_cross_app_intent"))

import unittest
from pathlib import Path

from ftsrc.sft_audit import audit_sft_splits
from src.taxonomy import Taxonomy


class SFTAuditTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.taxonomy = Taxonomy({
            "categories": ["travel", "work"],
            "event_relations": ["supporting"],
            "intent_status": ["planned"],
            "confidence": ["high"],
            "purpose": {"travel": ["tourism", "unknown"], "work": ["meeting", "unknown"]},
        })

    def write(self, name, rows):
        path = self.tmp / name
        path.write_text("\n".join(json.dumps(x) for x in rows) + "\n", encoding="utf-8")
        return path

    def sft_row(self, category, purpose):
        return {"messages": [{"role": "assistant", "content": json.dumps(
            {"intents": [{"category": category, "purpose": purpose}]}
        )}]}

    def test_zero_support_holdout_pair_blocks_training(self):
        train = self.write("train.jsonl", [self.sft_row("travel", "tourism")])
        val = self.write("validation.jsonl", [self.sft_row("travel", "unknown")])
        test = self.write("test.jsonl", [{"gold_label": {"intents": [
            {"category": "travel", "purpose": "tourism"},
            {"category": "work", "purpose": "meeting"},
        ]}}])
        result = audit_sft_splits(train, val, [test], self.taxonomy, min_support=1)
        self.assertFalse(result["ok"])
        self.assertEqual(result["holdout_affected_by_missing_pairs"], 1)
        self.assertEqual(result["missing_train_pairs"][0]["category"], "work")

    def test_valid_covered_pairs_pass(self):
        train = self.write("train.jsonl", [self.sft_row("travel", "tourism")])
        val = self.write("validation.jsonl", [self.sft_row("travel", "unknown")])
        test = self.write("test.jsonl", [{"gold_label": {"intents": [
            {"category": "travel", "purpose": "tourism"}
        ]}}])
        result = audit_sft_splits(train, val, [test], self.taxonomy, min_support=1)
        self.assertTrue(result["ok"])
        self.assertEqual(result["errors"], [])


if __name__ == "__main__":
    unittest.main()
