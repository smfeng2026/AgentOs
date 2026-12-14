#!/usr/bin/env bash
# 下载 gemma-4-E2B GGUF 权重到 models/。
# - 来源：ModelScope 镜像 ggml-org/gemma-4-E2B-it-GGUF；失败时回退 hf-mirror.com
# - 方式：N 段并行 Range 下载，可断点续传，完成后按 sha256 校验
# 用法：scripts/fetch_models.sh [目标目录]
# 环境变量：JOBS=16（并行段数）  MODEL_BASE_URL=（覆盖首选源）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="${1:-$ROOT/models}"
JOBS="${JOBS:-16}"

PRIMARY="https://www.modelscope.cn/models/ggml-org/gemma-4-E2B-it-GGUF/resolve/master"
FALLBACK="https://hf-mirror.com/ggml-org/gemma-4-E2B-it-GGUF/resolve/main"

# 文件名 | 字节数 | sha256
FILES=(
  "gemma-4-E2B-it-Q4_0.gguf|2841481184|8e30dff3ac4c8434c49a7036fa15564bdbb6044e42bf04550bf1a096ad7e6a52"
  "mmproj-gemma-4-E2B-it-Q8_0.gguf|557368096|042cc2561806cd3b5cb5efb25cab76911e3100c43cc09d854904f921924b1429"
)

file_size() { if [[ -f "$1" ]]; then wc -c < "$1" | tr -d ' '; else echo 0; fi; }
sha256_of() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}';
  else sha256sum "$1" | awk '{print $1}'; fi
}

# 下载 [a, b] 字节区间到分段文件；分段文件已有的字节会接着续传。
# 每次尝试不管成败都保留已收到的字节（仅当服务端返回 206 时才追加），网络抖动不会丢进度。
fetch_segment() {
  local url="$1" part="$2" a="$3" b="$4"
  local want=$((b - a + 1)) have tmp code tries=0
  while :; do
    have=$(file_size "$part")
    (( have >= want )) && break
    tries=$((tries + 1))
    if (( tries > 200 )); then echo "[fail] 分段 $part 重试超限" >&2; return 1; fi
    tmp="$part.tmp"
    # 不设总时限；连续 60 秒低于 10 KB/s 视为卡死，断开后从新偏移续传
    code=$(curl -fsSL --connect-timeout 20 --speed-limit 10240 --speed-time 60 \
           -r "$((a + have))-${b}" -o "$tmp" -w '%{http_code}' "$url" 2>/dev/null || true)
    if [[ "$code" == "206" ]] && [[ -s "$tmp" ]]; then
      cat "$tmp" >> "$part"
    fi
    rm -f "$tmp"
    have=$(file_size "$part")
    (( have >= want )) && break
    sleep 2
  done
}

fetch_file() {
  local name="$1" size="$2" sha="$3" out="$DEST/$name"
  if [[ -f "$out" ]] && [[ "$(sha256_of "$out")" == "$sha" ]]; then
    echo "[skip] $name 已存在且校验通过"; return 0
  fi
  local base
  for base in "${MODEL_BASE_URL:-$PRIMARY}" "$FALLBACK"; do
    echo "[get ] $name  <- $base  ($(date +%H:%M:%S))"
    local partdir="$DEST/.parts-$name" ok=1 total=0 f got
    # 分段布局（段数或文件大小）变了就丢弃旧分段，避免拼接出错
    if [[ -d "$partdir" ]] && [[ "$(cat "$partdir/layout" 2>/dev/null || true)" != "$JOBS $size" ]]; then
      rm -rf "$partdir"
    fi
    mkdir -p "$partdir"
    echo "$JOBS $size" > "$partdir/layout"
    local chunk=$(( (size + JOBS - 1) / JOBS )) i a b pids=()
    for ((i = 0; i < JOBS; i++)); do
      a=$((i * chunk)); (( a >= size )) && break
      b=$((a + chunk - 1)); (( b >= size )) && b=$((size - 1))
      fetch_segment "$base/$name" "$partdir/$(printf '%03d' "$i")" "$a" "$b" &
      pids+=("$!")
    done
    for p in "${pids[@]}"; do wait "$p" || ok=0; done
    for ((i = 0; i < ${#pids[@]}; i++)); do
      total=$((total + $(file_size "$partdir/$(printf '%03d' "$i")")))
    done
    if (( ok == 1 && total == size )); then
      cat "$partdir"/[0-9][0-9][0-9] > "$out.tmp"
      got=$(sha256_of "$out.tmp")
      if [[ "$got" == "$sha" ]]; then
        mv -f "$out.tmp" "$out"; rm -rf "$partdir"
        echo "[ok  ] $name  ($(date +%H:%M:%S))"; return 0
      fi
      echo "[bad ] $name sha256 不匹配：$got"; rm -f "$out.tmp"; rm -rf "$partdir"
    else
      echo "[warn] $name 分段未完成（$total/$size），保留 $partdir 以便续传"
    fi
  done
  return 1
}

mkdir -p "$DEST"
rc=0
for spec in "${FILES[@]}"; do
  IFS='|' read -r name size sha <<< "$spec"
  fetch_file "$name" "$size" "$sha" || rc=1
done
exit $rc
