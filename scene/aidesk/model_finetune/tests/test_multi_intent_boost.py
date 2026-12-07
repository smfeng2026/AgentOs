import os as _os, sys as _sys
_FT = _os.path.dirname(_os.path.dirname(_os.path.abspath(__file__)))
_sys.path.insert(0, _FT)
_sys.path.insert(0, _os.path.join(_os.path.dirname(_FT), "6h_cross_app_intent"))
_sys.path.insert(0, _os.path.join(_FT, "scripts"))

import unittest

from train_sft import combine_sample_weights


class MultiIntentBoostTest(unittest.TestCase):
    def test_boost_off_returns_base(self):
        base = [1.0, 2.0, 0.5]
        self.assertEqual(combine_sample_weights(base, [1, 2, 1], 1.0), base)
        self.assertEqual(combine_sample_weights(base, [1, 2, 1], 0.5), base)

    def test_boost_multiplies_only_multi_intent(self):
        w = combine_sample_weights([1.0, 1.0, 1.0, 1.0], [1, 2, 1, 3], 4.0)
        # multi samples 4x, single 1x; mean-normalized
        self.assertAlmostEqual(w[1] / w[0], 4.0)
        self.assertAlmostEqual(w[3] / w[2], 4.0)
        self.assertAlmostEqual(sum(w) / len(w), 1.0)

    def test_effective_share(self):
        # 120 multi / 1746 single, boost 4 -> multi share ~21.6%
        counts = [2] * 120 + [1] * 1746
        w = combine_sample_weights([1.0] * len(counts), counts, 4.0)
        share = sum(w[:120]) / sum(w)
        self.assertAlmostEqual(share, 480 / (480 + 1746), places=6)

    def test_combines_with_purpose_base_weights(self):
        base = [2.0, 1.0]  # e.g. inverse-sqrt purpose weights
        w = combine_sample_weights(base, [2, 1], 3.0)
        self.assertAlmostEqual(w[0] / w[1], 6.0)


if __name__ == "__main__":
    unittest.main()