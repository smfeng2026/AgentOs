import unittest

from src.taxonomy import Taxonomy


def taxonomy():
    return Taxonomy({
        "categories": ["travel", "local_transport"],
        "event_relations": ["supporting", "related_interest", "contradicting", "unrelated"],
        "intent_status": ["planned", "confirmed"],
        "confidence": ["low", "high"],
        "purpose": {
            "travel": ["tourism", "business", "unknown"],
            "local_transport": ["outing", "commuting", "unknown"],
        },
    })


class SFTTaxonomyTest(unittest.TestCase):
    def test_prompt_contract_is_explicit_and_idempotent(self):
        tax = taxonomy()
        prompt = tax.ensure_sft_contract("基础提示")
        self.assertIn("local_transport: outing / commuting / unknown", prompt)
        self.assertIn("候选值不属于当前 category", prompt)
        self.assertEqual(tax.ensure_sft_contract(prompt), prompt)

    def test_invalid_purpose_falls_back_without_mutating_raw(self):
        raw = {"intents": [
            {"category": "local_transport", "purpose": "tourism"},
            {"category": "travel", "purpose": "business"},
        ]}
        repaired, stats = taxonomy().repair_prediction(raw)
        self.assertEqual(repaired["intents"][0]["purpose"], "unknown")
        self.assertEqual(repaired["intents"][1]["purpose"], "business")
        self.assertEqual(stats["purpose_fallback_count"], 1)
        self.assertEqual(raw["intents"][0]["purpose"], "tourism")

    def test_invalid_category_still_forces_unknown_purpose(self):
        repaired, stats = taxonomy().repair_prediction(
            {"intents": [{"category": "finance_admin", "purpose": "tourism"}]}
        )
        self.assertEqual(repaired["intents"][0]["purpose"], "unknown")
        self.assertEqual(stats["purpose_fallback_count"], 1)
        self.assertEqual(stats["invalid_category_count"], 1)

    def test_malformed_intents_is_safe(self):
        repaired, stats = taxonomy().repair_prediction({"intents": None})
        self.assertEqual(repaired, {"intents": None})
        self.assertEqual(stats["purpose_fallback_count"], 0)

    def test_existing_contract_is_refreshed_by_hash(self):
        tax = taxonomy()
        old = tax.ensure_sft_contract("基础提示")
        changed = Taxonomy({**tax.data, "confidence": ["low", "medium", "high"]})
        new = changed.ensure_sft_contract(old)
        self.assertNotEqual(tax.revision, changed.revision)
        self.assertIn(changed.revision, new)
        self.assertNotIn(tax.revision, new)


if __name__ == "__main__":
    unittest.main()
