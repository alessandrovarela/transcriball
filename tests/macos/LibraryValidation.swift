import Foundation

enum LibraryValidation {
    static func verify(_ value: Bool) { precondition(value) }
    static func run() throws {
        guard CommandLine.arguments.contains("--library-root"),
              !FileManager.default.fileExists(atPath: SessionStore.libraryRoot.path) else {
            throw ProbeError.message("Use --library-root com uma pasta nova para o teste.")
        }
        try SessionStore.prepare(migrate: false)
        let db = SessionStore.database!, fm = FileManager.default, root = SessionStore.libraryRoot
        let legacy = root.appendingPathComponent("legacy"), id = UUID().uuidString
        let source = legacy.appendingPathComponent(id)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let state: [String: Any] = ["state": "completed", "title": "Ação · français · español", "createdAt": "2026-11-28T00:00:00Z", "chunks": [], "pendingChunks": 0]
        let transcript: [String: Any] = ["complete": true, "results": []]
        try SessionStore.write(state, to: source.appendingPathComponent("session.json"))
        try SessionStore.write(transcript, to: source.appendingPathComponent("transcript.json"))
        try "Olá. Hello. Bonjour. Hola.".write(to: source.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        let track = try Track("system", directory: source)
        let pcm = [Float](repeating: 0.1, count: 4800)
        pcm.withUnsafeBufferPointer { enqueue(track, $0.baseAddress!, frames: 4800, stride: 1, rate: 48000, host: 0, ticksPerFrame: 0) }
        _ = track.finish()
        let before = try LibraryMigration.manifest(source)
        verify(try LibraryMigration.migrate(from: legacy, to: SessionStore.root, db: db) == 1)
        verify(try LibraryMigration.migrate(from: legacy, to: SessionStore.root, db: db) == 0)
        let destination = SessionStore.root.appendingPathComponent(id)
        verify(try LibraryMigration.manifest(destination) == before)
        verify(try LibraryMigration.manifest(source) == before)
        // Restart after files renamed but before database receipt.
        try db.transaction {
            try db.execute("DELETE FROM migrations"); try db.execute("DELETE FROM sessions")
        }
        verify(try LibraryMigration.migrate(from: legacy, to: SessionStore.root, db: db) == 1)
        // Transaction rollback must retain both state and transcript.
        do {
            try db.transaction {
                var changed = state; changed["title"] = "should rollback"
                try db.save(id: id, state: changed, transcript: transcript, text: "bad")
                throw ProbeError.message("injected failure")
            }
        } catch {}
        verify(try db.session(id)!.state["title"] as? String == state["title"] as? String)
        // Missing/corrupt mirrors do not replace the committed SQLite checkpoint.
        try Data("broken".utf8).write(to: destination.appendingPathComponent("session.json"))
        verify(try SessionStore.snapshot(destination).text == "Olá. Hello. Bonjour. Hola.")
        let saved = try db.session(id)!
        try SessionStore.checkpoint(directory: destination, state: saved.state, transcript: saved.transcript, text: saved.text)
        let exportRoot = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-exports")
        guard !fm.fileExists(atPath: exportRoot.path) else { throw ProbeError.message("Export test path exists") }
        try db.execute("INSERT INTO exports(session_id,destination,status) VALUES (?,?,'pending')", [id, exportRoot.path])
        verify(try AutomaticExport.runPending(db: db, library: root) == 1)
        verify(try AutomaticExport.runPending(db: db, library: root) == 0)
        let exported = exportRoot.appendingPathComponent(SessionNaming.exportName(id: id, state: state))
        verify(try String(contentsOf: exported.appendingPathComponent("transcript.txt"), encoding: .utf8) == saved.text)
        try "user edited".write(to: exported.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
        try db.execute("UPDATE exports SET status='pending'")
        verify(try AutomaticExport.runPending(db: db, library: root) == 0)
        verify(try db.rows("SELECT status FROM exports")[0][0] == "failed")
        verify(try String(contentsOf: exported.appendingPathComponent("transcript.txt"), encoding: .utf8) == "user edited")
        // Safe recovery marks interrupted work without losing raw frames.
        var interrupted = saved.state; interrupted["state"] = "recording"
        try SessionStore.checkpoint(directory: destination, state: interrupted, transcript: saved.transcript, text: saved.text)
        try SessionStore.recoverInterrupted()
        verify(try SessionStore.snapshot(destination).state["state"] as? String == "interrupted")
        verify(try LibraryMigration.sha(destination.appendingPathComponent("system.wav")) == before["system.wav"])
        // A conflicting destination is not replaced or silently imported.
        let conflictRoot = root.appendingPathComponent("conflict")
        try fm.createDirectory(at: conflictRoot.appendingPathComponent(id), withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: conflictRoot.appendingPathComponent(id + "/keep.txt"))
        let conflictDB = try LibraryDatabase(root.appendingPathComponent("conflict.sqlite"))
        do { _ = try LibraryMigration.migrate(from: legacy, to: conflictRoot, db: conflictDB); preconditionFailure("Conflict accepted") } catch {}
        verify(try String(contentsOf: conflictRoot.appendingPathComponent(id + "/keep.txt"), encoding: .utf8) == "keep")
        verify(try LibraryMigration.manifest(source) == before)
        // Reopen schema, persisted preferences, and Unicode data.
        var preferences = PreferencesData(); preferences.language = "fr"; preferences.silenceEnabled = false
        try preferences.save(); verify(try PreferencesData.load() == preferences)
        let reopened = try LibraryDatabase(root.appendingPathComponent("library.sqlite"))
        verify(try reopened.rows("PRAGMA integrity_check")[0][0] == "ok")
        verify(try reopened.session(id)!.text == saved.text)
        let beforeRename = try SessionStore.snapshot(destination)
        let beforeRenameFiles = try LibraryMigration.manifest(destination)
        let beforeRenameReceipt = try db.rows("SELECT * FROM exports WHERE session_id=?", [id])
        try SessionStore.rename(destination, title: "  Aula de inglês · 5 de dezembro  ")
        let renamed = try SessionStore.snapshot(destination)
        verify(renamed.state["title"] as? String == "Aula de inglês · 5 de dezembro")
        verify(renamed.state["titleKind"] as? String == "custom")
        var originalFields = renamed.state
        originalFields["title"] = beforeRename.state["title"]
        originalFields.removeValue(forKey: "titleKind")
        verify(try LibraryDatabase.encode(originalFields) == LibraryDatabase.encode(beforeRename.state))
        verify(try LibraryDatabase.encode(renamed.transcript) == LibraryDatabase.encode(beforeRename.transcript))
        verify(renamed.text == beforeRename.text)
        verify(try db.rows("SELECT * FROM exports WHERE session_id=?", [id]) == beforeRenameReceipt)
        let afterRenameFiles = try LibraryMigration.manifest(destination)
        verify(beforeRenameFiles.filter { $0.key != "session.json" } == afterRenameFiles.filter { $0.key != "session.json" })
        verify(try reopened.session(id)!.state["title"] as? String == "Aula de inglês · 5 de dezembro")
        do { try SessionStore.rename(destination, title: " \n "); preconditionFailure("Empty title accepted") } catch {}
        verify(try reopened.session(id)!.state["title"] as? String == "Aula de inglês · 5 de dezembro")
        try silenceTest()
        let namingChecks = try SessionNamingValidation.run(root: root)
        let report: [String: Any] = ["passed": true, "migrationHashes": true, "idempotentMigration": true,
            "migrationCrashResume": true, "conflictPreserved": true, "sqliteRollback": true,
            "sqliteAuthoritative": true, "recoveryPCM": true, "automaticExport": true,
            "exportConflictPreserved": true, "preferencesReopened": true, "silenceTransitions": true, "sessionNamingChecks": namingChecks,
            "renamePersists": true, "renamePreservesAudioTranscriptDateAndExports": true, "emptyRenameRejected": true]
        try SessionStore.write(report, to: root.appendingPathComponent("validation.json"))
        print(try LibraryDatabase.encode(report))
    }
    static func silenceTest() throws {
        var p = PreferencesData(); p.silenceMinutes = 1; p.responseSeconds = 15
        let quiet = AudioLevel(rmsDB: -80, receiving: true)
        let speech = AudioLevel(rmsDB: -30, receiving: true)
        var watch = SilenceWatch()
        verify(!watch.update(now: 0, levels: [quiet, quiet], expected: 2, preferences: p))
        verify(!watch.update(now: 60, levels: [quiet, quiet], expected: 2, preferences: p) && watch.deadline == 75)
        verify(!watch.update(now: 65, levels: [quiet, speech], expected: 2, preferences: p) && watch.deadline == nil)
        _ = watch.update(now: 70, levels: [quiet, quiet], expected: 2, preferences: p)
        _ = watch.update(now: 130, levels: [quiet, quiet], expected: 2, preferences: p)
        verify(watch.update(now: 145, levels: [quiet, quiet], expected: 2, preferences: p))
        watch.reset(); verify(watch.deadline == nil && watch.quietSince == nil)
        _ = watch.update(now: 200, levels: [quiet, quiet], expected: 2, preferences: p)
        verify(!watch.update(now: 300, levels: [], expected: 2, preferences: p) && watch.deadline == nil)
        verify(!watch.update(now: 400, levels: [quiet, AudioLevel()], expected: 2, preferences: p) && watch.quietSince == nil)
        p.silenceEnabled = false
        verify(!watch.update(now: 500, levels: [quiet, quiet], expected: 2, preferences: p))
    }
}
