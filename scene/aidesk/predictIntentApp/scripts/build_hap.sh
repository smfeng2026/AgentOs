#!/bin/bash
# 构建脚本：注入本地签名配置（不入库）→ 组装签名 HAP。
# 签名材料来自 DevEco 自动签名（Project Structure → Signing Configs）。
# 已存档于 scripts/.local/signing.local.json（gitignore）。
# 首次在新机器上跑：先在 DevEco 里勾选自动签名，然后把 build-profile.json5 里的
# signingConfigs 段存到 scripts/.local/signing.local.json。
set -e
cd "$(dirname "$0")/.."

python3 - <<'PY'
import json, pathlib

bp = pathlib.Path("build-profile.json5")
src = bp.read_text(encoding="utf-8")
mat_p = pathlib.Path("scripts/.local/signing.local.json")
if not mat_p.exists():
    raise SystemExit("缺少 scripts/.local/signing.local.json；见本脚本头部说明。")
mat = json.loads(mat_p.read_text(encoding="utf-8"))
arr = json.dumps(mat["signingConfigs"], ensure_ascii=False)

if '"signingConfigs"' not in src:
    src = src.replace('"products": [',
                      '"signingConfigs": ' + arr + ',\n    "products": [', 1)
if '"signingConfig": "default"' not in src:
    # 只改 products 里的那个 name（用 targetSdkVersion 锚定，避免命中 signingConfigs 的 name）
    src = src.replace('"name": "default",\n        "targetSdkVersion"',
                      '"name": "default",\n        "signingConfig": "default",\n        "targetSdkVersion"', 1)
bp.write_text(src, encoding="utf-8")
print("signing config injected")
PY

T=/Applications/DevEco-Studio.app/Contents/tools
export PATH=$T/node/bin:$PATH
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home
export PATH=$JAVA_HOME/bin:$PATH
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export HVIGOR_USER_HOME=$PWD/.hvigor_home
export npm_config_cache=$PWD/.npm_cache
$T/node/bin/node $T/hvigor/bin/hvigorw.js --mode module -p product=default assembleHap --no-daemon "$@" 2>&1 | tail -6
ls -lh entry/build/default/outputs/default/*.hap