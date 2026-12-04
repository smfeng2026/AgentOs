#!/usr/bin/env python3
"""Cross-run metrics comparison using the canonical COMPARE_COLS (AGENTS.md 六类口径).

Metrics single source: 6h_cross_app_intent evaluator's metrics.json. This tool only
renders; it does not recompute anything.

Usage:
  python3 model_eval/scripts/compare_metrics.py \
      v4a_test=path/to/eval_repaired/metrics.json \
      v5a1_test=path/to/eval_test/metrics.json ...
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

_MODEL_EVAL = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(_MODEL_EVAL))

from src.cli import COMPARE_COLS  # noqa: E402


def main() -> int:
    entries = []
    for arg in sys.argv[1:]:
        label, _, path = arg.partition("=")
        m = json.loads(Path(path).read_text(encoding="utf-8"))
        row = {"label": label}
        for name, fn in COMPARE_COLS:
            try:
                row[name] = fn(m)
            except (KeyError, TypeError):
                row[name] = None
        entries.append(row)
    if not entries:
        print(__doc__)
        return 1
    header = ["label"] + [c[0] for c in COMPARE_COLS]
    print("| " + " | ".join(header) + " |")
    print("|" + "---|" * len(header))
    for e in entries:
        cells = [e["label"]]
        for name, _ in COMPARE_COLS:
            v = e[name]
            cells.append(f"{v:.3f}" if isinstance(v, float) else str(v))
        print("| " + " | ".join(cells) + " |")
    return 0


if __name__ == "__main__":
    sys.exit(main())