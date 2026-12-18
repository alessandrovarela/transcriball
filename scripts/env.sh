#!/bin/bash
TRANSCRIBALL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export CLANG_MODULE_CACHE_PATH="$TRANSCRIBALL_ROOT/.build/clang-cache"
export SWIFT_MODULECACHE_PATH="$TRANSCRIBALL_ROOT/.build/swift-cache"
