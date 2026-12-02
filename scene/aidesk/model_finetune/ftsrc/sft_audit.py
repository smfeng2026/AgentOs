"""Pre-training SFT data audit.

The release gate validates samples, but category coverage alone does not guarantee that every
category-purpose pair used by holdout data is learnable from training data. This module audits
that contract without reading holdout inputs into training.
"""
import json
from collections import Counter
from pathlib import Path


SPLITS = ("train", "validation", "test", "challenge_test")


def _read_jsonl(path):
    return [json.loads(line) for line in Path(path).read_text(encoding="utf-8").splitlines() if line.strip()]


def _target(row):
    if row.get("messages"):
        return json.loads(row["messages"][-1]["content"])
    return row.get("gold_label") or {}


def _split_audit(rows, taxonomy, split):
    pairs = Counter()
    invalid = []
    n_intents = 0
    unknown = 0
    for row_no, row in enumerate(rows, 1):
        try:
            intents = _target(row).get("intents", [])
        except Exception as exc:  # noqa: BLE001
            invalid.append({"row": row_no, "error": f"invalid target JSON: {exc}"})
            continue
        for intent in intents:
            if not isinstance(intent, dict):
                invalid.append({"row": row_no, "error": "intent is not an object"})
                continue
            category, purpose = intent.get("category"), intent.get("purpose")
            pairs[(category, purpose)] += 1
            n_intents += 1
            unknown += int(purpose == "unknown")
            if not taxonomy.valid_category(category) or not taxonomy.valid_purpose(category, purpose):
                invalid.append({"row": row_no, "category": category, "purpose": purpose})
    return {
        "rows": len(rows),
        "intents": n_intents,
        "unknown": unknown,
        "unknown_rate": round(unknown / n_intents, 4) if n_intents else None,
        "pairs": pairs,
        "invalid": invalid,
    }


def audit_sft_splits(train_path, validation_path, holdout_paths, taxonomy, min_support=30):
    """Return serialisable coverage/validity metrics and pre-training errors/warnings."""
    paths = {"train": train_path, "validation": validation_path}
    for path in holdout_paths:
        name = Path(path).stem
        if name not in ("test", "challenge_test"):
            raise ValueError(f"holdout file must be test.jsonl or challenge_test.jsonl: {path}")
        paths[name] = path
    audits = {name: _split_audit(_read_jsonl(path), taxonomy, name)
              for name, path in paths.items() if Path(path).exists()}
    train_pairs = audits.get("train", {}).get("pairs", Counter())
    holdout_pairs = Counter()
    for name in ("test", "challenge_test"):
        holdout_pairs.update(audits.get(name, {}).get("pairs", Counter()))

    missing = []
    rare = []
    for (category, purpose), count in sorted(holdout_pairs.items()):
        support = train_pairs.get((category, purpose), 0)
        entry = {"category": category, "purpose": purpose, "train_support": support,
                 "holdout_support": count}
        if support == 0:
            missing.append(entry)
        elif support < min_support:
            rare.append(entry)

    errors = []
    for name, audit in audits.items():
        if audit["invalid"]:
            errors.append(f"{name}: {len(audit['invalid'])} invalid category-purpose entries")
    if missing:
        errors.append(
            f"{len(missing)} holdout category-purpose pairs have zero training support; "
            "add non-holdout training groups or use an explicit generalisation override"
        )

    warnings = [f"{len(rare)} holdout category-purpose pairs have <{min_support} training examples"] if rare else []
    train_unknown = audits.get("train", {}).get("unknown_rate")
    if train_unknown is not None:
        for name, audit in audits.items():
            rate = audit["unknown_rate"]
            if name != "train" and rate is not None and abs(rate - train_unknown) > 0.10:
                warnings.append(
                    f"unknown purpose rate mismatch: train={train_unknown:.1%}, {name}={rate:.1%}"
                )

    affected_missing = sum(x["holdout_support"] for x in missing)
    affected_rare = sum(x["holdout_support"] for x in rare)
    return {
        "min_train_support": min_support,
        "splits": {
            name: {k: (dict({f"{c}:{p}": n for (c, p), n in sorted(v.items())}) if k == "pairs" else v)
                   for k, v in audit.items()}
            for name, audit in audits.items()
        },
        "holdout_intents": sum(holdout_pairs.values()),
        "missing_train_pairs": missing,
        "rare_train_pairs": rare,
        "holdout_affected_by_missing_pairs": affected_missing,
        "holdout_affected_by_rare_pairs": affected_rare,
        "errors": errors,
        "warnings": warnings,
        "ok": not errors,
    }
