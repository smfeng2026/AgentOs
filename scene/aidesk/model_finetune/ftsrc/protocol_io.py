"""Shared V4/V5 protocol handling for the predict_* scripts.

Single source of truth lives in 6h_cross_app_intent/src/compact_protocol.py (data factory);
this module only wires it into inference: prompt building, artifact protocol guard and
lossless restoration before taxonomy repair / evaluation.
"""
from __future__ import annotations

import json
import os
import sys

_FT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(_FT_ROOT), "6h_cross_app_intent"))

from src.compact_protocol import (  # noqa: E402
    ProtocolError, compress_input, converter_sha256, enforce_evidence_action_rules, restore_output,
)
from src.labeling_policy import sft_system_prompt, sft_system_prompt_v5  # noqa: E402

PROTOCOLS = ("v4", "v5")
# v5 cap 800: gold max ~650 tok. Raising the cap does NOT fix Pocket's fact-level
# repetition loops (verified 2026-12-07: identical failures at 800 and 1200, loops just
# run longer) — it only wastes decode time. Loops are handled by repetition_penalty.
DEFAULT_MAX_NEW_TOKENS = {"v4": 1600, "v5": 800}


def compact_json(obj) -> str:
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"))


def system_prompt_for(taxonomy, protocol: str) -> str:
    if protocol == "v5":
        return sft_system_prompt_v5(taxonomy)
    return sft_system_prompt(taxonomy)


def user_content_for(model_input: dict, protocol: str) -> str:
    if protocol == "v5":
        return compact_json(compress_input(model_input))
    return compact_json(model_input)


def check_protocol_guard(model_dir: str, protocol: str) -> None:
    """Refuse to run when the artifact's protocol family differs from the requested one.

    Artifacts trained with V5 carry protocol.json (written by train_sft.py and copied
    through the export chain). Absent file = legacy V4 artifact. The stored version is
    full ("v5.0"); the CLI selects the family ("v5"). A converter-sha drift within the
    same family is warned about, not blocked (wire format must stay round-trip compatible).
    """
    path = os.path.join(model_dir, "protocol.json")
    found_full, meta = "v4", {}
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            meta = json.load(f)
        found_full = meta.get("protocol_version", "v4")
    if found_full.split(".")[0] != protocol:
        raise SystemExit(
            f"protocol mismatch: artifact {model_dir} is {found_full}, --protocol {protocol} requested. "
            "Use the matching flag or the matching artifact; do not mix protocols."
        )
    stored_sha = meta.get("converter_sha256")
    if protocol == "v5" and stored_sha and stored_sha != converter_sha256():
        print(f"[protocol] WARNING: converter changed since training ({stored_sha[:12]} -> "
              f"{converter_sha256()[:12]}); verify round-trip compatibility or retrain.", flush=True)


def finalize_record(sample_id: str, obj, text: str, model_input: dict, protocol: str,
                    taxonomy, no_taxonomy_repair: bool = False):
    """Turn a parsed model reply into an evaluator-compatible record.

    Returns (record, json_ok, purpose_fallback_count). V5 replies are restored to full
    business JSON first; restoration failures count as format errors (zero repair).
    """
    if obj is None:
        return {"sample_id": sample_id, "raw": text}, False, 0
    extra = {}
    if protocol == "v5":
        derived = obj
        norm_stats: dict = {}
        try:
            obj = restore_output(derived, model_input, stats=norm_stats)
        except ProtocolError as exc:
            return {"sample_id": sample_id, "raw": text, "protocol_error": str(exc)}, False, 0
        extra["protocol_raw"] = derived
        n_norm = (norm_stats.get("dup_removed", 0) + norm_stats.get("multi_relation_resolved", 0)
                  + norm_stats.get("extra_top_level_rel_ignored", 0))
        if n_norm:
            extra["protocol_normalize_count"] = n_norm
            extra["protocol_normalize_stats"] = norm_stats
    # Audited business-rule repair (both protocols): demote never-decisive actions.
    raw_obj = obj
    obj, n_demoted = enforce_evidence_action_rules(obj, model_input)
    if n_demoted:
        extra["evidence_rule_demotions"] = n_demoted
    if no_taxonomy_repair:
        repaired, fallback = obj, 0
    else:
        repaired, stats = taxonomy.repair_prediction(obj)
        fallback = stats["purpose_fallback_count"]
    rec = {"sample_id": sample_id, "prediction": repaired, "prediction_raw": raw_obj,
           "purpose_fallback_count": fallback, **extra}
    return rec, True, fallback