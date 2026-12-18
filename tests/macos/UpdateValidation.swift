import Foundation
import Sparkle

enum UpdateValidation {
    @MainActor static func run() throws {
        func check(_ ok: Bool, _ name: String) throws {
            guard ok else { throw ProbeError.message("Update test failed: " + name) }
        }
        try check(CommandLine.arguments.contains("--library-root"), "isolated library")
        try LoginItemValidation.run()
        let model = ManualModel()
        try check(!model.loginItem.active, "isolated library never registers at login")
        let updates = model.updates
        updates.start(model)
        updates.setAutomatic(true)
        updates.check()
        try check(!updates.enabled && !updates.automatic && !updates.canCheck, "no network for private builds")
        for selector in ["updater:mayPerformUpdateCheck:error:", "allowedChannelsForUpdater:",
                         "updater:shouldProceedWithUpdate:updateCheck:error:", "updaterShouldRelaunchApplication:",
                         "updaterWillRelaunchApplication:", "updater:didAbortWithError:"] {
            try check(updates.responds(to: NSSelectorFromString(selector)), selector)
        }
        // A real Sparkle controller without starting its scheduler.
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: updates, userDriverDelegate: nil)
        let updater = controller.updater
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        try check(model.updateSafe, "idle")
        for key in [\ManualModel.recording, \.preparing, \.paused, \.busy, \.exporting] {
            model[keyPath: key] = true
            try check(!model.updateSafe, "active work")
            model[keyPath: key] = false
        }
        try check(!updates.updaterShouldRelaunchApplication(updater), "no relaunch while disabled")
        let revision = String(repeating: "a", count: 40)
        var info = Bundle.main.infoDictionary ?? [:]
        try check(UpdatePolicy(info: info) == nil, "unconfigured build")
        info["TranscriballEmbeddedRuntime"] = true
        info["TranscriballModelRevision"] = revision
        info["SUFeedURL"] = "https://updates.invalid/feed.xml"
        info["SUPublicEDKey"] = Data(repeating: 42, count: 32).base64EncodedString()
        guard let policy = UpdatePolicy(info: info) else { throw ProbeError.message("Valid policy rejected") }
        let url = URL(string: "https://updates.invalid/app.zip")
        let channel = "parakeet-" + revision
        try check(policy.accepts(channel: channel, type: "application", file: url), "matching zip")
        try check(!policy.accepts(channel: nil, type: "application", file: url), "untagged releases")
        try check(!policy.accepts(channel: "parakeet-other", type: "application", file: url), "other model")
        try check(!policy.accepts(channel: channel, type: "package", file: url), "installer")
        try check(!policy.accepts(channel: channel, type: "application", file: URL(string:"http://updates.invalid/app.zip")), "insecure archive")
        for key in ["SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction", "SUPublicEDKey", "SUFeedURL", "TranscriballModelRevision"] {
            var incomplete = info
            incomplete.removeValue(forKey: key)
            try check(UpdatePolicy(info: incomplete) == nil, "missing " + key)
        }
        print("Sparkle delegate, offline defaults, model compatibility and session guards passed")
    }
}
