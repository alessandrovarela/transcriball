import Foundation

enum SessionNamingValidation {
    static func run(root: URL) throws -> Int {
        var checks = 0
        func check(_ value: Bool) {
            if !value { fputs("Session naming check \(checks + 1) failed\n", stderr); exit(1) }
            checks += 1
        }
        let toronto = TimeZone(identifier: "America/Toronto")!
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let created = SessionNaming.date("2026-12-05T16:23:07Z")!
        var state: [String: Any] = ["createdAt": "2026-12-05T16:23:07Z", "recordingTimeZone": toronto.identifier,
                                   "state": "completed", "title": "Google Meet · Dec 4, 2026 at 7:46 PM", "origin": "manual"]
        Localization.configure("en")
        check(SessionNaming.exportName(id: "ID", state: state) == "2026-12-05_11-23-07_Transcriball-ID")
        check(SessionNaming.exportName(id: "ID", state: state, fallbackTimeZone: tokyo) == "2026-12-05_11-23-07_Transcriball-ID")
        check(SessionNaming.legacyGeneratedPrefix(state["title"] as! String) == "Google Meet")
        check(SessionNaming.legacyGeneratedPrefix("Google Meet · Dec 4, 2026 at 7:46\u{202F}PM") == "Google Meet")
        check(SessionNaming.displayTitle(state, timeZone: toronto) == "Meeting · " + SessionNaming.localDate(created, timeZone: toronto))
        check(state["title"] as? String == "Google Meet · Dec 4, 2026 at 7:46 PM") // read-only repair
        let previous = SessionNaming.displayTitle(state, timeZone: toronto)
        let next = created.addingTimeInterval(3600)
        let manual = SessionNaming.newTitle(entered: previous, selectedTitle: previous, automatic: false, createdAt: next, timeZone: toronto)
        check(manual.kind == "generated" && manual.text != previous)
        check(!manual.text.hasPrefix("Google Meet"))
        let custom = SessionNaming.newTitle(entered: "  English with Ana  ", selectedTitle: previous, automatic: false, createdAt: next)
        check(custom.text == "English with Ana" && custom.kind == "custom")
        let automatic = SessionNaming.newTitle(entered: "English with Ana", selectedTitle: nil, automatic: true, createdAt: next)
        check(automatic.kind == "generated" && automatic.text.hasPrefix("Google Meet · "))
        check(SessionNaming.newTitle(entered: "", selectedTitle: nil, automatic: false, createdAt: next).kind == "generated")
        check(SessionNaming.newTitle(entered: "Same name", selectedTitle: nil, automatic: false, createdAt: next).kind == "custom")
        let item = SessionSummary(directory: root.appendingPathComponent("example"), data: state)
        check(item.sidebarTitle == "Meeting")
        state["titleKind"] = "custom"
        check(SessionNaming.displayTitle(state, timeZone: toronto) == state["title"] as? String)
        check(SessionSummary(directory: root.appendingPathComponent("example"), data: state).sidebarTitle == state["title"] as? String)
        state.removeValue(forKey: "titleKind"); state["title"] = "Google Meet · English practice"
        check(SessionNaming.displayTitle(state, timeZone: toronto) == "Google Meet · English practice")
        for language in ["en", "pt", "fr", "es"] {
            Localization.configure(language)
            let result = SessionNaming.newTitle(entered: "", selectedTitle: nil, automatic: false, createdAt: created, timeZone: toronto)
            check(result.text.hasPrefix(L("Reunião") + " · "))
            check(result.text.contains("2026") && result.text.contains("11:23"))
        }
        Localization.configure("en")
        for (iso, expected) in [
            ("2026-12-05T00:46:35Z", "2026-12-04_19-46-35"),
            ("2026-12-05T11:23:07-05:00", "2026-12-05_11-23-07"),
            ("2026-12-05T16:23:07.123Z", "2026-12-05_11-23-07"),
            ("2026-03-08T06:59:59Z", "2026-03-08_01-59-59"),
            ("2026-03-08T07:00:00Z", "2026-03-08_03-00-00"),
            ("2026-11-01T05:30:00Z", "2026-11-01_01-30-00"),
            ("2026-11-01T06:30:00Z", "2026-11-01_01-30-00")
        ] {
            state["createdAt"] = iso
            check(SessionNaming.exportName(id: "ID", state: state) == expected + "_Transcriball-ID")
        }
        state["createdAt"] = "invalid"
        check(SessionNaming.exportName(id: "ID", state: state) == "Transcriball-ID")
        check(SessionNaming.displayTitle(state) == state["title"] as? String)

        // Upgrade an actual v2 receipt, retain user-added files and resume a crash
        // after the export directory exists but before the receipt was committed.
        let path = root.appendingPathComponent("naming-v2.sqlite")
        let old = try LibraryDatabase(path)
        try old.execute("DROP TABLE exports")
        try old.execute("CREATE TABLE exports (session_id TEXT PRIMARY KEY REFERENCES sessions(id), destination TEXT NOT NULL, status TEXT NOT NULL, error TEXT)")
        try old.execute("PRAGMA user_version=2")
        state["createdAt"] = "2026-12-05T16:23:07Z"
        let payload: [String: Any] = ["results": [], "complete": true]
        try old.save(id: "legacy", state: state, transcript: payload, text: "Original transcript")
        let exportRoot = root.appendingPathComponent("naming-exports")
        try old.execute("INSERT INTO exports VALUES (?,?,'pending',NULL)", ["legacy", exportRoot.path])
        let db = try LibraryDatabase(path)
        check(try db.rows("PRAGMA user_version")[0][0] == "3")
        check(try db.session("legacy")!.text == "Original transcript")
        let legacy = exportRoot.appendingPathComponent("Transcriball-legacy")
        let fm = FileManager.default
        try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("Original transcript".utf8).write(to: legacy.appendingPathComponent("transcript.txt"))
        try SessionStore.write(payload, to: legacy.appendingPathComponent("transcript.json"))
        try Data("User reference".utf8).write(to: legacy.appendingPathComponent("chatGptMeeting.txt"))
        check(try AutomaticExport.runPending(db: db, library: root.appendingPathComponent("private")) == 1)
        check(try db.rows("SELECT folder_name FROM exports WHERE session_id='legacy'")[0][0] == "Transcriball-legacy")
        check(try String(contentsOf: legacy.appendingPathComponent("chatGptMeeting.txt"), encoding: .utf8) == "User reference")

        try db.save(id: "new", state: state, transcript: payload, text: "New transcript")
        try db.execute("INSERT INTO exports(session_id,destination,status) VALUES (?,?,'pending')", ["new", exportRoot.path])
        check(try AutomaticExport.runPending(db: db, library: root.appendingPathComponent("private")) == 1)
        let name = "2026-12-05_11-23-07_Transcriball-new"
        check(try db.rows("SELECT folder_name FROM exports WHERE session_id='new'")[0][0] == name)
        check(fm.fileExists(atPath: exportRoot.appendingPathComponent(name + "/transcript.txt").path))
        state["recordingTimeZone"] = tokyo.identifier
        try db.save(id: "new", state: state, transcript: payload, text: "New transcript")
        try db.execute("UPDATE exports SET status='pending' WHERE session_id='new'")
        check(try AutomaticExport.runPending(db: db, library: root.appendingPathComponent("private")) == 1)
        check(try fm.contentsOfDirectory(atPath: exportRoot.path).sorted() == [name, "Transcriball-legacy"].sorted())
        check(try db.rows("PRAGMA integrity_check")[0][0] == "ok")
        let recording = root.appendingPathComponent("recording-metadata")
        _ = try ManualSession(directory: recording, title: manual.text, tracks: [], onChange: { _, _ in },
                              createdAt: created, recordingTimeZone: toronto, titleKind: manual.kind)
        let persisted = try SessionStore.read(recording.appendingPathComponent("session.json"))
        check(persisted["createdAt"] as? String == "2026-12-05T16:23:07Z")
        check(persisted["recordingTimeZone"] as? String == toronto.identifier)
        check(persisted["titleKind"] as? String == "generated")
        return checks
    }
}
