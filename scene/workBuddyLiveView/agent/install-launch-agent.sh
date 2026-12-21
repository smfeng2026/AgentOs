#!/bin/zsh
# 把 wb-live-agent 注册为 macOS 用户级 LaunchAgent：开机自启、崩溃自动重启、无需手动开终端。
# 用法：./agent/install-launch-agent.sh        安装并立即启动
#       ./agent/install-launch-agent.sh --uninstall  卸载并停止
#
# 中转地址与密钥优先取环境变量，其次读取 agent/relay.env（与 start-agent.sh 一致）。
set -u
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
LABEL="com.workbuddy.liveview-agent"
PLIST_SRC="agent/com.workbuddy.liveview-agent.plist.tmpl"
PLIST_DST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"
ACTION="${1:-}"

if [[ "$ACTION" == "--uninstall" ]]; then
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null && echo "✓ 已停止 $LABEL" || echo "（$LABEL 未在运行）"
  rm -f "$PLIST_DST" && echo "✓ 已移除 $PLIST_DST"
  exit 0
fi

# 读取中转配置：环境变量 > agent/relay.env
RELAY_URL="${RELAY_URL:-}"
RELAY_TOKEN="${RELAY_TOKEN:-}"
if [[ -z "$RELAY_URL" || -z "$RELAY_TOKEN" ]] && [[ -f agent/relay.env ]]; then
  RELAY_URL=$(sed -n 's/^RELAY_URL="\(.*\)"$/\1/p' agent/relay.env)
  RELAY_TOKEN=$(sed -n 's/^RELAY_TOKEN="\(.*\)"$/\1/p' agent/relay.env)
fi
if [[ -z "$RELAY_URL" || -z "$RELAY_TOKEN" || "$RELAY_TOKEN" == "__TOKEN__" || "$RELAY_TOKEN" == *"<"* ]]; then
  echo "✗ 缺少中转配置：请复制 agent/relay.env.example 为 agent/relay.env 并填写 RELAY_URL / RELAY_TOKEN，或设置同名环境变量"
  exit 1
fi

mkdir -p "$HOME/Library/LaunchAgents"
sed -e "s|__AGENT__|$ROOT/agent/wb-live-agent.py|" \
    -e "s|__RELAY__|$RELAY_URL|" \
    -e "s|__TOKEN__|$RELAY_TOKEN|" \
    -e "s|__WORKDIR__|$ROOT|" \
    "$PLIST_SRC" > "$PLIST_DST"
chmod 600 "$PLIST_DST"
plutil -lint "$PLIST_DST" >/dev/null || { echo "✗ 生成的 plist 不合法"; exit 1; }

launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null
if launchctl bootstrap "$DOMAIN" "$PLIST_DST" 2>/dev/null; then
  echo "✓ 已注册并启动 $LABEL（开机自启）"
else
  echo "✗ launchctl bootstrap 失败。可手动执行："
  echo "    launchctl bootstrap $DOMAIN $PLIST_DST"
  exit 1
fi

sleep 2
if launchctl print "$DOMAIN/$LABEL" 2>/dev/null | grep -q "pid = "; then
  echo "✓ agent 正在运行。日志：/tmp/wb-live-agent.log"
  echo "  手机 App 填：$RELAY_URL/t/$RELAY_TOKEN"
else
  echo "⚠ 已注册但进程未起来，请查看日志：/tmp/wb-live-agent.log"
fi
