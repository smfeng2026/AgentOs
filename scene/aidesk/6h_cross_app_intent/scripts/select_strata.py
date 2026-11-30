"""Select stratified approval sets for production-v2 (no LLM). Writes id lists under data/approval_plan/.

core     : 1 sample per (template x difficulty) cell in train  -> human review
spot     : seeded random 10% of remaining train               -> human review (calibrates program gate)
backstop : remaining train                                    -> auto-approve ONLY if spot passes & errors==0
eval     : all validation/test/challenge                      -> full human review
"""
import random
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from src import manifest as ms, dataset_builder as db
from src.utils import load_yaml, load_json
from src.taxonomy import Taxonomy

RUN = "production-v2"
orig = ms.list_manifests
ms.list_manifests = lambda: [m for m in orig() if (m.get("task") or {}).get("run_id") == RUN]
cfg = load_yaml("config/dataset_config.yaml")
tpl = {t["template_id"]: t for t in load_json("config/templates.json")["templates"]}
rec, _ = db.load_records(cfg, Taxonomy.load(), allow_unapproved=True)
db.assign_splits(rec, tpl, cfg)

train = [r for r in rec if r["split"] == "train"]
evalr = [r for r in rec if r["split"] != "train"]

cells = defaultdict(list)
for r in train:
    cells[(r["group_key"], r.get("difficulty"))].append(r["sample_id"])
core = sorted(min(v) for v in cells.values())
core_set = set(core)
rest = sorted(r["sample_id"] for r in train if r["sample_id"] not in core_set)
rng = random.Random(42)
spot = sorted(rng.sample(rest, max(1, round(len(rest) * 0.10))))
spot_set = set(spot)
backstop = [s for s in rest if s not in spot_set]
eval_ids = sorted(r["sample_id"] for r in evalr)

out = Path("data/approval_plan"); out.mkdir(parents=True, exist_ok=True)
for name, ids in [("core", core), ("spot", spot), ("backstop", backstop), ("eval", eval_ids)]:
    (out / f"{name}.txt").write_text("\n".join(ids) + "\n")
print("train", len(train), "core", len(core), "spot", len(spot), "backstop", len(backstop), "eval", len(eval_ids))
