#!/bin/zsh
# 启动电脑侧 ACP Bridge：把终端里正在运行的 CodeBuddy 任务进度同步到手机。
# Windows 请直接在 PowerShell 执行：
#   python agent\wb-acp-bridge.py --usb-only --port 8787
#
# 用法：./agent/start-agent.sh [--lan] [其他参数原样传给 wb-acp-bridge.py]
#   检测到 USB 连接的鸿蒙手机时自动建立端口转发，手机 App 填 http://127.0.0.1:8787
#   --lan：使用局域网连接（如手机热点），手机 App 填启动时打印的局域网地址
# 先后在终端启动 codebuddy 均可，Bridge 会自动发现。
cd "$(dirname "$0")/.."

MODE=usb
ARGS=()
for a in "$@"; do
  case "$a" in
    --lan) MODE=lan ;;
    --usb-only) MODE=usb ;;
    *) ARGS+=("$a") ;;
  esac
done

if [[ "$MODE" == "usb" ]]; then
  HDC=""
  for c in "$(command -v hdc 2>/dev/null)" /Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc; do
    [[ -n "$c" && -x "$c" ]] && HDC="$c" && break
  done
  if [[ -n "$HDC" ]] && "$HDC" list targets 2>/dev/null | grep -qv '^\[Empty\]'; then
    "$HDC" fport ls 2>/dev/null | grep -q "tcp:8787 tcp:8787" || "$HDC" rport tcp:8787 tcp:8787 >/dev/null 2>&1 || true
    if "$HDC" fport ls 2>/dev/null | grep -q "tcp:8787 tcp:8787"; then
      echo "✓ USB 转发已建立：手机 App 填 http://127.0.0.1:8787"
    else
      echo "✗ 检测到手机但 USB 转发建立失败，请检查 USB 调试连接"
    fi
  fi
  ARGS+=(--usb-only)
fi

echo "启动 ACP Bridge（Ctrl+C 停止）"
exec python3 agent/wb-acp-bridge.py --port 8787 "${ARGS[@]}"
