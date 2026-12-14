#!/usr/bin/env bash
# 把 models/ 下的权重推到已连接设备的应用沙箱。
#
# 只对 OpenHarmony 设备、模拟器或已 root 的设备有效。商用 HarmonyOS 设备上 hdc 以 shell 身份运行，
# 写不了应用沙箱（permission denied）。商用设备请在应用里点「从镜像下载」或「从电脑传输」
# （电脑端运行 scripts/serve_models.sh）。
#
# 前提：设备已开启 USB 调试，debug 包已安装并启动过一次（沙箱目录才会创建）。
# 用法：scripts/deploy_models.sh          环境变量：HDC=hdc  BUNDLE=com.example.gemma4e2b
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HDC="${HDC:-hdc}"
BUNDLE="${BUNDLE:-com.example.gemma4e2b}"
DEST="/data/app/el2/100/base/${BUNDLE}/haps/entry/files"
FILES=(gemma-4-E2B-it-Q4_0.gguf mmproj-gemma-4-E2B-it-Q8_0.gguf)

if ! command -v "$HDC" >/dev/null 2>&1; then
  echo "找不到 hdc，请把 DevEco Studio 的 toolchains 目录加入 PATH，或设置 HDC=/path/to/hdc" >&2
  exit 1
fi

targets="$("$HDC" list targets | tr -d '\r')"
if [[ -z "$targets" ]]; then
  echo "没有连接设备" >&2
  exit 1
fi
echo "设备：$targets"

for name in "${FILES[@]}"; do
  src="$ROOT/models/$name"
  if [[ ! -f "$src" ]]; then
    echo "缺少 $src，请先运行 scripts/fetch_models.sh" >&2
    exit 1
  fi
  echo "[push] $name -> $DEST/"
  "$HDC" file send "$src" "$DEST/$name" || true
done

listing="$("$HDC" shell ls -l "$DEST" 2>/dev/null || true)"
found=0
for name in "${FILES[@]}"; do
  if grep -q "$name" <<< "$listing"; then
    found=$((found + 1))
  fi
done

if (( found == ${#FILES[@]} )); then
  echo "[ok  ] 两个权重都在沙箱里，重新打开应用即可"
  exit 0
fi

echo "[fail] 沙箱里只有 ${found}/${#FILES[@]} 个权重" >&2
echo "       商用 HarmonyOS 设备上 hdc 没有写应用沙箱的权限。请在应用里点「从镜像下载」，" >&2
echo "       或点「从电脑传输」并先在电脑端运行 scripts/serve_models.sh。" >&2
exit 1
