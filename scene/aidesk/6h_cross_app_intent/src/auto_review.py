"""Auto-review agent for generated samples.

Policy (mirrors docs/数据集设计.md §6.5, "不用 LLM 全权批准"):

1. Hard program gates re-run validate_final / surface-alignment / taxonomy checks.
2. A deterministic risk score folds reviewer flags and blind-adjudication disagreement.
3. train samples that pass gates and stay under the risk threshold may be auto-approved.
4. validation / test / challenge samples always go to human review.
5. A deterministic sample-rate carve-out stays human for calibration.
6. Broken or failed samples go to regeneration, never to auto-approval.

Default mode is a read-only dry run. `--apply` writes approvals through the normal
manifest API with `by=auto-review-v1` and a structured note, so every decision is
auditable from data/manifests.

The optional LLM stage is intentionally advisory-only: ``llm_assist`` may add a
`needs_human` vote, but it can never override a failed hard gate.
"""
from __future__ import annotations

import argparse
import collections
import glob
import hashlib
import json
import os
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

from src import manifest as manifest_store
from src.taxonomy import Taxonomy
from src.utils import ROOT, load_json, load_yaml, now_iso
from src.validators import validate_final

POLICY_VERSION = "auto-review-v1"
DECISIONS = ("auto_approve", "needs_human", "needs_regeneration")

# Manifest flags that materially increase risk.
RISK_FLAGS = {
    "reviewer_critical_issue": 3,
    "blind_low_agreement": 1,
    "blind_intent_count_mismatch": 1,
    "composition_deviation": 1,
    "reviewer_skipped": 0,
}


@dataclass
class Decision:
    sample_id: str
    run_id: str | None
    split: str
    decision: str
    risk: int
    reasons: list[str] = field(default_factory=list)
    checks: dict = field(default_factory=dict)
    status: str | None = None
    approval: str = "pending"

    def to_dict(self):
        return {
            "sample_id": self.sample_id,
            "run_id": self.run_id,
            "split": self.split,
            "decision": self.decision,
            "risk": self.risk,
            "reasons": self.reasons,
            "checks": self.checks,
            "status": self.status,
            "approval": self.approval,
            "policy": POLICY_VERSION,
        }


def _hash_rate(sample_id: str, percent: float, salt: str) -> bool:
    """Deterministic, stable calibration sampling (no RNG state)."""
    if percent <= 0:
        return False
    digest = hashlib.sha256(f"{salt}:{sample_id}".encode("utf-8")).hexdigest()
    return int(digest[:8], 16) % 10000 < int(percent * 100)


def _load_artefacts(m):
    paths = {k: (v or {}).get("path") for k, v in (m.get("artefacts") or {}).items()}
    required = ("model_input", "gold_label", "audit_report", "internal_labels")
    missing = [k for k in required if not paths.get(k)]
    if missing:
        return None, missing
    try:
        return {k: load_json(paths[k]) for k in required}, []
    except Exception as exc:  # noqa: BLE001
        return None, [f"artefact_load_failed:{type(exc).__name__}:{exc}"]


def _surface_check(audit, cfg):
    """Return (errors, warnings) from the pre-computed surface-alignment audit."""
    surface = (audit or {}).get("surface_alignment") or {}
    errors = list(surface.get("errors") or [])
    warnings = list(surface.get("warnings") or [])
    cfg_noise = cfg.get("noise_generation") or {}
    stats = surface.get("stats") or {}
    paired = stats.get("paired_fraction")
    ratio = stats.get("median_length_ratio")
    min_paired = float(cfg_noise.get("min_paired_fraction", 0.0))
    min_ratio = float(cfg_noise.get("min_median_length_ratio", 0.0))
    max_ratio = float(cfg_noise.get("max_median_length_ratio", 99.0))
    if isinstance(paired, (int, float)) and paired < min_paired:
        errors.append(f"surface paired_fraction {paired:.3f} < {min_paired:.2f}")
    if isinstance(ratio, (int, float)) and not (min_ratio <= ratio <= max_ratio):
        errors.append(f"surface median_length_ratio {ratio:.3f} outside [{min_ratio:.2f}, {max_ratio:.2f}]")
    return errors, warnings


def _purpose_risks(gold, model_input):
    """Heuristics from the labeling policy: purpose needs direct evidence."""
    reasons = []
    support_actions = {}
    for e in (model_input or {}).get("events") or []:
        if isinstance(e, dict):
            support_actions[e.get("event_id")] = str(e.get("action") or "")
    positive_weak = ("search", "browse", "view", "compare", "collect", "read", "check", "watch", "play", "bookmark")
    for intent in (gold or {}).get("intents") or []:
        if not isinstance(intent, dict):
            continue
        iid = intent.get("intent_id")
        purpose = intent.get("purpose")
        supporting = [x for x in (intent.get("supporting_event_ids") or []) if isinstance(x, str)]
        related = [x for x in (intent.get("related_interest_event_ids") or []) if isinstance(x, str)]
        if purpose not in (None, "unknown") and not supporting:
            reasons.append(f"risk:purpose_without_supporting:{iid}")
        if purpose == "unknown" and supporting:
            reasons.append(f"risk:unknown_purpose_with_commit:{iid}")
        if purpose not in (None, "unknown") and related and not supporting:
            weak_only = all(support_actions.get(e, "").startswith(positive_weak) for e in related)
            if weak_only:
                reasons.append(f"risk:purpose_from_weak_signals_only:{iid}")
    # Cap noisy purpose heuristics so one sample cannot explode the score.
    return reasons[:3]


def assess_sample(m, taxonomy, cfg, *, include_eval=False, risk_threshold=2,
                  sample_rate=10.0, sample_salt="auto-review-v1", llm_assist=None):
    """Classify one manifest. Never mutates anything."""
    task = m.get("task") or {}
    sid = m.get("sample_id") or ""
    split = task.get("split") or "unassigned"
    approval = (m.get("approval") or {}).get("state", "pending")
    d = Decision(sample_id=sid, run_id=task.get("run_id"), split=split,
                 decision="needs_human", risk=0, status=m.get("status"), approval=approval)

    # --- hard gates -------------------------------------------------------------
    if m.get("run_state") != "completed" or m.get("decision") == "generation_failed":
        d.decision = "needs_regeneration"
        d.reasons.append("failed_run")
        d.checks["run_completed"] = False
        return d
    d.checks["run_completed"] = True

    if m.get("decision") not in ("accept", "revise_label"):
        d.decision = "needs_regeneration"
        d.reasons.append(f"bad_decision:{m.get('decision')}")
        d.checks["decision_ok"] = False
        return d
    d.checks["decision_ok"] = True

    artefacts, missing = _load_artefacts(m)
    if artefacts is None:
        d.decision = "needs_regeneration"
        d.reasons.extend(missing or ["missing_artefacts"])
        d.checks["artefacts"] = False
        return d
    d.checks["artefacts"] = True

    model_input = artefacts["model_input"]
    gold = artefacts["gold_label"]
    audit = artefacts["audit_report"]
    internal = artefacts["internal_labels"]

    target = int(cfg.get("unrelated_events", 15))
    validation = validate_final(
        model_input, gold, taxonomy,
        expected_total=int(cfg.get("total_events", 30)),
        min_unrelated=int(cfg.get("min_unrelated_events", 10)),
        max_unrelated=int(cfg.get("max_unrelated_events", 20)),
        target_unrelated=target,
        labeled=(internal or {}).get("events"),
    )
    # Trust neither side alone: merge manifest validation with the re-run.
    manifest_validation = m.get("validation") or {}
    errors = list(dict.fromkeys(list(validation.get("errors") or []) + list(manifest_validation.get("errors") or [])))
    warnings = list(dict.fromkeys(list(validation.get("warnings") or []) + list(manifest_validation.get("warnings") or [])))
    d.checks["validation_errors"] = len(errors)
    d.checks["validation_warnings"] = len(warnings)
    if errors:
        d.decision = "needs_regeneration"
        d.reasons.extend(f"validation:{e[:160]}" for e in errors[:5])
        return d

    surface_errors, surface_warnings = _surface_check(audit, cfg)
    d.checks["surface_errors"] = len(surface_errors)
    if surface_errors:
        d.decision = "needs_regeneration"
        d.reasons.extend(f"surface:{e[:160]}" for e in surface_errors[:5])
        return d

    # --- risk score -------------------------------------------------------------
    flags = set(m.get("flags") or [])
    for flag, weight in RISK_FLAGS.items():
        if flag in flags and weight:
            d.risk += weight
            d.reasons.append(f"flag:{flag}")

    for key in ("blind_relation_agreement", "preset_relation_agreement"):
        value = audit.get(key)
        if isinstance(value, (int, float)) and value < 0.60:
            d.risk += 1
            d.reasons.append(f"low_{key}:{value:.2f}")

    purpose_risks = _purpose_risks(gold, model_input)
    d.risk += len(purpose_risks)
    d.reasons.extend(purpose_risks)

    # A sample explicitly parked for human review is not auto-approvable.
    if m.get("status") == "NEEDS_HUMAN_REVIEW":
        d.risk += 2
        d.reasons.append("status:NEEDS_HUMAN_REVIEW")

    # --- policy routing ---------------------------------------------------------
    if split != "train" and not include_eval:
        d.decision = "needs_human"
        d.reasons.append(f"split:{split}_requires_human")
        return d

    # Smoke runs are for plumbing checks, never for training data.
    if "smoke" in str(d.run_id or "").lower():
        d.decision = "needs_human"
        d.reasons.append(f"run:{d.run_id}_is_smoke")
        return d

    if d.risk >= risk_threshold:
        d.decision = "needs_human"
        d.reasons.append(f"risk:{d.risk}>=threshold:{risk_threshold}")
        return d

    if _hash_rate(sid, sample_rate, sample_salt):
        d.decision = "needs_human"
        d.reasons.append(f"calibration_sample:{sample_rate}%")
        return d

    # Advisory LLM stage: may only add a human-review vote on ambiguous samples.
    if llm_assist is not None:
        verdict = llm_assist(sid, model_input, gold, audit)
        if verdict is not None:
            d.checks["llm"] = verdict
            if not verdict.get("approve", False):
                d.decision = "needs_human"
                d.reasons.append("llm:advisory_reject")
                return d

    d.decision = "auto_approve"
    d.reasons.append(f"gates_passed:risk={d.risk}")
    return d


# ---------------------------------------------------------------------------
# reporting / application
# ---------------------------------------------------------------------------

def _select_manifests(run_ids=None, states="pending", include_reviewed=False):
    rows = []
    for m in manifest_store.list_manifests():
        task = m.get("task") or {}
        if run_ids and task.get("run_id") not in run_ids:
            continue
        approval = (m.get("approval") or {}).get("state", "pending")
        if not include_reviewed:
            if states == "pending" and approval != "pending":
                continue
            if states == "reviewed" and approval == "pending":
                continue
            if states not in ("all", "pending", "reviewed") and approval != states:
                continue
        rows.append(m)
    return rows


def _summarise(decisions, history=None):
    out = {
        "n": len(decisions),
        "by_decision": dict(collections.Counter(d.decision for d in decisions)),
        "by_split": {},
        "by_run": {},
        "by_template": {},
        "by_reason": dict(collections.Counter(
            r.split(":")[0] + (":" + r.split(":")[1] if r.startswith(("flag", "split", "status")) else "")
            for d in decisions for r in d.reasons
        ).most_common(20)),
    }
    for key, attr in (("by_split", "split"), ("by_run", "run_id")):
        agg = collections.defaultdict(collections.Counter)
        for d in decisions:
            agg[getattr(d, attr) or "unknown"][d.decision] += 1
        out[key] = {k: dict(v) for k, v in sorted(agg.items())}
    if history:
        out["history"] = history
    return out


def compare_with_human(decisions):
    """Calibration against existing approval states (only meaningful on reviewed rows)."""
    reviewed = [d for d in decisions if d.approval in ("approved", "rejected")]
    if not reviewed:
        return {}
    approved = [d for d in reviewed if d.approval == "approved"]
    rejected = [d for d in reviewed if d.approval == "rejected"]
    auto = [d for d in reviewed if d.decision == "auto_approve"]
    return {
        "reviewed": len(reviewed),
        "human_approved": len(approved),
        "human_rejected": len(rejected),
        "auto_approved": len(auto),
        "auto_approve_precision": round(
            sum(1 for d in auto if d.approval == "approved") / len(auto), 4) if auto else None,
        "auto_approve_coverage_of_human_approved": round(
            sum(1 for d in approved if d.decision == "auto_approve") / len(approved), 4) if approved else None,
        "human_approved_flagged_for_human": sum(1 for d in approved if d.decision == "needs_human"),
        "human_rejected_flagged_for_regeneration": sum(1 for d in rejected if d.decision == "needs_regeneration"),
        "human_rejected_would_auto_approve": [d.sample_id for d in rejected if d.decision == "auto_approve"][:20],
    }


def render_report(summary, decisions, calibration=None, applied=None):
    lines = [f"# Auto-review report · {POLICY_VERSION}", "",
             f"- 生成时间：{now_iso()}",
             f"- 样本数：{summary['n']}",
             f"- 决策：{summary['by_decision']}", ""]
    if calibration:
        lines += ["## 与人工审批对照（校准）", "",
                  f"- 已审样本：{calibration['reviewed']}（人工通过 {calibration['human_approved']} / 拒绝 {calibration['human_rejected']}）",
                  f"- 自动批准：{calibration['auto_approved']}；**auto-approve 精确率：{calibration['auto_approve_precision']}**",
                  f"- 覆盖人工通过样本：{calibration['auto_approve_coverage_of_human_approved']}",
                  f"- 人工通过但被判需人工：{calibration['human_approved_flagged_for_human']}",
                  f"- 人工拒绝且被判需重建：{calibration['human_rejected_flagged_for_regeneration']}",
                  f"- **被误自动批准的人工拒绝样本**：{calibration['human_rejected_would_auto_approve']}", ""]
    if applied:
        lines += ["## 已写入审批", "", f"- {applied}", ""]
    lines += ["## 决策分布", ""]
    for key in ("by_split", "by_run"):
        lines += [f"### {key}", "", "| 分组 | auto_approve | needs_human | needs_regeneration |", "|---|---|---|---|"]
        for name, counts in summary[key].items():
            lines.append(f"| {name} | {counts.get('auto_approve',0)} | {counts.get('needs_human',0)} | "
                         f"{counts.get('needs_regeneration',0)} |")
        lines.append("")
    lines += ["## 高频原因", ""]
    for reason, n in summary["by_reason"].items():
        lines.append(f"- `{reason}`：{n}")
    lines += ["", "## 需要人工 / 重建的样本（前 100）", "",
              "| sample_id | split | decision | risk | reasons |", "|---|---|---|---|---|"]
    shown = 0
    for d in decisions:
        if d.decision == "auto_approve":
            continue
        lines.append(f"| {d.sample_id} | {d.split} | {d.decision} | {d.risk} | {'; '.join(d.reasons)[:300]} |")
        shown += 1
        if shown >= 100:
            break
    return "\n".join(lines) + "\n"


def apply_decisions(decisions, *, reject_broken=False, by=POLICY_VERSION, dry_run=True):
    applied = {"approved": 0, "rejected": 0}
    for d in decisions:
        if d.approval != "pending":
            continue
        if d.decision == "auto_approve":
            note = f"{POLICY_VERSION}: auto_approve; risk={d.risk}; reasons={'; '.join(d.reasons)[:400]}"
            if not dry_run:
                manifest_store.set_approval(d.sample_id, "approved", by, note=note)
            applied["approved"] += 1
        elif d.decision == "needs_regeneration" and reject_broken:
            note = f"{POLICY_VERSION}: needs_regeneration; reasons={'; '.join(d.reasons)[:400]}"
            if not dry_run:
                manifest_store.set_approval(d.sample_id, "rejected", by, note=note)
            applied["rejected"] += 1
    return applied


def run(run_ids=None, states="pending", include_reviewed=False, include_eval=False,
        risk_threshold=2, sample_rate=10.0, apply=False, reject_broken=False,
        compare=False, out_dir=None, taxonomy_path="config/label_taxonomy.yaml",
        config_path="config/dataset_config.yaml", limit=None):
    taxonomy = Taxonomy.load(taxonomy_path)
    cfg = load_yaml(config_path)
    manifests = _select_manifests(run_ids, states, include_reviewed)
    if limit:
        manifests = manifests[:limit]
    decisions = [
        assess_sample(m, taxonomy, cfg, include_eval=include_eval,
                      risk_threshold=risk_threshold, sample_rate=sample_rate)
        for m in manifests
    ]
    calibration = compare_with_human(decisions) if compare else None
    summary = _summarise(decisions, calibration)
    applied = apply_decisions(decisions, reject_broken=reject_broken, dry_run=not apply)
    out = Path(out_dir) if out_dir else ROOT / "data" / "auto_review" / time.strftime("%Y%m%dT%H%M%S")
    out.mkdir(parents=True, exist_ok=True)
    with (out / "decisions.jsonl").open("w", encoding="utf-8") as f:
        for d in decisions:
            f.write(json.dumps(d.to_dict(), ensure_ascii=False) + "\n")
    (out / "summary.json").write_text(json.dumps(
        {"generated_at": now_iso(), "policy": POLICY_VERSION, "summary": summary,
         "applied": applied, "mode": "apply" if apply else "dry_run"}, ensure_ascii=False, indent=2),
        encoding="utf-8")
    (out / "REPORT.md").write_text(
        render_report(summary, decisions, calibration, applied if apply else None), encoding="utf-8")
    return summary, decisions, applied, out


def main(argv=None):
    p = argparse.ArgumentParser(description="Program-gate auto review for generated samples")
    p.add_argument("--run-id", action="append", help="only these run ids (repeatable)")
    p.add_argument("--states", default="pending", choices=["pending", "reviewed", "approved", "rejected", "all"])
    p.add_argument("--include-reviewed", action="store_true", help="assess already approved/rejected rows too")
    p.add_argument("--include-eval", action="store_true", help="allow auto-approve on validation/test/challenge")
    p.add_argument("--risk-threshold", type=int, default=2)
    p.add_argument("--sample-rate", type=float, default=10.0, help="deterministic human calibration rate (%%)")
    p.add_argument("--limit", type=int, default=None)
    p.add_argument("--apply", action="store_true", help="write approvals/rejections to manifests")
    p.add_argument("--reject-broken", action="store_true", help="with --apply, reject needs_regeneration samples")
    p.add_argument("--compare", action="store_true", help="compare decisions with existing human approvals")
    p.add_argument("--out", default=None)
    p.add_argument("--taxonomy", default="config/label_taxonomy.yaml")
    p.add_argument("--config", default="config/dataset_config.yaml")
    args = p.parse_args(argv)

    summary, decisions, applied, out = run(
        run_ids=args.run_id or None, states=args.states, include_reviewed=args.include_reviewed,
        include_eval=args.include_eval, risk_threshold=args.risk_threshold,
        sample_rate=args.sample_rate, apply=args.apply, reject_broken=args.reject_broken,
        compare=args.compare, out_dir=args.out, taxonomy_path=args.taxonomy,
        config_path=args.config, limit=args.limit,
    )
    print(f"mode={'apply' if args.apply else 'dry_run'} out={out}")
    print(json.dumps(summary["by_decision"], ensure_ascii=False))
    if "history" in summary and summary["history"]:
        print("calibration:", json.dumps(summary["history"], ensure_ascii=False))
    print("applied:", json.dumps(applied, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
