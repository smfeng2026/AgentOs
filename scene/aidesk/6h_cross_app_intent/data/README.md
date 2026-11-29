# data/ 说明

本目录存放生成产物，**不进入 git**（见仓库根 `.gitignore`）。数据集以版本化压缩包发布，
存放位置与下载方式见 `docs/数据托管与历史清理.md`。

```bash
# 打包当前产物（本地或服务器均可）
./scripts/package_dataset.sh v2-YYYYMMDD
```

## 目录

| 目录 | 内容 | 能否进入训练 |
|---|---|---|
| `manifests/` | 样本状态、审批、flags、token/耗时 | 构建依据 |
| `model_inputs/` | 端侧模型输入事件流 | ✅ 输入 |
| `gold_labels/` | 监督目标 | ✅ 目标 |
| `scenario_specs/` | Planner 场景规格 | ❌ 内部 |
| `internal_labels/` | 注入噪声溯源 | ❌ 内部 |
| `audit_reports/` | 盲标 / 审查 / 裁决 | ❌ 复盘 |
| `splits/` | 发布切分（train/val/test） | ✅ 训练 |
| `splits_pilot/`、`eval_pilot/`、`reports/` | 历史试点产物 | ❌ 过时 |

## 下载后重建

```bash
tar -xf full_artifacts.tar.zst -C .        # 恢复 manifests/gold/model_inputs 等
python -m src.cli build --release --out data/splits
```
