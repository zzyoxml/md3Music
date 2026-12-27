#!/usr/bin/env bash
#
# 計算會影響 libkugou_server.so 的原始碼雜湊，用來確認入庫的 .so 沒有過期。
#
#   ./source_hash.sh            # 印出目前原始碼的雜湊
#   ./source_hash.sh --write    # 重編後記錄雜湊（build_android.sh 會自動呼叫）
#   ./source_hash.sh --check    # 雜湊與記錄不符時失敗
#
set -euo pipefail

RUST_DIR="$(cd "$(dirname "$0")" && pwd)"
RECORD="$RUST_DIR/android_lib_source.sha256"
cd "$(git -C "$RUST_DIR" rev-parse --show-toplevel)"

# git hash-object 會套用換行正規化，Windows 與 Linux 算出的結果一致。
current() {
  local base="kugou_api_server/rust" files
  files="$(git ls-files -- "$base/src" "$base/Cargo.toml" "$base/Cargo.lock" \
    "$base/build_android.sh" "$base/vendor/tiny_http/src" \
    "$base/vendor/tiny_http/Cargo.toml" | LC_ALL=C sort)"
  paste -d' ' <(git hash-object --stdin-paths <<<"$files") <(printf '%s\n' "$files") \
    | sha256sum | cut -d' ' -f1
}

case "${1:-}" in
  "") current ;;
  --write) current > "$RECORD"; echo "已記錄 $(cat "$RECORD")" ;;
  --check)
    if [ "$(current)" != "$(tr -d '\r\n' < "$RECORD" 2>/dev/null || true)" ]; then
      echo "libkugou_server.so 與 Rust 原始碼不一致，請重編四個架構（推送到功能分支會由 CI 自動重編）。" >&2
      exit 1
    fi
    echo "libkugou_server.so 與 Rust 原始碼一致" ;;
  *) echo "用法：./source_hash.sh [--write|--check]" >&2; exit 2 ;;
esac
