#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=.build/installer-base
parts=.build/installer-parts
out=.build/installer
base=$(python3 -B packaging/macos/release.py basename)
package_version=$(python3 -B packaging/macos/release.py package-version)
name=$base.pkg
revision=$(python3 -B -c "import sys;sys.path.insert(0,'packaging/macos');from stage import REVISION;print(REVISION)")
mkdir -p "$parts" "$out"
codesign --verify --deep --strict "$build/Transcriball.app"
python3 -B packaging/macos/release.py installer "$parts"
pkgbuild --root "$build" --component-plist "$parts/bundle.plist" \
  --identifier app.transcriball.private.mac --version "$package_version" \
  --ownership recommended --install-location /Applications --min-os-version 14.2 \
  --compression latest "$parts/TranscriballCore.pkg"
# Weights are installed once per revision, outside the app updated by Sparkle.
pkgbuild --root ".build/installer-model/$revision" \
  --identifier "app.transcriball.model.parakeet.$revision" --version 1 \
  --install-location "/Library/Application Support/Transcriball/Models/parakeet/$revision" \
  --ownership recommended --min-os-version 14.2 --compression latest "$parts/Parakeet.pkg"
productbuild --distribution "$parts/distribution.xml" --resources "$parts/resources" \
  --package-path "$parts" "$parts/$name"
mv "$parts/$name" "$out/$name"
ditto -c -k --norsrc --keepParent "$build/Transcriball.app" "$parts/$base.zip"
mv "$parts/$base.zip" "$out/$base.zip"
cd "$out"
for file in "$name" "$base.zip"; do
  shasum -a 256 "$file" > "$file.sha256"
  shasum -a 256 -c "$file.sha256"
done
