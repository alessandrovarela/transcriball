import Foundation

enum SessionStore {
    static var database: LibraryDatabase?
    private static var lease: LibraryLease?
    static var libraryRoot: URL {
        if let i = CommandLine.arguments.firstIndex(of: "--library-root"), CommandLine.arguments.count > i+1 {
            return URL(fileURLWithPath: CommandLine.arguments[i+1])
        }
        if let i = CommandLine.arguments.firstIndex(of: "--session-root"), CommandLine.arguments.count > i+1 {
            return URL(fileURLWithPath: CommandLine.arguments[i+1]).deletingLastPathComponent()
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Transcriball")
    }
    static var root: URL {
        if let i = CommandLine.arguments.firstIndex(of: "--session-root"), CommandLine.arguments.count > i + 1 {
            return URL(fileURLWithPath: CommandLine.arguments[i + 1])
        }
        return libraryRoot.appendingPathComponent("sessions")
    }
    @discardableResult static func prepare(migrate: Bool = true) throws -> Int {
        let fm = FileManager.default
        if migrate && !CommandLine.arguments.contains("--library-root") && !CommandLine.arguments.contains("--session-root") {
            try BrandMigration.run(in: libraryRoot.deletingLastPathComponent())
        }
        try fm.createDirectory(at: libraryRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        lease = try LibraryLease(libraryRoot)
        let db = try LibraryDatabase(libraryRoot.appendingPathComponent("library.sqlite"))
        database = db
        return 0
    }
    static func managed(_ directory: URL) -> Bool { directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL }
    static func checkpoint(directory: URL, state: [String: Any], transcript: [String: Any], text: String) throws {
        if managed(directory) {
            guard let db = database else { throw ProbeError.message("A biblioteca não está disponível.") }
            try db.transaction {
                try db.save(id: directory.lastPathComponent, state: state, transcript: transcript, text: text)
                if let destination = state["autoExportFolder"] as? String {
                    try db.execute("INSERT OR IGNORE INTO exports (session_id,destination,status) VALUES (?,?,'pending')", [directory.lastPathComponent, destination])
                }
            }
        }
        // Recovery mirrors are written after the authoritative transaction. If a
        // mirror write fails, the SQLite tuple still contains a coherent checkpoint.
        try write(state, to: directory.appendingPathComponent("session.json"))
        try write(transcript, to: directory.appendingPathComponent("transcript.json"))
        try text.write(to: directory.appendingPathComponent("transcript.txt"), atomically: true, encoding: .utf8)
    }
    static func snapshot(_ directory: URL) throws -> (state: [String: Any], transcript: [String: Any], text: String) {
        if managed(directory), let db = database, let row = try db.session(directory.lastPathComponent) { return row }
        return (try read(directory.appendingPathComponent("session.json")),
                try read(directory.appendingPathComponent("transcript.json")),
                try String(contentsOf: directory.appendingPathComponent("transcript.txt"), encoding: .utf8))
    }
    static func rename(_ directory: URL, title: String) throws {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var saved = try snapshot(directory)
        guard !name.isEmpty, !["recording", "paused", "finishing", "transcribing"].contains(saved.state["state"] as? String ?? "") else {
            throw ProbeError.message(L("Informe um título e aguarde a sessão terminar antes de salvar."))
        }
        saved.state["title"] = name
        saved.state["titleKind"] = "custom"
        try checkpoint(directory: directory, state: saved.state, transcript: saved.transcript, text: saved.text)
    }
    static func read(_ url: URL) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw ProbeError.message("Arquivo de sessão inválido")
        }
        return value
    }
    static func write(_ value: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
            .write(to: url, options: .atomic)
    }
    static func clock(_ seconds: Double) -> String {
        let n = max(0, Int(seconds)); return String(format: "%02d:%02d:%02d", n / 3600, (n / 60) % 60, n % 60)
    }
    static func label(_ source: String) -> String { source == "system" ? "Sistema" : "Microfone" }
    static func text(_ results: [[String: Any]]) -> String {
        results.sorted {
            let a = $0["startSeconds"] as? Double ?? 0, b = $1["startSeconds"] as? Double ?? 0
            return a == b ? ($0["source"] as? String ?? "") < ($1["source"] as? String ?? "") : a < b
        }.map { r in
            let source = label(r["source"] as? String ?? "system")
            let state = r["final"] as? Bool == true ? "" : " · Prévia"
            return "[\(clock(r["startSeconds"] as? Double ?? 0))] \(source)\(state)\n\(r["text"] as? String ?? "")"
        }.joined(separator: "\n\n")
    }
    static func summaries() throws -> [SessionSummary] {
        if let database { return try database.summaries(root: root) }
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { directory in
            guard let data = try? read(directory.appendingPathComponent("session.json")) else { return nil }
            return SessionSummary(directory: directory, data: data)
        }.sorted { $0.created > $1.created }
    }
    // Recover only app-owned, fixed-format PCM archives; never discard the original.
    static func recoverInterrupted() throws {
        for item in try summaries() where ["recording", "paused", "finishing", "transcribing"].contains(item.state) {
            do {
                var saved = try snapshot(item.directory)
                for source in ["system", "microphone"] {
                    let url = item.directory.appendingPathComponent(source + ".wav")
                    if FileManager.default.fileExists(atPath: url.path) { _ = try AudioArchive.repair(url) }
                }
                saved.state["state"] = "interrupted"
                saved.state["message"] = "Sessão interrompida. Áudio preservado; reprocessar recupera os trechos pendentes."
                try checkpoint(directory: item.directory, state: saved.state, transcript: saved.transcript, text: saved.text)
            } catch {
                // Leave unreadable audio intact for diagnosis instead of guessing a sample rate.
                if var saved = try? snapshot(item.directory) {
                    saved.state["state"] = "interrupted"; saved.state["message"] = "Recuperação requer atenção: \(error.localizedDescription)"
                    try checkpoint(directory: item.directory, state: saved.state, transcript: saved.transcript, text: saved.text)
                }
            }
        }
    }
}

struct SessionSummary: Identifiable {
    let directory: URL
    let data: [String: Any]
    var id: String { directory.lastPathComponent }
    var title: String { SessionNaming.displayTitle(data) }
    var sidebarTitle: String {
        let kind = data["titleKind"] as? String
        let generated = kind == "generated" || (kind == nil && SessionNaming.legacyGeneratedPrefix(data["title"] as? String ?? "") != nil)
        return generated && SessionNaming.date(created) != nil ? title.components(separatedBy: " · ")[0] : title
    }
    var localCreated: String { SessionNaming.date(created).map { SessionNaming.localDate($0) } ?? "" }
    var state: String { data["state"] as? String ?? "interrupted" }
    var created: String { data["createdAt"] as? String ?? "" }
    var status: String {
        switch state {
        case "recording": return "Gravando"
        case "paused": return "Pausada"
        case "finishing", "transcribing": return "Transcrevendo"
        case "completed": return "Salva"
        default: return "Áudio salvo · texto pendente"
        }
    }
}

struct ManualChunk {
    let source: String
    let index: Int
    let start: UInt64
    let end: UInt64
    let rate: Double
    var id: String { String(format: "%@-%05d", source, index) }
    var filename: String { "segments/\(id).wav" }
    var json: [String: Any] { ["source": source, "index": index, "startFrame": start, "endFrame": end, "rate": rate] }
    init(source: String, index: Int, start: UInt64, end: UInt64, rate: Double) {
        self.source = source; self.index = index; self.start = start; self.end = end; self.rate = rate
    }
    init(_ data: [String: Any]) throws {
        guard let source = data["source"] as? String, ["system", "microphone"].contains(source),
              let index = data["index"] as? Int, index >= 0,
              let start = data["startFrame"] as? UInt64, let end = data["endFrame"] as? UInt64,
              let rate = data["rate"] as? Double, rate.isFinite, rate >= 8000, rate <= 96000,
              end > start, Double(end-start) <= rate * 60 else { throw ProbeError.message("Trecho salvo inválido") }
        self.init(source: source, index: index, start: start, end: end, rate: rate)
    }
}

enum AudioArchive {
    static func read32(_ data: Data, _ offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[offset + $1]) << (8 * $1) }
    }
    static func put32(_ value: UInt32, in data: inout Data, at offset: Int) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.replaceSubrange(offset..<offset+4, with: $0) }
    }
    static func repair(_ url: URL) throws -> (UInt64, Double) {
        let handle = try FileHandle(forUpdating: url); defer { try? handle.close() }
        guard var header = try handle.read(upToCount: 44), header.count == 44,
              String(data: header[0..<4], encoding: .ascii) == "RIFF",
              String(data: header[36..<40], encoding: .ascii) == "data",
              header[20] == 3, header[22] == 1, header[34] == 32 else {
            throw ProbeError.message("Arquivo de áudio sem cabeçalho recuperável")
        }
        let rate = Double(read32(header, 24)), length = try handle.seekToEnd()
        guard rate >= 8000, rate <= 96000, length >= 44, length - 44 <= UInt64(UInt32.max - 36),
              (length - 44) % 4 == 0 else { throw ProbeError.message("Formato ou tamanho de áudio inválido") }
        put32(UInt32(length-8), in: &header, at: 4); put32(UInt32(length-44), in: &header, at: 40)
        try handle.seek(toOffset: 0); try handle.write(contentsOf: header); try handle.synchronize()
        return ((length-44)/4, rate)
    }
    static func slice(_ archive: URL, chunk: ManualChunk, destination: URL) throws {
        let reader = try FileHandle(forReadingFrom: archive); defer { try? reader.close() }
        guard var header = try reader.read(upToCount: 44), header.count == 44,
              Double(read32(header, 24)) == chunk.rate else { throw ProbeError.message("Taxa do arquivo inconsistente") }
        let size = Int((chunk.end-chunk.start)*4)
        try reader.seek(toOffset: 44 + chunk.start*4)
        guard let bytes = try reader.read(upToCount: size), bytes.count == size else { throw ProbeError.message("Trecho incompleto") }
        put32(UInt32(size+36), in: &header, at: 4); put32(UInt32(size), in: &header, at: 40)
        header.append(bytes); try header.write(to: destination, options: .atomic)
    }
}
