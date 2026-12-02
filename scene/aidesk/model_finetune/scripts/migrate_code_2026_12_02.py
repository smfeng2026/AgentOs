#!/usr/bin/env python3
"""One-shot code migration: training/inference code 6h -> model_finetune (2026-12-02)."""
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "6h_cross_app_intent"
FT = ROOT / "model_finetune"
STORE = "../model_store/derived"
DATA = "../6h_cross_app_intent"

SCRIPTS = ["train_sft.py", "run_sft_qwen3_0.6b.sh", "audit_sft_data.py", "predict_sft.py",
           "predict_merged.py", "predict_mnn.py", "predict_api_baseline.py",
           "export_merged_bf16.py", "export_int8.py",
           "eval_v4_experiments.py", "check_deploy_exports.py", "check_mnn_export.py"]
FTSRC = ["sft_loss.py", "sft_audit.py"]
TESTS = ["test_sft_loss.py", "test_sft_audit.py"]

OLD_PATH_LINE = 'sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))'
NEW_PATH_BLOCK = (
    '_FT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))\n'
    'sys.path.insert(0, _FT_ROOT)\n'
    'sys.path.insert(0, os.path.join(os.path.dirname(_FT_ROOT), "6h_cross_app_intent"))'
)

PATH_REPL = [
    ('"ds/splits/', f'"{DATA}/ds/splits/'),
    ('default="config/label_taxonomy.yaml"', f'default="{DATA}/config/label_taxonomy.yaml"'),
    ('default="outputs/qwen3-0.6b-sft-lora/final"', f'default="{STORE}/qwen3-0.6b__v4.3__lora-sft__v4-a/final"'),
    ('default="outputs/qwen3-0.6b-sft-lora"', f'default="{STORE}/qwen3-0.6b__v4.3__lora-sft__v4-a"'),
    ('default="outputs/pred_test.jsonl"', 'default="../model_eval/runs/adhoc/pred_test.jsonl"'),
    ('default="outputs/pred_api_ceiling_200.jsonl"', 'default="../model_eval/runs/adhoc/pred_api_ceiling_200.jsonl"'),
    ('default="outputs/deploy/qwen3-0.6b-v4-a-mnn-int8"', f'default="{STORE}/qwen3-0.6b__v4.3__mnn__int8"'),
    ('default="outputs/deploy/qwen3-0.6b-v4-a-bf16"', f'default="{STORE}/qwen3-0.6b__v4.3__merged__bf16"'),
    ('ADAPTER = "outputs/qwen3-0.6b-sft-v4-a/final"', f'ADAPTER = "{STORE}/qwen3-0.6b__v4.3__lora-sft__v4-a/final"'),
    ('OUT = "outputs/deploy/qwen3-0.6b-v4-a-bf16"', f'OUT = "{STORE}/qwen3-0.6b__v4.3__merged__bf16"'),
    ('SRC = "outputs/deploy/qwen3-0.6b-v4-a-bf16"', f'SRC = "{STORE}/qwen3-0.6b__v4.3__merged__bf16"'),
    ('OUT = "outputs/deploy/qwen3-0.6b-v4-a-int8"', f'OUT = "{STORE}/qwen3-0.6b__v4.3__torchao__int8"'),
    ('from src.sft_loss import', 'from ftsrc.sft_loss import'),
    ('from src.sft_audit import', 'from ftsrc.sft_audit import'),
]

TEST_BOOTSTRAP = (
    'import os as _os, sys as _sys\n'
    '_FT = _os.path.dirname(_os.path.dirname(_os.path.abspath(__file__)))\n'
    '_sys.path.insert(0, _FT)\n'
    '_sys.path.insert(0, _os.path.join(_os.path.dirname(_FT), "6h_cross_app_intent"))\n'
)

def patch(text):
    text = text.replace(OLD_PATH_LINE, NEW_PATH_BLOCK)
    for a, b in PATH_REPL:
        text = text.replace(a, b)
    return text

def main():
    for name in SCRIPTS:
        s = SRC / "scripts" / name
        d = FT / "scripts" / name
        shutil.move(str(s), str(d))
        if name.endswith(".py"):
            d.write_text(patch(d.read_text()))
    for name in FTSRC:
        s = SRC / "src" / name
        d = FT / "ftsrc" / name
        shutil.move(str(s), str(d))
        d.write_text(patch(d.read_text()))
    (FT / "ftsrc" / "__init__.py").write_text("")
    for name in TESTS:
        s = SRC / "tests" / name
        d = FT / "tests" / name
        shutil.move(str(s), str(d))
        text = patch(d.read_text())
        lines = text.splitlines(keepends=True)
        # insert bootstrap after initial imports block start (before first from-import)
        for i, ln in enumerate(lines):
            if ln.startswith("from ") or ln.startswith("import unittest"):
                lines.insert(i, TEST_BOOTSTRAP + "\n")
                break
        d.write_text("".join(lines))
    print("code moved:", len(SCRIPTS), "scripts,", len(FTSRC), "ftsrc,", len(TESTS), "tests")

if __name__ == "__main__":
    main()