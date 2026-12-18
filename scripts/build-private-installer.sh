#!/bin/bash
# Run from the development Mac (Python 3.13, uv, Rust, Xcode tools).
set -euo pipefail
source "$(dirname "$0")/env.sh"
cd "$TRANSCRIBALL_ROOT"
python3 -B scripts/version.py
mkdir -p .build .build/validation
export TRANSCRIBALL_APP_OUTPUT="$PWD/.build/installer-base/Transcriball.app"
if [[ -e .build/installer-base || -e .build/installer-model ]]; then
    echo "Move the previous .build/installer-base and .build/installer-model to a different directory before rebuilding." >&2
    exit 1
fi
python3 -B scripts/prepare-model.py
uv --cache-dir .tools/uv-cache python install 3.13.12 --install-dir "$PWD/.tools/installer-python" --no-bin --no-registry
bash scripts/build-manual-app.sh
python3 -B packaging/macos/stage.py
python3 -B packaging/macos/seal.py
bash packaging/macos/package.sh
python3 -B packaging/macos/verify.py
sparkle=$(bash scripts/prepare-sparkle.sh | tail -1)
test -x "$sparkle/bin/sign_update"
trap 'python3 -B -c "import sys,shutil;shutil.rmtree(sys.argv[1])" "$sparkle"' EXIT
base=$(python3 -B packaging/macos/release.py basename)
python3 -B tests/sparkle_signatures.py "$sparkle/bin/sign_update" ".build/installer/$base.zip"
