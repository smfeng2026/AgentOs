import os as _os, sys as _sys
_FT = _os.path.dirname(_os.path.dirname(_os.path.abspath(__file__)))
_sys.path.insert(0, _FT)
_sys.path.insert(0, _os.path.join(_os.path.dirname(_FT), "6h_cross_app_intent"))

import unittest

import torch

from src.labeling_policy import sft_system_prompt
from ftsrc.sft_loss import build_label_weights, purpose_value_spans, weighted_causal_lm_loss
from src.taxonomy import Taxonomy


class PurposeSpanTest(unittest.TestCase):
    def test_multi_intent_spans(self):
        text = '{"intents":[{"purpose":"meeting"},{"purpose":"unknown"}]}'
        spans = purpose_value_spans(text)
        self.assertEqual(len(spans), 2)
        self.assertEqual(text[spans[0][0]:spans[0][1]], "meeting")
        self.assertEqual(text[spans[1][0]:spans[1][1]], "unknown")

    def test_weights_only_supervised_purpose_tokens(self):
        text = '{"purpose":"meeting"}'
        offsets = [(i + 2, i + 3) for i in range(len(text))]
        labels = [-100, -100] + [1] * len(text)
        offsets = [(0, 1), (1, 2)] + offsets
        weights = build_label_weights(labels, offsets, 2, text, purpose_weight=5.0)
        self.assertEqual(weights[0], 0.0)
        self.assertEqual(weights[1], 0.0)
        span = purpose_value_spans(text)[0]
        for i in range(len(text)):
            expected = 5.0 if span[0] <= i < span[1] else 1.0
            self.assertEqual(weights[2 + i], expected)

    def test_weight_one_is_plain_supervision(self):
        text = '{"purpose":"meeting"}'
        offsets = [(i, i + 1) for i in range(len(text))]
        labels = [1] * len(text)
        weights = build_label_weights(labels, offsets, 0, text, purpose_weight=1.0)
        self.assertEqual(weights, [1.0] * len(text))


class WeightedLossTest(unittest.TestCase):
    def test_weighted_loss_matches_manual(self):
        torch.manual_seed(0)
        logits = torch.randn(1, 4, 10)
        labels = torch.tensor([[-100, 1, 2, 3]])
        weights = torch.tensor([[0.0, 1.0, 5.0, 1.0]])
        loss = weighted_causal_lm_loss(logits, labels, weights)
        shift_logits = logits[:, :-1, :]
        shift_labels = labels[:, 1:]
        shift_weights = weights[:, 1:]
        losses = torch.nn.functional.cross_entropy(
            shift_logits.reshape(-1, 10), shift_labels.reshape(-1),
            reduction="none", ignore_index=-100,
        )
        expected = (losses * shift_weights.reshape(-1)).sum() / shift_weights.sum()
        self.assertTrue(torch.allclose(loss, expected))


class PromptContractTest(unittest.TestCase):
    def test_prompt_is_deterministic_and_contains_definitions(self):
        tax = Taxonomy.load()
        a = sft_system_prompt(tax)
        b = sft_system_prompt(tax)
        self.assertEqual(a, b)
        self.assertIn("purpose 语义边界", a)
        self.assertIn("travel:tourism", a)
        self.assertIn(tax.revision, a)


if __name__ == "__main__":
    unittest.main()


class RelSpanWeightTest(unittest.TestCase):
    def test_rel_spans_found(self):
        from ftsrc.sft_loss import rel_value_spans
        text = '{"intents":[{"intent_id":"i001","rel":{"s":["e001"],"r":["e002","e003"]},"confirmed_facts":[]}]}'
        spans = rel_value_spans(text)
        self.assertEqual(len(spans), 1)
        s, e = spans[0]
        self.assertTrue(text[s:e].startswith('"rel"'))
        self.assertTrue(text[s:e].endswith('}'))
        self.assertIn('"e003"', text[s:e])

    def test_rel_weights_applied(self):
        from ftsrc.sft_loss import build_label_weights, rel_value_spans
        text = '{"rel":{"s":["e001"]},"purpose":"meeting"}'
        # fake offsets: 1 char per token
        offsets = [(i, i + 1) for i in range(len(text))]
        labels = list(range(len(text)))  # all supervised
        w = build_label_weights(labels, offsets, 0, text, purpose_weight=1.0, rel_weight=4.0)
        s, e = rel_value_spans(text)[0]
        self.assertTrue(all(w[i] == 4.0 for i in range(s, e)))
        self.assertTrue(all(w[i] == 1.0 for i in range(e, len(text))))

    def test_multi_intent_rel_spans(self):
        from ftsrc.sft_loss import rel_value_spans
        text = '{"intents":[{"rel":{"s":["e001"]}},{"rel":{"r":["e002"]}}]}'
        self.assertEqual(len(rel_value_spans(text)), 2)
