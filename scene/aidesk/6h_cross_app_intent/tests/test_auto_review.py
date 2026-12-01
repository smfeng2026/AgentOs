import unittest

from src.auto_review import (
    Decision,
    _hash_rate,
    _purpose_risks,
    apply_decisions,
    compare_with_human,
)


class TestAutoReview(unittest.TestCase):
    def test_hash_rate_is_deterministic_and_roughly_calibrated(self):
        ids = [f"sample-{i}" for i in range(4000)]
        picked = sum(_hash_rate(sid, 10.0, "salt") for sid in ids)
        self.assertTrue(300 <= picked <= 500, picked)
        self.assertEqual(_hash_rate("x", 10.0, "salt"), _hash_rate("x", 10.0, "salt"))
        self.assertFalse(_hash_rate("x", 0.0, "salt"))

    def test_purpose_without_supporting_is_risky(self):
        gold = {"intents": [{
            "intent_id": "i001", "purpose": "tourism",
            "supporting_event_ids": [], "related_interest_event_ids": ["e001"],
        }]}
        model_input = {"events": [{"event_id": "e001", "action": "search"}]}
        reasons = _purpose_risks(gold, model_input)
        self.assertIn("risk:purpose_without_supporting:i001", reasons)
        self.assertIn("risk:purpose_from_weak_signals_only:i001", reasons)

    def test_unknown_purpose_with_commit_is_risky(self):
        gold = {"intents": [{
            "intent_id": "i001", "purpose": "unknown",
            "supporting_event_ids": ["e001"], "related_interest_event_ids": [],
        }]}
        model_input = {"events": [{"event_id": "e001", "action": "pay"}]}
        self.assertIn("risk:unknown_purpose_with_commit:i001", _purpose_risks(gold, model_input))

    def test_compare_with_human_detects_false_positive(self):
        rows = [
            Decision("a", "r", "train", "auto_approve", 0, approval="approved"),
            Decision("b", "r", "train", "auto_approve", 0, approval="rejected"),
            Decision("c", "r", "test", "needs_human", 0, approval="approved"),
        ]
        out = compare_with_human(rows)
        self.assertEqual(out["reviewed"], 3)
        self.assertEqual(out["auto_approved"], 2)
        self.assertEqual(out["auto_approve_precision"], 0.5)
        self.assertEqual(out["human_rejected_would_auto_approve"], ["b"])

    def test_apply_skips_already_reviewed_and_dry_run_writes_nothing(self):
        rows = [
            Decision("a", "r", "train", "auto_approve", 0, approval="pending"),
            Decision("b", "r", "train", "auto_approve", 0, approval="approved"),
            Decision("c", "r", "train", "needs_regeneration", 0, approval="pending"),
        ]
        applied = apply_decisions(rows, reject_broken=True, dry_run=True)
        self.assertEqual(applied, {"approved": 1, "rejected": 1})


if __name__ == "__main__":
    unittest.main()
