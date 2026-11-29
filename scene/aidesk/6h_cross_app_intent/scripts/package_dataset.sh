#!/usr/bin/env bash
# Package the dataset as versioned, checksummed artefacts suitable for ModelScope / Hugging Face / OSS.
#
#   scripts/package_dataset.sh [VERSION] [--no-splits]
#
# Produces dist/6h-crossapp-intent-<VERSION>/ containing:
#   splits/*.jsonl            released train/validation/test files (only if data/splits exists)
#   full_artifacts.tar.zst    manifests / specs / gold / model_inputs / internal_labels / audit_reports
#   SHA256SUMS                checksums for every shipped file
#   DATASET_CARD.md           dataset card, auto-filled with counts and provenance
#
# The raw per-sample artefacts are what make the archive large: keep them out of git and publish this
# archive instead (see docs/数据托管与历史清理.md).
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="${1:-v2-$(date +%Y%m%d)}"
INCLUDE_SPLITS=1
for arg in "$@"; do
  [ "$arg" = "--no-splits" ] && INCLUDE_SPLITS=0
done

OUT="dist/6h-crossapp-intent-${VERSION}"
mkdir -p "$OUT"
echo "[1/5] output: $OUT"

# ---- splits (primary training artefact, small)
if [ "$INCLUDE_SPLITS" = 1 ] && [ -d data/splits ]; then
  mkdir -p "$OUT/splits"
  cp -f data/splits/*.jsonl "$OUT/splits/" 2>/dev/null || true
  cp -f data/splits/split_manifest.json data/splits/DATASET_REPORT.md "$OUT/splits/" 2>/dev/null || true
  echo "[2/5] splits included: $(ls "$OUT/splits" | wc -l) files"
else
  echo "[2/5] no data/splits (release not built yet) -> raw artefacts only"
fi

# ---- full per-sample artefacts (zstd when available, gzip fallback for BSD tar)
echo "[3/5] packing raw artefacts ..."
SRC="data/manifests data/scenario_specs data/gold_labels data/model_inputs data/internal_labels data/audit_reports"
if tar --help 2>/dev/null | grep -q -- "--zstd" && command -v zstd >/dev/null 2>&1; then
  ARCHIVE="$OUT/full_artifacts.tar.zst"
  tar -c --zstd -f "$ARCHIVE" $SRC
elif command -v zstd >/dev/null 2>&1; then
  ARCHIVE="$OUT/full_artifacts.tar.zst"
  tar -cf - $SRC | zstd -q -T0 -o "$ARCHIVE"
else
  ARCHIVE="$OUT/full_artifacts.tar.gz"
  tar -czf "$ARCHIVE" $SRC
fi
ls -lh "$ARCHIVE" | awk '{print "      archive size:", $5}'

# ---- dataset card with live numbers
echo "[4/5] writing DATASET_CARD.md ..."
python3 - "$OUT" "$VERSION" <<'PY'
import glob, json, sys
from collections import Counter

out, version = sys.argv[1], sys.argv[2]
manifests = [json.load(open(f)) for f in glob.glob("data/manifests/*.json")]
approval = Counter((m.get("approval") or {}).get("state", "pending") for m in manifests)
runs = Counter((m.get("task") or {}).get("run_id") or "(legacy)" for m in manifests)
templates = {(m.get("task") or {}).get("template_id") for m in manifests if (m.get("task") or {}).get("template_id")}
models = Counter((m.get("provenance") or {}).get("generator_model") for m in manifests)
splits = {}
try:
    sm = json.load(open("data/splits/split_manifest.json"))
    splits = {k: v.get("rows") for k, v in (sm.get("files") or {}).items()}
except FileNotFoundError:
    pass

card = f"""# 6H-CrossApp-Intent — {version}

6 小时窗口、30 条跨 App 事件（目标 15 条相关 + 15 条无关）的端侧用户意图推理数据集。

## 规模

- 样本（manifest）：**{len(manifests)}**
- 覆盖模板：**{len(templates)}**
- 审批状态：{dict(approval)}
- 生成批次：{dict(runs)}
- 生成模型：{dict(models)}
- 已发布切分：{splits or "尚未构建（release 未通过）"}

## 包内文件

| 文件 | 说明 |
|---|---|
| `splits/` | 发布用 train/validation/test JSONL + 切分报告（若已 build） |
| `full_artifacts.tar*` | 全量单样本产物：manifests、scenario_specs、gold_labels、model_inputs、internal_labels、audit_reports |
| `SHA256SUMS` | 完整性校验 |

## 目录约定（解包后）

- `data/model_inputs/` + `data/gold_labels/` → 训练输入与监督目标
- `data/scenario_specs/`、`data/internal_labels/` → **内部留档，不得进入训练数据**
- `data/audit_reports/` → 盲标/审查/裁决记录，用于复盘

## 口径

标注口径 A–F 见仓库 `docs/标注口径.md`：supporting 边界、歧义噪声、品类弱关联、弱证据克制、
status 判据、D6 状态变化框架。

## 版本与复现

- 切分由 `config/split_plan.json` 固定；新增样本不会重排已有模板组。
- 每条样本的 manifest 记录 prompt 哈希、模型、taxonomy 哈希，可用于复现。
- 校验：`sha256sum -c SHA256SUMS`

## 许可与用途

合成数据，无人真实数据；仅用于端侧意图推理研究与模型训练评测。
"""
open(f"{out}/DATASET_CARD.md", "w", encoding="utf-8").write(card)
print(f"      samples={len(manifests)} templates={len(templates)} approval={dict(approval)}")
PY

# ---- checksums
echo "[5/5] checksums ..."
( cd "$OUT" && { shasum -a 256 "$(basename "$ARCHIVE")"; [ -d splits ] && shasum -a 256 splits/*; } > SHA256SUMS )
du -sh "$OUT"
echo "done: $OUT"
