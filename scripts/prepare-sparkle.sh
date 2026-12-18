#!/bin/bash
# Fetch the official binary release once. Recheck the archive before every extraction.
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.11.0
digest=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
archive=".tools/Sparkle-$version.tar.xz"
mkdir -p .tools .build
if [[ ! -f "$archive" ]]; then
  partial=$(mktemp "$archive.XXXXXXXX")
  curl -fLsS --proto '=https' --proto-redir '=https' --retry 2 --max-time 120 \
    "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$partial"
  echo "$digest  $partial" | shasum -a 256 -c -
  mv "$partial" "$archive"
fi
echo "$digest  $archive" | shasum -a 256 -c -
dir=$(mktemp -d "$PWD/.build/sparkle.XXXXXXXX")
tar -xJf "$archive" -C "$dir"
test -d "$dir/Sparkle.framework"
echo "$dir"
