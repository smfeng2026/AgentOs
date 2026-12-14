#!/usr/bin/env bash
# 获取 llama.cpp 源码到 third_party/llama.cpp（固定到发布 tag，不依赖 git）。
# 用法：scripts/fetch_llama_cpp.sh [tag]      默认 tag：v1.1.1
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TAG="${1:-v1.1.1}"
DEST="$ROOT/third_party/llama.cpp"
TARBALL="$ROOT/third_party/llama.cpp-$TAG.tar.gz"
URL="https://codeload.github.com/ggml-org/llama.cpp/tar.gz/refs/tags/$TAG"

if [[ -f "$DEST/include/llama.h" ]]; then
  echo "[skip] $DEST 已存在（$(cat "$DEST/.tag" 2>/dev/null || echo '未知 tag')）"; exit 0
fi

mkdir -p "$ROOT/third_party"
echo "[get ] $URL"
curl -fsSL --retry 5 --retry-delay 3 -o "$TARBALL" "$URL"
rm -rf "$DEST.tmp" && mkdir -p "$DEST.tmp"
tar -xzf "$TARBALL" -C "$DEST.tmp" --strip-components=1
echo "$TAG" > "$DEST.tmp/.tag"
rm -rf "$DEST" && mv "$DEST.tmp" "$DEST"
rm -f "$TARBALL"
echo "[ok  ] $DEST  ($TAG)"
