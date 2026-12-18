import Foundation

enum RetentionValidation {
    static func verify(_ condition: Bool) { precondition(condition) }
    static func run() throws {
        guard CommandLine.arguments.contains("--library-root"), !FileManager.default.fileExists(atPath: SessionStore.libraryRoot.path) else {
            throw ProbeError.message("Use --library-root com uma pasta nova para o teste.")
        }
        try SessionStore.prepare(migrate: false)
        let db = SessionStore.database!, root = SessionStore.libraryRoot, fm = FileManager.default
        guard let i = CommandLine.arguments.firstIndex(of: "--fixture"), CommandLine.arguments.count > i+1 else { throw ProbeError.message("Use --fixture with a synthetic replay directory") }
        let baseline = URL(fileURLWithPath: CommandLine.arguments[i+1])
        func fixture(_ mode: AudioRetentionPolicy?, status: String = "completed") throws -> URL {
            let directory = SessionStore.root.appendingPathComponent(UUID().uuidString)
            try fm.copyItem(at: baseline, to: directory)
            var state = try SessionStore.read(directory.appendingPathComponent("session.json"))
            if let mode { state["audioRetention"] = mode.rawValue }
            state["state"] = status
            let transcript = try SessionStore.read(directory.appendingPathComponent("transcript.json"))
            let text = try String(contentsOf: directory.appendingPathComponent("transcript.txt"), encoding: .utf8)
            try SessionStore.checkpoint(directory: directory, state: state, transcript: transcript, text: text)
            return directory
        }
        let legacy = try fixture(nil), keep = try fixture(.keep), remove = try fixture(.deleteAfterTranscription)
        let pending = try fixture(.deleteAfterTranscription, status: "needsTranscription")
        let pendingBefore = try LibraryMigration.manifest(pending)
        let legacyBefore = try LibraryMigration.manifest(legacy)
        let keepBefore = try LibraryMigration.manifest(keep)
        let removeBefore = try LibraryMigration.manifest(remove)
        let first = AudioRetention.clean(db: db, library: root)
        verify(first.errors.isEmpty && first.removedBytes > 0)
        for directory in [legacy, keep] {
            let before = directory == legacy ? legacyBefore : keepBefore
            for file in ["system.wav", "microphone.wav", "session.json", "transcript.json", "transcript.txt", "capture.json"] {
                verify(try LibraryMigration.sha(directory.appendingPathComponent(file)) == before[file])
            }
            verify(try fm.contentsOfDirectory(atPath: directory.appendingPathComponent("segments").path).isEmpty)
        }
        for file in ["system.wav", "microphone.wav"] { verify(!fm.fileExists(atPath: remove.appendingPathComponent(file).path)) }
        for file in ["session.json", "transcript.json", "transcript.txt", "capture.json"] {
            verify(try LibraryMigration.sha(remove.appendingPathComponent(file)) == removeBefore[file])
        }
        verify(try LibraryMigration.manifest(pending) == pendingBefore)
        let again = AudioRetention.clean(db: db, library: root)
        verify(again.errors.isEmpty && again.removedBytes == 0)
        // A crash after unlink and before receipt must resume the remaining files.
        let interrupted = try fixture(.deleteAfterTranscription)
        var injected = false
        let interruptedRun = AudioRetention.clean(db: db, library: root, afterRemove: { path in
            if !injected && path == "microphone.wav" { injected = true; throw ProbeError.message("Injected cleanup interruption") }
        })
        verify(injected && !interruptedRun.errors.isEmpty)
        verify(!fm.fileExists(atPath: interrupted.appendingPathComponent("microphone.wav").path))
        verify(fm.fileExists(atPath: interrupted.appendingPathComponent("system.wav").path))
        let resumed = AudioRetention.clean(db: db, library: root)
        verify(resumed.errors.isEmpty && !fm.fileExists(atPath: interrupted.appendingPathComponent("system.wav").path))
        verify(try db.rows("SELECT status FROM cleanup WHERE session_id=? AND kind='audio'", [interrupted.lastPathComponent])[0][0] == "done")
        // Missing/corrupt durable transcript blocks all cleanup for that session.
        let broken = try fixture(.deleteAfterTranscription)
        try Data("broken".utf8).write(to: broken.appendingPathComponent("transcript.txt"))
        let brokenBefore = try LibraryMigration.manifest(broken)
        verify(!AudioRetention.clean(db: db, library: root).errors.isEmpty)
        verify(try LibraryMigration.manifest(broken) == brokenBefore)
        // Original mismatch must not discard the alternative chunk copies.
        let badAudio = try fixture(.deleteAfterTranscription)
        let handle = try FileHandle(forUpdating: badAudio.appendingPathComponent("system.wav"))
        try handle.seek(toOffset: 100); try handle.write(contentsOf: Data([1,2,3,4])); try handle.close()
        let badBefore = try LibraryMigration.manifest(badAudio)
        verify(!AudioRetention.clean(db: db, library: root).errors.isEmpty)
        verify(try LibraryMigration.manifest(badAudio) == badBefore)
        // Preference upgrade preserves actual language/timers, adds only new defaults.
        let old = Data(#"{"language":"pt","silenceMinutes":1,"responseSeconds":15}"#.utf8)
        let upgraded = try JSONDecoder().decode(PreferencesData.self, from: old)
        verify(upgraded.language == "pt" && upgraded.silenceMinutes == 1 && upgraded.responseSeconds == 15)
        verify(upgraded.audioRetention == .deleteAfterTranscription)
        verify(PreferencesData().language == "en" && PreferencesData().audioRetention == .deleteAfterTranscription)
        var chosen = upgraded; chosen.audioRetention = .keep; try chosen.save()
        verify(try PreferencesData.load().audioRetention == .keep)
        verify(try AudioRetentionPolicy.forSession([:]) == .keep)
        // Whitelist and symlink restrictions prevent deletion outside the session.
        do { _ = try AudioRetention.safe("../transcript.txt", in: legacy); preconditionFailure("Traversal accepted") } catch {}
        let external = root.appendingPathComponent("external.wav")
        try Data("keep".utf8).write(to: external)
        let linked = try fixture(.keep)
        try fm.removeItem(at: linked.appendingPathComponent("system.wav"))
        try fm.createSymbolicLink(at: linked.appendingPathComponent("system.wav"), withDestinationURL: external)
        verify(!AudioRetention.clean(db: db, library: root).errors.isEmpty)
        verify(try Data(contentsOf: external) == Data("keep".utf8))
        let report: [String: Any] = ["passed": true, "legacyAndKeepOriginalsPreserved": true,
            "completedFragmentsRemoved": true, "defaultDeletesOnlyCompletedAudio": true,
            "pendingFilesUnchanged": true, "transcriptsUnchanged": true, "cleanupIdempotent": true,
            "interruptedDeletionResumed": true, "corruptTranscriptProtected": true,
            "mismatchedOriginalProtected": true, "symlinkAndTraversalRejected": true,
            "freshLanguageEnglish": true, "existingLanguagePreserved": true, "explicitKeepPersists": true]
        try SessionStore.write(report, to: root.appendingPathComponent("retention-validation.json"))
        print(try LibraryDatabase.encode(report))
    }
}
