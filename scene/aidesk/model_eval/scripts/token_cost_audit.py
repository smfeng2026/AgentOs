#!/usr/bin/env python3
"""Token-cost audit for the protocol optimization decision (2026-12-04).

Measures, with the deployed model's own tokenizer:
  1. baseline: system prompt / user input / gold output tokens + output section breakdown
  2. protocol prototypes: V1 short-key JSON, V2 pipe ECF, derived output JSON, ICF text

Used to produce docs/输入输出协议优化方案.md. Read-only; writes nothing.

Run:
  cd scene/aidesk
  model_finetune/.venv-train/bin/python model_eval/scripts/token_cost_audit.py \
      [--split 6h_cross_app_intent/ds/splits/test.jsonl]
"""
from __future__ import annotations

import argparse
import collections
import json
import os
import statistics
import sys

_AIDESK = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(_AIDESK, "6h_cross_app_intent"))

from transformers import AutoTokenizer  # noqa: E402
from src.labeling_policy import sft_system_prompt, sft_system_prompt_v5  # noqa: E402
from src.taxonomy import Taxonomy  # noqa: E402
from src.compact_protocol import compress_input, derive_output  # noqa: E402

TOKENIZER = os.path.join(_AIDESK, "model_store/derived/qwen3-0.6b__v4.3__merged__bf16")

# Conservative short-key dict for frequent content keys (lossless, reversible).
KEYMAP = {
    "departure_city": "dep", "destination_city": "dst", "departure_date": "ddate",
    "return_date": "rdate", "message_summary": "msg", "contact_name": "who",
    "group_name": "grp", "duration_minutes": "min", "compare_dimension": "dim",
    "transport_mode": "mode", "temperature_range": "temp", "price_range": "price",
    "document_name": "doc", "event_title": "title", "start_time": "st", "end_time": "et",
    "order_status": "ostat", "conversation_type": "ctype", "chat_type": "ctype",
    "reply_status": "rstat", "product_name": "item", "restaurant_name": "shop",
    "shop_name": "shop", "course_name": "course", "video_title": "video",
}
REL = {"supporting": "s", "related_interest": "r", "contradicting": "c", "unrelated": "u"}


def cj(o):
    return json.dumps(o, ensure_ascii=False, separators=(",", ":"))


def hhmm(ts):
    return ts[11:16]


def v1_input(mi):
    """V1: compact JSON, short keys, HH:MM, app without _app suffix, drop empty fields."""
    apps = {e["app"]: e["app"].replace("_app", "") for e in mi["events"]}
    evs = [{"id": e["event_id"], "t": hhmm(e["timestamp"]), "app": apps[e["app"]],
            "act": e["action"], "c": e.get("content", {})} for e in mi["events"]]
    o = {"win": hhmm(mi["window"]["start"]) + "-" + hhmm(mi["window"]["end"]), "ev": evs}
    if mi.get("history_intents"):
        o["hist"] = mi["history_intents"]
    return cj(o)


def pipe_input(mi, short_keys=False):
    """V2: pipe ECF, content as k=v pairs."""
    lines = ["W:" + hhmm(mi["window"]["start"]) + "-" + hhmm(mi["window"]["end"])]
    if mi.get("history_intents"):
        lines.append("H:" + cj(mi["history_intents"]))
    for e in mi["events"]:
        c = e.get("content", {})
        kv = ";".join(f"{KEYMAP.get(k, k) if short_keys else k}={v}" for k, v in c.items())
        lines.append(f'{e["event_id"]}|{hhmm(e["timestamp"])}|{e["app"].replace("_app", "")}|{e["action"]}|{kv}')
    return "\n".join(lines)


def derived_json_output(gl):
    """Derived output: drop id_lists/event_labels/unrelated/global; one grouped rel map."""
    ints = [{k: v for k, v in it.items()
             if k not in ("supporting_event_ids", "related_interest_event_ids", "contradicting_event_ids")}
            for it in gl["intents"]]
    rel = collections.defaultdict(lambda: collections.defaultdict(list))
    for lab in gl["event_labels"]:
        if lab["relation"] != "unrelated":
            for i in lab["intent_ids"]:
                rel[i][REL[lab["relation"]]].append(lab["event_id"])
    return cj({"intents": ints, "rel": {k: dict(v) for k, v in rel.items()}})


def icf_output(gl):
    """V3 output: ICF line protocol (facts keep text + source ids)."""
    lines = []
    for it in gl["intents"]:
        lines.append("|".join(["I", it["intent_id"], it["category"], it["purpose"],
                               it["status"], it["confidence_level"], it["intent_name"]]))
        for kind, tag in (("confirmed_facts", "c"), ("inferred_facts", "i")):
            for f in it.get(kind, []):
                lines.append(f'F|{it["intent_id"]}|{tag}|{",".join(f["source_event_ids"])}|{f["fact"]}')
        if it.get("unknown_information"):
            lines.append(f'U|{it["intent_id"]}|' + ";".join(it["unknown_information"]))
        for cf in it.get("conflicts", []):
            lines.append(f'X|{it["intent_id"]}|' + cj(cf))
    for it in gl["intents"]:
        g = collections.defaultdict(list)
        for lab in gl["event_labels"]:
            if it["intent_id"] in lab.get("intent_ids", []) and lab["relation"] != "unrelated":
                g[REL[lab["relation"]]].append(lab["event_id"])
        lines.append(f'L|{it["intent_id"]}|' + "|".join(f'{k}:{",".join(v)}' for k, v in g.items()))
    return "\n".join(lines)


def show(name, xs):
    if xs:
        print(f"{name:28s} mean={statistics.mean(xs):7.1f} median={statistics.median(xs):7.1f} "
              f"min={min(xs):6d} max={max(xs):6d}")


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--split", default=os.path.join(_AIDESK, "6h_cross_app_intent/ds/splits/test.jsonl"))
    p.add_argument("--tokenizer", default=TOKENIZER)
    args = p.parse_args()

    tok = AutoTokenizer.from_pretrained(args.tokenizer)

    def nt(s):
        return len(tok(s, add_special_tokens=False).input_ids)

    sp = sft_system_prompt(Taxonomy.load())
    n_sp = nt(sp)
    print(f"system_prompt tokens: {n_sp}  chars: {len(sp)}")

    rows = [json.loads(l) for l in open(args.split, encoding="utf-8")]
    # support both messages-style (train) and model_input/gold_label-style (test) rows
    samples = []
    for r in rows:
        if "messages" in r:
            mi = json.loads([m for m in r["messages"] if m["role"] == "user"][0]["content"])
            gl = json.loads([m for m in r["messages"] if m["role"] == "assistant"][0]["content"])
        else:
            mi, gl = r["model_input"], r["gold_label"]
        samples.append((mi, gl))

    res = collections.defaultdict(list)
    sec = collections.defaultdict(list)
    sub = collections.defaultdict(list)
    n_ev, n_int = [], []
    for mi, gl in samples:
        n_ev.append(len(mi["events"]))
        n_int.append(len(gl["intents"]))
        res["in_A_baseline"].append(nt(cj(mi)))
        res["in_B_shortjson"].append(nt(v1_input(mi)))
        res["in_C_pipe_kv"].append(nt(pipe_input(mi)))
        res["in_D_pipe_shortkv"].append(nt(pipe_input(mi, True)))
        res["out_A_baseline"].append(nt(cj(gl)))
        res["out_B_derivedjson"].append(nt(derived_json_output(gl)))
        res["out_C_icf"].append(nt(icf_output(gl)))
        for k in ("intents", "event_labels", "unrelated_event_ids", "global_observations"):
            if k in gl:
                sec[k].append(nt(cj({k: gl[k]})))
        for it in gl["intents"]:
            sub["id_lists"].append(nt(cj({k: it.get(k, []) for k in
                                        ("supporting_event_ids", "related_interest_event_ids", "contradicting_event_ids")})))
            sub["facts"].append(nt(cj({k: it.get(k, []) for k in ("confirmed_facts", "inferred_facts")})))
            sub["meta"].append(nt(cj({k: it.get(k) for k in
                                      ("intent_id", "intent_name", "category", "purpose", "status", "confidence_level")})))
            sub["unknown_conflicts"].append(nt(cj({k: it.get(k, []) for k in ("unknown_information", "conflicts")})))

    print(f"\nN={len(samples)}")
    show("events per sample", n_ev)
    show("intents per sample", n_int)
    print("\n-- protocol token costs --")
    for k, v in res.items():
        show(k, v)
    print("\n-- baseline output sections (per sample) --")
    for k, v in sec.items():
        show(k, v)
    print("\n-- baseline per-intent subsections --")
    for k, v in sub.items():
        show(k, v)

    sp_short = nt("你是端侧跨App意图推理模型。输入为6小时窗口行为事件，输出紧凑JSON：intents(元信息+事实+未知+冲突)与rel(按意图分组的事件关系s/r/c，无关不输出)。只输出JSON。")
    print(f"\nsystem full={n_sp} short≈{sp_short}")

    # Real V5 implementation (src/compact_protocol.py + prompts/sft_system_v5.txt):
    # lossless seconds preserved, full closed-vocabulary contract in the short system.
    sp_v5 = nt(sft_system_prompt_v5(Taxonomy.load()))
    in_v5 = [nt(cj(compress_input(mi))) for mi, _ in samples]
    out_v5 = [nt(cj(derive_output(gl, mi))) for mi, gl in samples]
    print(f"\n-- REAL V5 (implemented protocol) --")
    show("system_v5", [sp_v5])
    show("in_V5_compact", in_v5)
    show("out_V5_derived", out_v5)
    pre_v5, dec_v5 = sp_v5 + statistics.mean(in_v5), statistics.mean(out_v5)
    print(f"{'V5 real':24s} prefill={pre_v5:6.0f}tok decode={dec_v5:6.0f}tok | "
          f"x86≈{pre_v5 / 300 + dec_v5 / 75:5.1f}s mobile≈{pre_v5 / 120 + dec_v5 / 30:5.1f}s")

    print("\n-- end-to-end estimates (x86: prefill 300 tok/s, decode 75 tok/s;"
          " mobile: prefill 120 tok/s, decode 30 tok/s) --")
    for name, i, o, syslen in [("baseline", "in_A_baseline", "out_A_baseline", n_sp),
                               ("V1 shortjson+derived", "in_B_shortjson", "out_B_derivedjson", sp_short),
                               ("V3 pipe+ICF", "in_D_pipe_shortkv", "out_C_icf", sp_short)]:
        pre = syslen + statistics.mean(res[i])
        dec = statistics.mean(res[o])
        print(f"{name:24s} prefill={pre:6.0f}tok decode={dec:6.0f}tok | "
              f"x86≈{pre / 300 + dec / 75:5.1f}s mobile≈{pre / 120 + dec / 30:5.1f}s")
    return 0


if __name__ == "__main__":
    sys.exit(main())