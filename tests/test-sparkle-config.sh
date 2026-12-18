#!/bin/bash
# Run the release-configured controller without opening a library, requesting
# an update or touching the installed application's preferences.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
mkdir -p .build/validation
d=$(mktemp -d "$PWD/.build/validation/update-probe.XXXXXXXX")
trap 'python3 -B -c "import sys,shutil;shutil.rmtree(sys.argv[1])" "$d"' EXIT
testapp="$d/UpdateProbe.app"
mkdir -p "$testapp/Contents/MacOS" "$testapp/Contents/Frameworks"
ditto .build/TranscriballTests.app/Contents/Frameworks/Sparkle.framework "$testapp/Contents/Frameworks/Sparkle.framework"
python3 -B - "$testapp" <<'PY'
import sys,plistlib,pathlib,uuid,secrets,base64
sys.path.insert(0,'packaging/macos')
from update_settings import update_settings
from stage import REVISION
p=pathlib.Path
meta=plistlib.loads(p('.build/TranscriballTests.app/Contents/Info.plist').read_bytes())
meta.update(TranscriballEmbeddedRuntime=True, TranscriballModelRevision=REVISION,
            CFBundleIdentifier='app.transcriball.test.s'+uuid.uuid4().hex, CFBundleName='UpdateProbe',CFBundleExecutable='UpdateProbe')
meta.update(update_settings(dict(TRANSCRIBALL_FEED_URL='https://updates.invalid/feed.xml',TRANSCRIBALL_PUBLIC_ED_KEY=base64.b64encode(secrets.token_bytes(32)).decode())))
(p(sys.argv[1])/'Contents/Info.plist').write_bytes(plistlib.dumps(meta))
PY
cat >"$d/Test.swift" <<'SWIFT'
import SwiftUI
import Sparkle
func L(_ key:String) -> String { key }
enum ProbeError: Error { case message(String) }
@MainActor final class ManualModel: ObservableObject {
    let libraryReady = true
    @Published var updateSafe = true
}
@main struct RunProbe {
 @MainActor static func main() throws {
    let updates = AppUpdates(), model = ManualModel()
    updates.start(model)
    let defaultRun = CommandLine.arguments.last == "default"
    guard updates.enabled && updates.automatic == defaultRun else { throw ProbeError.message("unexpected update preference") }
    updates.setAutomatic(!defaultRun)
    guard updates.automatic != defaultRun else { throw ProbeError.message("preference toggle ignored") }
    let ctrl = SPUStandardUpdaterController(startingUpdater:false, updaterDelegate:updates, userDriverDelegate:nil)
    let updater = ctrl.updater
    guard updates.allowedChannels(for: updater).count == 1 && updates.updaterShouldRelaunchApplication(updater) else { throw ProbeError.message("channel or readiness") }
    for mode in [SPUUpdateCheck.updates, .updatesInBackground] {
        try updates.updater(updater, mayPerform:mode)
        model.updateSafe = false
        guard (try? updates.updater(updater, mayPerform:mode)) == nil && !updates.updaterShouldRelaunchApplication(updater) else { throw ProbeError.message("unsafe") }
        model.updateSafe = true
    }
    print(defaultRun ? "Default-on and opt-out passed" : "Persisted opt-out, opt-in and session guards passed")
 }
}
SWIFT
swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx14.2 -module-cache-path "$SWIFT_MODULECACHE_PATH" -F "$testapp/Contents/Frameworks" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks apps/macos-manual/AppUpdates.swift "$d/Test.swift" -o "$testapp/Contents/MacOS/UpdateProbe"
codesign --force --sign - "$testapp"
"$testapp/Contents/MacOS/UpdateProbe" default
"$testapp/Contents/MacOS/UpdateProbe" opted-out
domain=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$testapp/Contents/Info.plist")
if [[ "$domain" == app.transcriball.test.s* ]]; then defaults delete "$domain"; fi
