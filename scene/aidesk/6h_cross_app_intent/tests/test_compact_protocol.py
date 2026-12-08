"""V5 compact protocol: edge cases + lossless round-trip over all real V4.3 splits.

Run with:  .venv/bin/python -m unittest discover -s tests -t .
The full-split round-trip skips when ds/splits is not present (fresh clone without data).
"""
import copy
import json
import unittest
from pathlib import Path

from src.compact_protocol import (
    PROTOCOL_VERSION, ProtocolError, compress_input, converter_sha256, decompress_input,
    derive_output, protocol_metadata, restore_output,
)
from src.labeling_policy import sft_system_prompt, sft_system_prompt_v5
from src.taxonomy import Taxonomy

_PROJECT = Path(__file__).resolve().parents[1]
_SPLITS = _PROJECT / "ds" / "splits"


def _mi(events, start="2026-12-03T18:20:00+08:00", end="2026-12-04T00:20:00+08:00", hist=None):
    return {"sample_id": "s1", "task": "cross_app_intent_reasoning",
            "window": {"start": start, "end": end, "duration_hours": 6.0},
            "history_intents": hist or [], "events": events}


def _ev(eid, ts, app="mail_app", action="search", content=None):
    return {"event_id": eid, "timestamp": ts, "app": app, "action": action,
            "content": content if content is not None else {"query": "测试"}}


def _intent(iid="i001", s=(), r=(), c=(), facts=None, unknown=None, conflicts=None):
    return {"intent_id": iid, "intent_name": "测试意图", "category": "travel",
            "purpose": "tourism", "status": "considering", "confidence_level": "medium",
            "supporting_event_ids": list(s), "related_interest_event_ids": list(r),
            "contradicting_event_ids": list(c),
            "confirmed_facts": facts or [], "inferred_facts": [],
            "unknown_information": unknown or [], "conflicts": conflicts or []}


def _gold(intents, labels, unrelated):
    return {"intents": intents, "event_labels": labels, "unrelated_event_ids": unrelated,
            "global_observations": {"intent_count": len(intents),
                                    "unrelated_event_count": len(unrelated)}}


def _label(eid, rel, iids=()):
    return {"event_id": eid, "relation": rel, "intent_ids": list(iids)}


def _canonical(gl):
    """Normalize event_labels.intent_ids to intent declaration order (see module docstring)."""
    gl = copy.deepcopy(gl)
    order = {it["intent_id"]: i for i, it in enumerate(gl["intents"])}
    for lab in gl["event_labels"]:
        lab["intent_ids"] = sorted(lab["intent_ids"], key=order.get)
    return gl


class InputRoundTripTest(unittest.TestCase):
    def test_seconds_and_cross_midnight(self):
        mi = _mi([_ev("e001", "2026-12-03T19:14:11+08:00"),
                  _ev("e002", "2026-12-04T00:05:00+08:00"),
                  _ev("e003", "2026-12-03T18:32:00+08:00", content={})])
        compact = compress_input(mi)
        self.assertEqual(compact["ev"][0]["t"], "19:14:11")
        self.assertEqual(compact["ev"][1]["t"], "00:05+1d")
        self.assertEqual(compact["ev"][2]["t"], "18:32")
        self.assertNotIn("c", compact["ev"][2])
        self.assertEqual(compact["win"], "2026-12-03 18:20-00:20+1d+08:00")
        back = decompress_input(compact)
        expect = {k: v for k, v in mi.items() if k not in ("sample_id", "task")}
        self.assertEqual(back, expect)

    def test_history_passthrough_and_app_suffix(self):
        hist = [{"intent_id": "h001", "intent_name": "旧意图"}]
        mi = _mi([_ev("e001", "2026-12-03T18:32:00+08:00", app="travel_guide_app")], hist=hist)
        compact = compress_input(mi)
        self.assertEqual(compact["ev"][0]["app"], "travel_guide")
        self.assertEqual(compact["hist"], hist)
        self.assertEqual(decompress_input(compact)["history_intents"], hist)

    def test_app_without_suffix_is_rejected(self):
        mi = _mi([_ev("e001", "2026-12-03T18:32:00+08:00", app="weird")])
        with self.assertRaises(ProtocolError):
            compress_input(mi)


class OutputRoundTripTest(unittest.TestCase):
    def test_multi_intent_shared_event_and_conflicts(self):
        mi = _mi([_ev(f"e{i:03d}", f"2026-12-03T18:{30+i}:00+08:00") for i in range(1, 5)])
        i1 = _intent("i001", s=["e001"], r=["e002"],
                     facts=[{"fact": "已确认事实", "source_event_ids": ["e001"]}],
                     unknown=["是否确定"], conflicts=[{"type": "time", "detail": "冲突"}])
        i2 = _intent("i002", r=["e002", "e003"], c=["e004"], conflicts=["文本冲突"])
        labels = [_label("e001", "supporting", ["i001"]),
                  _label("e002", "related_interest", ["i002", "i001"]),  # reversed order quirk
                  _label("e003", "related_interest", ["i002"]),
                  _label("e004", "contradicting", ["i002"])]
        gl = _gold([i1, i2], labels, [])
        derived = derive_output(gl, mi)
        self.assertEqual(derived["intents"][0]["rel"], {"s": ["e001"], "r": ["e002"]})
        self.assertEqual(derived["intents"][1]["rel"], {"r": ["e002", "e003"], "c": ["e004"]})
        self.assertNotIn("rel", derived)  # v5.1: rel lives inside each intent
        self.assertNotIn("unknown_information", derived["intents"][1])
        restored = restore_output(derived, mi)
        self.assertEqual(restored, _canonical(gl))

    def test_id_list_order_preserved_verbatim(self):
        # gold related_interest list not in event order must survive the round-trip
        mi = _mi([_ev("e001", "2026-12-03T18:31:00+08:00"),
                  _ev("e002", "2026-12-03T18:32:00+08:00")])
        gl = _gold([_intent(r=["e002", "e001"])],
                   [_label("e001", "related_interest", ["i001"]),
                    _label("e002", "related_interest", ["i001"])], [])
        restored = restore_output(derive_output(gl, mi), mi)
        self.assertEqual(restored["intents"][0]["related_interest_event_ids"], ["e002", "e001"])

    def test_unrelated_derived_as_complement(self):
        mi = _mi([_ev("e001", "2026-12-03T18:31:00+08:00"),
                  _ev("e002", "2026-12-03T18:32:00+08:00")])
        gl = _gold([_intent(r=["e001"])],
                   [_label("e001", "related_interest", ["i001"]), _label("e002", "unrelated")],
                   ["e002"])
        derived = derive_output(gl, mi)
        self.assertNotIn("e002", json.dumps(derived))
        restored = restore_output(derived, mi)
        self.assertEqual(restored, gl)
        self.assertEqual(restored["global_observations"],
                         {"intent_count": 1, "unrelated_event_count": 1})

    def test_restore_rejects_unknown_event(self):
        mi = _mi([_ev("e001", "2026-12-03T18:31:00+08:00")])
        with self.assertRaises(ProtocolError):
            restore_output({"intents": [{**_intent(), "rel": {"r": ["e999"]}}]}, mi)

    def test_restore_rejects_legacy_top_level_rel(self):
        mi = _mi([_ev("e001", "2026-12-03T18:31:00+08:00")])
        with self.assertRaises(ProtocolError):
            restore_output({"intents": [_intent()], "rel": {"i001": {"r": ["e001"]}}}, mi)

    def test_restore_ignores_hybrid_stray_top_level_rel(self):
        mi = _mi([_ev("e001", "2026-12-03T18:31:00+08:00")])
        derived = {"intents": [{**_intent(), "rel": {"r": ["e001"]}}],
                   "rel": {"s": ["e001"]}}
        stats = {}
        restored = restore_output(derived, mi, stats=stats)
        self.assertEqual(restored["intents"][0]["related_interest_event_ids"], ["e001"])
        self.assertEqual(restored["intents"][0]["supporting_event_ids"], [])
        self.assertEqual(stats.get("extra_top_level_rel_ignored"), 1)

    def test_restore_rejects_conflicting_relations(self):
        mi = _mi([_ev("e001", "2026-12-03T18:31:00+08:00")])
        derived = {"intents": [{**_intent("i001"), "rel": {"s": ["e001"]}},
                               {**_intent("i002"), "rel": {"r": ["e001"]}}]}
        with self.assertRaises(ProtocolError):
            restore_output(derived, mi)

    def test_restore_normalizes_same_intent_multi_relation_and_dups(self):
        mi = _mi([_ev("e001", "2026-12-03T18:31:00+08:00"),
                  _ev("e002", "2026-12-03T18:32:00+08:00")])
        derived = {"intents": [{**_intent(), "rel": {"s": ["e001", "e001"], "r": ["e001", "e002", "e002"]}}]}
        stats = {}
        restored = restore_output(derived, mi, stats=stats)
        self.assertEqual(restored["intents"][0]["supporting_event_ids"], ["e001"])
        self.assertEqual(restored["intents"][0]["related_interest_event_ids"], ["e002"])
        self.assertEqual(stats, {"dup_removed": 2, "multi_relation_resolved": 1})
        # without stats dict the result is identical (normalization is deterministic)
        self.assertEqual(restore_output(derived, mi), restored)

    def test_restore_rejects_missing_meta_and_empty_intents(self):
        mi = _mi([_ev("e001", "2026-12-03T18:31:00+08:00")])
        with self.assertRaises(ProtocolError):
            restore_output({"intents": []}, mi)
        bad = _intent()
        del bad["purpose"]
        with self.assertRaises(ProtocolError):
            restore_output({"intents": [bad]}, mi)

    def test_derive_rejects_inconsistent_labels(self):
        mi = _mi([_ev("e001", "2026-12-03T18:31:00+08:00")])
        gl = _gold([_intent(r=["e001"])], [_label("e001", "supporting", ["i001"])], [])
        with self.assertRaises(ProtocolError):
            derive_output(gl, mi)


class EvidenceActionRuleTest(unittest.TestCase):
    def test_demotes_never_decisive_actions_only(self):
        from src.compact_protocol import enforce_evidence_action_rules
        mi = _mi([_ev("e001", "2026-12-03T18:31:00+08:00", action="search"),
                  _ev("e002", "2026-12-03T18:32:00+08:00", action="chat"),
                  _ev("e003", "2026-12-03T18:33:00+08:00", action="pay")])
        gl = _gold([_intent(s=["e001", "e002", "e003"])],
                   [_label("e001", "supporting", ["i001"]),
                    _label("e002", "supporting", ["i001"]),
                    _label("e003", "supporting", ["i001"])], [])
        out, n = enforce_evidence_action_rules(gl, mi)
        self.assertEqual(n, 1)
        self.assertEqual(out["intents"][0]["supporting_event_ids"], ["e002", "e003"])
        self.assertEqual(out["intents"][0]["related_interest_event_ids"], ["e001"])
        self.assertEqual(out["event_labels"][0]["relation"], "related_interest")
        self.assertEqual(out["event_labels"][1]["relation"], "supporting")
        self.assertEqual(gl["intents"][0]["supporting_event_ids"], ["e001", "e002", "e003"])  # no mutation

    def test_noop_when_clean(self):
        from src.compact_protocol import enforce_evidence_action_rules
        mi = _mi([_ev("e001", "2026-12-03T18:31:00+08:00", action="pay")])
        gl = _gold([_intent(s=["e001"])], [_label("e001", "supporting", ["i001"])], [])
        out, n = enforce_evidence_action_rules(gl, mi)
        self.assertEqual(n, 0)
        self.assertEqual(out, gl)


class PromptTest(unittest.TestCase):
    def test_v5_prompt_is_short_and_complete(self):
        tax = Taxonomy.load()
        v4, v5 = sft_system_prompt(tax), sft_system_prompt_v5(tax)
        self.assertLess(len(v5), len(v4) // 2)
        for token in ("rel", "supporting", "related_interest", "contradicting",
                      "travel", "local_transport", "unknown",
                      "至多属于一个关系组", "独立证据簇"):
            self.assertIn(token, v5)
        self.assertEqual(sft_system_prompt_v5(tax), v5)  # deterministic

    def test_protocol_metadata(self):
        meta = protocol_metadata()
        self.assertEqual(meta["protocol_version"], PROTOCOL_VERSION)
        self.assertEqual(meta["converter_sha256"], converter_sha256())
        self.assertEqual(len(meta["converter_sha256"]), 64)


@unittest.skipUnless((_SPLITS / "train.jsonl").exists(), "ds/splits not downloaded")
class FullSplitRoundTripTest(unittest.TestCase):
    """Lossless round-trip over every real V4.3 sample (2507)."""

    def test_all_splits(self):
        n = 0
        for split in ("train", "validation", "test", "challenge_test"):
            with (_SPLITS / f"{split}.jsonl").open(encoding="utf-8") as f:
                lines = list(enumerate(f, 1))
            for line_no, line in lines:
                row = json.loads(line)
                if "messages" in row:
                    mi = json.loads(row["messages"][-2]["content"])
                    gl = json.loads(row["messages"][-1]["content"])
                else:
                    mi, gl = row["model_input"], row["gold_label"]
                ctx = f"{split}:{line_no}"
                with self.subTest(sample=ctx):
                    compact = compress_input(mi)
                    back = decompress_input(compact)
                    expect = {k: v for k, v in mi.items() if k not in ("sample_id", "task")}
                    self.assertEqual(back, expect, ctx)
                    derived = derive_output(gl, mi)
                    restored = restore_output(derived, mi)
                    self.assertEqual(restored, _canonical(gl), ctx)
                n += 1
        self.assertGreaterEqual(n, 2507)


if __name__ == "__main__":
    unittest.main()