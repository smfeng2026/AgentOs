"""V5 compact protocol (V1.5) — lossless converters between business JSON and model-side views.

Ownership: data factory. The protocol is a data contract shared by training preprocessing
(train_sft.py), server inference (predict_*.py), evaluation restoration and the device port.
See docs/输入输出协议优化方案.md for the decision and measured token costs.

Input view (business model_input -> compact):
    {"win": "2026-12-03 18:20-00:20+08:00",
     "ev": [{"id": "e001", "t": "19:14:11", "app": "mail", "act": "search", "c": {...}}],
     "hist": [...]}                      # hist only when history_intents non-empty
    - win: start date anchor + start/end clock + tz offset; end carries "+1d" when it
      falls on the next day. Clock keeps seconds only when non-zero (HH:MM vs HH:MM:SS).
    - event t: clock relative to the window start date; "+Nd" suffix for day offset N>0.
    - app: "_app" suffix stripped (dataset invariant: every app ends with "_app").
    - sample_id / task / duration_hours are envelope metadata, not model input.

Output view (gold business JSON -> derived), protocol v5.1:
    {"intents": [{intent_id, intent_name, category, purpose, status, confidence_level,
                  rel: {s: [...], r: [...], c: [...]},
                  confirmed_facts: [{fact, src}], inferred_facts: [{fact, src}],
                  unknown_information?, conflicts?}]}
    - rel groups event ids per intent by relation (s=supporting, r=related_interest,
      c=contradicting); unrelated events are the complement and never emitted.
    - rel lives INSIDE each intent and precedes facts: evidence is enumerated while the
      intent is being formed (mirrors V4 generation order; v5.0's deferred top-level rel
      correlated with heavier multi-intent merging on challenge).
    - rel lists are taken from the intent id lists verbatim (order preserved).
    - empty list fields are omitted; restore fills them back.

Restoration (derived + original model_input -> full business JSON) is lossless and
audited: invalid references / missing fields raise ProtocolError (counted as format
failures, same contract as the runtime schema guard). Two redundancy normalizations are
applied deterministically and counted via the optional `stats` dict (never silent):
    - duplicate ids within a rel list -> first occurrence kept;
    - event listed in several relation groups of the SAME intent -> strongest relation
      wins (s > c > r), weaker memberships dropped.
Cross-intent relation conflicts stay hard errors (not representable in the business schema).

Canonicalization (metrically invisible; evaluator compares sets):
    - event_labels.intent_ids is restored in intent declaration order. 3/2507 V4.3 gold
      labels list them reversed; the round-trip test normalizes that order on both sides.
"""
from __future__ import annotations

import hashlib
import re
from datetime import datetime, timedelta
from pathlib import Path

PROTOCOL_VERSION = "v5.1"

# relation name <-> compact code (unrelated is implicit: complement of rel membership)
REL_CODES = {"supporting": "s", "related_interest": "r", "contradicting": "c"}
CODE_REL = {v: k for k, v in REL_CODES.items()}

META_KEYS = ("intent_id", "intent_name", "category", "purpose", "status", "confidence_level")
_ID_LISTS = (("supporting_event_ids", "s"), ("related_interest_event_ids", "r"),
             ("contradicting_event_ids", "c"))

_TIME = r"\d{2}:\d{2}(?::\d{2})?"
_WIN_RE = re.compile(r"^(\d{4}-\d{2}-\d{2}) (" + _TIME + r")-(" + _TIME + r")(\+\d+d)?([+-]\d{2}:\d{2})$")
_T_RE = re.compile(r"^(" + _TIME + r")(\+\d+d)?$")
_TS_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$")


class ProtocolError(ValueError):
    """Invalid protocol payload or broken business-JSON invariant. Never repaired silently."""


# Audited business-rule repair layer (separate from the lossless restorer above).
# Actions that NEVER appear as gold supporting across all 2507 V4.3 samples (verified
# 2026-12-07). Dataset-derived from the template generator's action semantics; MUST be
# re-verified against real data before production use. Same audit mechanism as
# taxonomy.repair_prediction: deterministic, counted, never silent.
NEVER_SUPPORTING_ACTIONS = frozenset({
    "add_to_cart", "add_to_study_list", "apply_after_sale", "browse_category", "browse_content", "browse_document",
    "check_availability", "check_delivery", "check_guide", "check_history", "check_reminder", "check_result",
    "check_schedule", "collect_course", "comment", "comment_document", "compare", "compare_appointment_slots",
    "compare_courses", "compare_history", "compose_email", "create_checklist", "create_draft", "create_note",
    "delete_draft", "draft", "edit_note", "listen", "open_file", "play",
    "post", "practice", "practice_record", "read_article", "read_document", "receive_quote",
    "remove_from_cart", "save_document", "search", "search_room", "select_payment_method", "select_session",
    "settings", "setup_reminder", "start_mock_exam", "submit_version", "track", "update_address",
    "update_board", "update_cart", "update_content", "update_draft", "update_note", "update_task",
    "update_task_board", "update_training_plan", "upload_file", "upload_photo", "upload_photos", "verify_identity",
    "view_analysis", "view_appointment", "view_appointment_detail", "view_bill_detail", "view_bill_history", "view_branch_detail",
    "view_cart", "view_checklist", "view_contact", "view_course", "view_course_detail", "view_delivery_schedule",
    "view_detail", "view_doc", "view_doctor_schedule", "view_document", "view_draft", "view_gear_guide",
    "view_hotel", "view_inbox", "view_item", "view_menu", "view_note", "view_progress",
    "view_receipt", "view_recent", "view_refund_detail", "view_refund_policy", "view_refund_progress", "view_refund_status",
    "view_reminder", "view_requirements", "view_reviews", "view_room", "view_route", "view_seat_map",
    "view_sent", "view_slot", "view_task_board", "view_traffic", "view_train_detail", "view_training_plan",
    "view_visit_notice", "watch",
})


def enforce_evidence_action_rules(prediction: dict, model_input: dict):
    """Demote supporting events whose action can never be decisive (V4.3 policy).

    Audited repair (NOT part of the lossless restorer): moves demoted ids from
    supporting_event_ids to related_interest_event_ids in every intent and rewrites
    event_labels accordingly. Returns (prediction_copy, n_demoted).
    """
    import copy
    amap = {e["event_id"]: e["action"] for e in model_input["events"]}
    demoted = set()
    for it in prediction.get("intents", []):
        for eid in it.get("supporting_event_ids", []):
            if amap.get(eid) in NEVER_SUPPORTING_ACTIONS:
                demoted.add(eid)
    if not demoted:
        return prediction, 0
    out = copy.deepcopy(prediction)
    for it in out.get("intents", []):
        sup = [eid for eid in it.get("supporting_event_ids", []) if eid not in demoted]
        rel = list(it.get("related_interest_event_ids", []))
        for eid in it.get("supporting_event_ids", []):
            if eid in demoted and eid not in rel:
                rel.append(eid)
        it["supporting_event_ids"] = sup
        it["related_interest_event_ids"] = rel
    for lab in out.get("event_labels", []):
        if lab["event_id"] in demoted and lab["relation"] == "supporting":
            lab["relation"] = "related_interest"
    return out, len(demoted)


def converter_sha256() -> str:
    return hashlib.sha256(Path(__file__).read_bytes()).hexdigest()


def protocol_metadata() -> dict:
    """Lineage payload written to run configs / protocol.json next to artifacts."""
    return {"protocol_version": PROTOCOL_VERSION, "converter_sha256": converter_sha256()}


def _fmt_time(dt: datetime) -> str:
    return dt.strftime("%H:%M") if dt.second == 0 else dt.strftime("%H:%M:%S")


def _norm_time(s: str) -> str:
    return s + ":00" if len(s) == 5 else s


def _parse_ts(ts: str) -> datetime:
    if not _TS_RE.match(ts):
        raise ProtocolError(f"unsupported timestamp format: {ts!r}")
    return datetime.fromisoformat(ts)


# --------------------------------------------------------------------------- input view

def compress_input(model_input: dict) -> dict:
    """Business model_input JSON -> compact input view (lossless, see module docstring)."""
    start = _parse_ts(model_input["window"]["start"])
    end = _parse_ts(model_input["window"]["end"])
    tz = model_input["window"]["start"][19:]
    d0 = start.date()
    end_off = (end.date() - d0).days
    if end_off < 0:
        raise ProtocolError("window end precedes start date")
    win = (f"{d0.isoformat()} {_fmt_time(start)}-{_fmt_time(end)}"
           + (f"+{end_off}d" if end_off else "") + tz)
    evs = []
    for e in model_input["events"]:
        t = _parse_ts(e["timestamp"])
        off = (t.date() - d0).days
        if off < 0:
            raise ProtocolError(f"event {e['event_id']} precedes window start date")
        app = e["app"]
        if not app.endswith("_app"):
            raise ProtocolError(f"app {app!r} violates the '_app' suffix invariant")
        rec = {"id": e["event_id"], "t": _fmt_time(t) + (f"+{off}d" if off else ""),
               "app": app[:-4], "act": e["action"]}
        if e.get("content"):
            rec["c"] = e["content"]
        evs.append(rec)
    out = {"win": win, "ev": evs}
    if model_input.get("history_intents"):
        out["hist"] = model_input["history_intents"]
    return out


def decompress_input(compact: dict) -> dict:
    """Compact input view -> business model_input (without sample_id/task envelope).

    Used by round-trip tests and golden vectors; production inference never needs it.
    """
    m = _WIN_RE.match(compact["win"])
    if not m:
        raise ProtocolError(f"malformed win: {compact['win']!r}")
    date_s, start_s, end_s, end_off_s, tz = m.groups()
    d0 = datetime.fromisoformat(date_s).date()
    start = datetime.fromisoformat(f"{date_s}T{_norm_time(start_s)}{tz}")
    end_off = int(end_off_s[1:-1]) if end_off_s else 0
    end_date = d0 + timedelta(days=end_off)
    end = datetime.fromisoformat(f"{end_date.isoformat()}T{_norm_time(end_s)}{tz}")
    events = []
    for rec in compact["ev"]:
        tm = _T_RE.match(rec["t"])
        if not tm:
            raise ProtocolError(f"malformed event time: {rec['t']!r}")
        clock, off_s = tm.groups()
        off = int(off_s[1:-1]) if off_s else 0
        date = d0 + timedelta(days=off)
        events.append({
            "event_id": rec["id"],
            "timestamp": f"{date.isoformat()}T{_norm_time(clock)}{tz}",
            "app": rec["app"] + "_app",
            "action": rec["act"],
            "content": rec.get("c", {}),
        })
    return {
        "window": {"start": start.isoformat(), "end": end.isoformat(),
                   "duration_hours": (end - start).total_seconds() / 3600},
        "history_intents": compact.get("hist", []),
        "events": events,
    }


# -------------------------------------------------------------------------- output view

def derive_output(gold_label: dict, model_input: dict) -> dict:
    """Gold business JSON -> derived output view. Validates business invariants strictly."""
    ids = [e["event_id"] for e in model_input["events"]]
    idset = set(ids)
    labs = gold_label.get("event_labels", [])
    if [l["event_id"] for l in labs] != ids:
        raise ProtocolError("event_labels must cover input events exactly once, in input order")
    byid = {l["event_id"]: l for l in labs}
    intents = gold_label.get("intents", [])
    iids = [it["intent_id"] for it in intents]
    if len(set(iids)) != len(iids):
        raise ProtocolError("duplicate intent_id")

    rel = {}
    for it in intents:
        groups = {}
        for key, code in _ID_LISTS:
            lst = it.get(key, [])
            for eid in lst:
                if eid not in idset:
                    raise ProtocolError(f"{it['intent_id']}.{key} references unknown event {eid}")
                lab = byid[eid]
                if lab["relation"] != CODE_REL[code] or it["intent_id"] not in lab["intent_ids"]:
                    raise ProtocolError(f"event_labels inconsistent with {it['intent_id']}.{key} at {eid}")
            if lst:
                groups[code] = list(lst)
        if groups:
            rel[it["intent_id"]] = groups
    # reverse direction: every non-unrelated label membership must appear in rel
    for lab in labs:
        if lab["relation"] == "unrelated":
            if lab["intent_ids"]:
                raise ProtocolError(f"unrelated label {lab['event_id']} carries intent_ids")
            continue
        code = REL_CODES[lab["relation"]]
        for iid in lab["intent_ids"]:
            if iid not in rel or lab["event_id"] not in rel[iid].get(code, []):
                raise ProtocolError(f"label {lab['event_id']}:{iid} missing from intent id lists")

    out_intents = []
    for it in intents:
        o = {k: it[k] for k in META_KEYS}
        if it["intent_id"] in rel:
            o["rel"] = rel[it["intent_id"]]
        for key in ("confirmed_facts", "inferred_facts"):
            facts = []
            for f in it.get(key, []):
                src = f.get("source_event_ids", [])
                if not set(src) <= idset:
                    raise ProtocolError(f"fact in {it['intent_id']} references unknown event")
                facts.append({"fact": f["fact"], "src": list(src)})
            if facts:
                o[key] = facts
        if it.get("unknown_information"):
            o["unknown_information"] = it["unknown_information"]
        if it.get("conflicts"):
            o["conflicts"] = it["conflicts"]
        out_intents.append(o)
    return {"intents": out_intents}


def restore_output(derived: dict, model_input: dict, stats: dict | None = None) -> dict:
    """Derived output view + original model_input -> full business JSON.

    Lossless + audited: structural violations raise ProtocolError; list duplicates and
    same-intent multi-relation memberships are normalized deterministically and counted
    in `stats` ({"dup_removed": n, "multi_relation_resolved": n}) when provided.
    event_labels.intent_ids is emitted in intent declaration order (canonical).
    """
    if not isinstance(derived, dict):
        raise ProtocolError("output must be a JSON object")
    intents_in = derived.get("intents")
    if not isinstance(intents_in, list) or not intents_in:
        raise ProtocolError("intents must be a non-empty list")
    ids = [e["event_id"] for e in model_input["events"]]
    idset = set(ids)

    iids = []
    for it in intents_in:
        if not isinstance(it, dict):
            raise ProtocolError("intent must be an object")
        for k in META_KEYS:
            if k not in it:
                raise ProtocolError(f"intent missing field {k}")
        iids.append(it["intent_id"])
    if len(set(iids)) != len(iids):
        raise ProtocolError("duplicate intent_id")
    iidset = set(iids)

    if "rel" in derived:
        # Hybrid noise: model emitted per-intent rel AND a stray top-level rel.
        # Ignore the extra key (counted); pure v5.0 legacy output stays a hard error.
        if any(isinstance(it.get("rel"), dict) and it["rel"] for it in intents_in):
            if stats is not None:
                stats["extra_top_level_rel_ignored"] = stats.get("extra_top_level_rel_ignored", 0) + 1
        else:
            raise ProtocolError("v5.1 expects rel inside each intent, not top-level")
    rel_in = {}
    for it in intents_in:
        groups = it.get("rel", {})
        if not isinstance(groups, dict):
            raise ProtocolError(f"rel of {it['intent_id']} must be an object")
        rel_in[it["intent_id"]] = groups
    rel = {}
    if stats is not None:
        stats.setdefault("dup_removed", 0)
        stats.setdefault("multi_relation_resolved", 0)
    for iid, groups in rel_in.items():
        if iid not in iidset:
            raise ProtocolError(f"rel references unknown intent {iid}")
        if not isinstance(groups, dict):
            raise ProtocolError(f"rel[{iid}] must be an object")
        g = {}
        for code, lst in groups.items():
            if code not in CODE_REL:
                raise ProtocolError(f"unknown relation code {code!r}")
            if not isinstance(lst, list):
                raise ProtocolError(f"rel[{iid}].{code} must be a list")
            seen, dedup = set(), []
            for eid in lst:
                if eid not in idset:
                    raise ProtocolError(f"rel references unknown event {eid}")
                if eid in seen:
                    if stats is not None:
                        stats["dup_removed"] += 1
                    continue
                seen.add(eid)
                dedup.append(eid)
            g[code] = dedup
        # same-intent multi-relation membership: strongest relation wins (s > c > r)
        owner = {}
        for code in ("s", "c", "r"):
            for eid in list(g.get(code, [])):
                if eid in owner:
                    g[code].remove(eid)  # current code is weaker than owner[eid]
                    if stats is not None:
                        stats["multi_relation_resolved"] += 1
                else:
                    owner[eid] = code
        rel[iid] = {code: lst for code, lst in g.items() if lst}

    ev_rel, ev_intents = {}, {}
    for iid in iids:  # declaration order -> canonical intent_ids order
        for code, lst in rel.get(iid, {}).items():
            for eid in lst:
                if eid in ev_rel and ev_rel[eid] != code:
                    raise ProtocolError(f"event {eid} has conflicting relations across intents")
                ev_rel[eid] = code
                ev_intents.setdefault(eid, []).append(iid)

    intents_out = []
    for it in intents_in:
        iid = it["intent_id"]
        o = {k: it[k] for k in META_KEYS}
        g = rel.get(iid, {})
        for key, code in _ID_LISTS:
            o[key] = g.get(code, [])
        for key in ("confirmed_facts", "inferred_facts"):
            facts = []
            for f in it.get(key, []):
                if not isinstance(f, dict) or "fact" not in f:
                    raise ProtocolError(f"malformed fact in {iid}")
                src = f.get("src", [])
                if not isinstance(src, list) or not set(src) <= idset:
                    raise ProtocolError(f"fact src in {iid} references unknown event")
                facts.append({"fact": f["fact"], "source_event_ids": list(src)})
            o[key] = facts
        o["unknown_information"] = it.get("unknown_information", [])
        o["conflicts"] = it.get("conflicts", [])
        intents_out.append(o)

    labels, unrelated = [], []
    for eid in ids:
        if eid in ev_rel:
            labels.append({"event_id": eid, "relation": CODE_REL[ev_rel[eid]],
                           "intent_ids": ev_intents[eid]})
        else:
            labels.append({"event_id": eid, "relation": "unrelated", "intent_ids": []})
            unrelated.append(eid)
    return {
        "intents": intents_out,
        "event_labels": labels,
        "unrelated_event_ids": unrelated,
        "global_observations": {"intent_count": len(intents_out),
                                "unrelated_event_count": len(unrelated)},
    }