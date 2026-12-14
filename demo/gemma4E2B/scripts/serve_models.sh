#!/usr/bin/env bash
# 通过 USB 把 models/ 下的权重提供给设备上的应用（应用里选「从电脑传输」）。
# 原理：hdc rport 把设备端的端口转发到本机，应用从 http://127.0.0.1:PORT 下载。
# 用法：scripts/serve_models.sh        环境变量：PORT=18765  HDC=hdc
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HDC="${HDC:-hdc}"
PORT="${PORT:-18765}"

if ! command -v "$HDC" >/dev/null 2>&1; then
  echo "找不到 hdc，请把 DevEco Studio 的 toolchains 目录加入 PATH，或设置 HDC=/path/to/hdc" >&2
  exit 1
fi
targets="$("$HDC" list targets | tr -d '\r')"
if [[ -z "$targets" ]]; then
  echo "没有连接设备" >&2
  exit 1
fi

"$HDC" rport "tcp:$PORT" "tcp:$PORT"
trap '"$HDC" rport rm "tcp:$PORT" "tcp:$PORT" >/dev/null 2>&1 || true' EXIT

cd "$ROOT/models"
echo "设备：$targets"
echo "在应用的「从电脑传输」里填 http://127.0.0.1:$PORT ，然后点「开始传输」。Ctrl+C 结束。"
exec python3 -m http.server "$PORT" --bind 127.0.0.1
