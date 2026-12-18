#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/env.sh"
cd "$TRANSCRIBALL_ROOT"
mkdir -p .build/swift-cache .build/clang-cache .build/validation
cargo test --offline -p transcriball-audio-probe
cargo build --offline --release -p transcriball-audio-probe
MANUAL_APP="${TRANSCRIBALL_APP_OUTPUT:-$TRANSCRIBALL_ROOT/.build/Transcriball.app}"
sources=(apps/macos-manual/*.swift)
if [[ "${1:-}" == "--tests" ]]; then
  MANUAL_APP="$TRANSCRIBALL_ROOT/.build/TranscriballTests.app"
  sources+=(-D TRANSCRIBALL_TESTS tests/macos/*.swift)
fi
if [[ -e "$MANUAL_APP/Contents/Resources/Runtime" ]]; then
  echo "Refusing to overwrite a bundled installation" >&2
  exit 1
fi
# A reused build directory must not retain helpers from older versions.
if [[ -d "$MANUAL_APP/Contents/MacOS" ]] && find "$MANUAL_APP/Contents/MacOS" -mindepth 1 ! -name Transcriball -print -quit | grep -q .; then
  echo "Use a fresh app output directory to avoid carrying over obsolete executables" >&2
  exit 1
fi
mkdir -p "$MANUAL_APP/Contents/MacOS"
mkdir -p "$MANUAL_APP/Contents/Resources/Languages"
cp apps/macos-manual/Languages/*.json "$MANUAL_APP/Contents/Resources/Languages/"
cp apps/macos-manual/Resources/Transcriball.icns "$MANUAL_APP/Contents/Resources/"
cp LICENSE NOTICE TRADEMARKS.md THIRD_PARTY_NOTICES.md "$MANUAL_APP/Contents/Resources/"
python3 -B packaging/macos/release.py bundle "$MANUAL_APP"
sparkle=$(bash scripts/prepare-sparkle.sh | tail -1)
test -d "$sparkle/Sparkle.framework"
trap 'python3 -B -c "import sys,shutil;shutil.rmtree(sys.argv[1])" "$sparkle"' EXIT
codesign --verify --deep --strict "$sparkle/Sparkle.framework"
mkdir -p "$MANUAL_APP/Contents/Frameworks"
# Only replace a known generated dependency in the isolated output.
if [[ -e "$MANUAL_APP/Contents/Frameworks/Sparkle.framework" ]]; then
  mv "$MANUAL_APP/Contents/Frameworks/Sparkle.framework" "$sparkle/previous.framework"
fi
ditto "$sparkle/Sparkle.framework" "$MANUAL_APP/Contents/Frameworks/Sparkle.framework"
cp "$sparkle/LICENSE" "$MANUAL_APP/Contents/Resources/Sparkle-LICENSE.txt"
swiftc -parse-as-library -swift-version 5 -O -target arm64-apple-macosx14.2 \
  -module-cache-path "$SWIFT_MODULECACHE_PATH" \
  -import-objc-header crates/audio-probe/include/Probe.h \
  "${sources[@]}" target/release/libtranscriball_audio_probe.a \
  -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -framework SwiftUI -framework AVFoundation -framework CoreAudio -lsqlite3 \
  -o "$MANUAL_APP/Contents/MacOS/Transcriball"
codesign --force --sign - "$MANUAL_APP"
codesign --verify --strict --verbose=2 "$MANUAL_APP"
if [[ "${1:-}" == "--tests" ]]; then
  "$MANUAL_APP/Contents/MacOS/Transcriball" --self-test | tee .build/validation/manual-self-test.json
fi
printf 'Application: %s\n' "$MANUAL_APP"
