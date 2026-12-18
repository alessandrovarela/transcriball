#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -B tests/test_version.py
bash scripts/build-manual-app.sh --tests
bash tests/test-sparkle-config.sh
runner="$PWD/.build/TranscriballTests.app/Contents/MacOS/Transcriball"
work="$(mktemp -d "$PWD/.build/validation/run.XXXXXXXX")"
for name in capture-startup capture-lifecycle capture-recovery microphone-permission native-visual native-continuity native-start native-stop native-observer native-resilience native-suppression hidden-integration hidden-ax meet hour-boundary update; do
  echo "Running $name"
  "$runner" "--$name-test" --library-root "$work/$name"
done
mkdir "$work/suppression"
for stage in stop relaunch release reenter; do
  "$runner" --native-suppression-process "$work/suppression" "$stage"
done
"$runner" --library-test --library-root "$work/library"
if [[ "${1:-}" == "--replay" ]]; then
  .venv/bin/python -I -B tests/speech.py "$work/short.wav" "$work/replay.wav"
  fixture="$work/replay/sessions/$(uuidgen)"
  "$runner" --manual-replay "$work/replay.wav" --output "$fixture" --library-root "$work/replay" --export-root "$work/exports"
  .venv/bin/python -I -B - "$fixture/transcript.json" <<'PYTEST'
import json, sys
from pathlib import Path
results = json.loads(Path(sys.argv[1]).read_text())["results"]
for source in ("system", "microphone"):
    text = " ".join(item["text"] for item in results if item["source"] == source).lower()
    assert "english" in text and "português" in text, source
PYTEST
  "$runner" --retention-test --library-root "$work/retention" --fixture "$fixture"
  # Use the same session ID format as production. Cleanup ignores arbitrary directories.
  "$runner" --manual-replay "$work/replay.wav" --output "$work/recovery/sessions/$(uuidgen)" \
    --library-root "$work/recovery" --export-root "$work/recovery-exports" --fail-worker --test-retention
fi
