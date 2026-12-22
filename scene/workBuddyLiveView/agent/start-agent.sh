#!/bin/zsh
# 启动电脑侧 wb-live-agent（macOS / Linux）。
# Windows 请直接在 PowerShell 执行：
#   python agent\wb-live-agent.py --port 8787
#
# 用法：./agent/start-agent.sh [--usb] [--relay]
#   默认：走公网中转（agent/relay.env 配置好即自动启用），手机不需要与电脑同一 Wi-Fi
#   --usb：额外建立 USB 端口转发（手机 App 可填 http://127.0.0.1:8787）
#   --relay：显式指定走中转（与默认一致；缺配置时报错）
cd "$(dirname "$0")/.."

# 公网中转配置：优先取环境变量，其次读取 agent/relay.env（不入库，模板见 relay.env.example）。
# 密钥不要写进脚本，配置方法见 workBuddyLiveView/README.md「公网中转」。
RELAY_URL="${RELAY_URL:-}"
RELAY_TOKEN="${RELAY_TOKEN:-}"
if [[ -z "$RELAY_URL" || -z "$RELAY_TOKEN" ]] && [[ -f agent/relay.env ]]; then
  RELAY_URL=$(sed -n 's/^RELAY_URL="\(.*\)"$/\1/p' agent/relay.env)
  RELAY_TOKEN=$(sed -n 's/^RELAY_TOKEN="\(.*\)"$/\1/p' agent/relay.env)
fi

RELAY_ARGS=()
# 默认走公网中转：relay.env 配置好即启用
if [[ -n "$RELAY_URL" && -n "$RELAY_TOKEN" && "$RELAY_TOKEN" != "__TOKEN__" && "$RELAY_TOKEN" != *"<"* ]]; then
  RELAY_ARGS=(--relay "$RELAY_URL" --token "$RELAY_TOKEN")
  echo "✓ 将通过公网中转推送状态，手机 App 填：${RELAY_URL}/t/${RELAY_TOKEN}"
elif [[ " $* " == *" --relay "* ]]; then
  echo "✗ 缺少中转配置：请复制 agent/relay.env.example 为 agent/relay.env 并填写 RELAY_URL / RELAY_TOKEN，或设置同名环境变量"
  exit 1
fi

# USB 转发改为可选：仅 --usb 时建立（默认不走 USB）
if [[ " $* " == *" --usb "* ]]; then
  HDC=""
  for c in "$(command -v hdc 2>/dev/null)" /Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc; do
    [[ -n "$c" && -x "$c" ]] && HDC="$c" && break
  done
  if [[ -n "$HDC" ]] && "$HDC" list targets 2>/dev/null | grep -qv '^\[Empty\]'; then
    "$HDC" fport ls 2>/dev/null | grep -q "tcp:8787 tcp:8787" || "$HDC" rport tcp:8787 tcp:8787 >/dev/null 2>&1 || true
    if "$HDC" fport ls 2>/dev/null | grep -q "tcp:8787 tcp:8787"; then
      echo "✓ USB 转发已建立：手机 App 填 http://127.0.0.1:8787"
    else
      echo "✗ 检测到手机但 USB 转发建立失败"
    fi
  fi
fi

# 把 --usb / --lan / --relay 从参数列表里剔除，其余参数原样透传给 agent
ARGS=()
for a in "$@"; do
  [[ "$a" == "--usb" || "$a" == "--lan" || "$a" == "--relay" ]] && continue
  ARGS+=("$a")
done

echo "启动 agent（Ctrl+C 停止）"
exec python3 agent/wb-live-agent.py --port 8787 "${RELAY_ARGS[@]}" "${ARGS[@]}"
