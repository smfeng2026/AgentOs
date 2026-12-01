#!/usr/bin/env python3
"""CLI wrapper for the auto-review agent.

Examples:
    # dry run on pending samples
    .venv-train/bin/python scripts/auto_review.py --states pending

    # calibrate against already reviewed samples (read-only)
    .venv-train/bin/python scripts/auto_review.py --states all --compare --include-reviewed

    # apply only auto-approvals
    .venv-train/bin/python scripts/auto_review.py --apply
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from src.auto_review import main  # noqa: E402

if __name__ == "__main__":
    raise SystemExit(main())
