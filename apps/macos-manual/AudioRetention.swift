import Foundation
import CryptoKit

enum AudioRetentionPolicy: String, Codable {
    case deleteAfterTranscription, keep
    static func forSession(_ state: [String: Any]) throws -> Self {
        // Never apply a new global default retroactively to historical recordings.
        guard let value = state["audioRetention"] else { return .keep }
        guard let text = value as? String, let policy = Self(rawValue: text) else {
            throw ProbeError.message("Política de áudio inválida; arquivos preservados.")
        }
        return policy
    }
}

enum AudioRetention {
    struct Entry: Codable {
        let path: String
        let sha256: String
        let bytes: UInt64
    }
    struct Report {
        var removedBytes: UInt64 = 0
        var errors: [String] = []
    }
    // Only known app-owned files, never a recursive directory deletion. Symlink
    // resolution must not escape the exact managed session directory.
    static func safe(_ relative: String, in directory: URL) throws -> URL {
        let allowed = relative == "system.wav" || relative == "microphone.wav" ||
            relative.range(of: #"^segments/(system|microphone)-[0-9]{5}\.wav$"#, options: .regularExpression) != nil
        let url = directory.appendingPathComponent(relative).standardizedFileURL
        guard allowed, directory.standardizedFileURL == directory.resolvingSymlinksInPath().standardizedFileURL,
              url == url.resolvingSymlinksInPath().standardizedFileURL else {
            throw ProbeError.message("Caminho de áudio inválido; arquivos preservados.")
        }
        return url
    }
    static func entry(_ relative: String, in directory: URL) throws -> Entry {
        let url = try safe(relative, in: directory)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! NSNumber
        return Entry(path: relative, sha256: try LibraryMigration.sha(url), bytes: size.uint64Value)
    }
    static func chunks(_ state: [String: Any], _ transcript: [String: Any]) throws -> [ManualChunk] {
        guard state["state"] as? String == "completed", state["pendingChunks"] as? Int == 0,
              transcript["complete"] as? Bool == true,
              let rows = state["chunks"] as? [[String: Any]], !rows.isEmpty,
              let results = transcript["results"] as? [[String: Any]], results.count == rows.count else {
            throw ProbeError.message("Transcrição ainda não concluída; áudio preservado.")
        }
        let chunks = try rows.map { try ManualChunk($0) }
        let ids = results.compactMap { $0["id"] as? String }
        guard Set(ids).count == rows.count, Set(ids) == Set(chunks.map(\.id)),
              results.allSatisfy({ $0["final"] as? Bool == true }) else {
            throw ProbeError.message("Transcrição ainda não concluída; áudio preservado.")
        }
        return chunks
    }
    // Hash the original PCM as each worker WAV would have been serialized. This
    // proves that removing fragments leaves the identical model input recoverable,
    // even if some fragments have already been removed by a journaled earlier run.
    static func originals(directory: URL, chunks: [ManualChunk], transcript: [String: Any]) throws -> [Entry] {
        let results = Dictionary(uniqueKeysWithValues: (transcript["results"] as! [[String: Any]]).map { ($0["id"] as! String, $0) })
        var archives: [Entry] = []
        for source in Set(chunks.map(\.source)).sorted() {
            let url = try safe(source + ".wav", in: directory)
            let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
            guard let header = try file.read(upToCount: 44), header.count == 44,
                  String(data: header[0..<4], encoding: .ascii) == "RIFF",
                  String(data: header[36..<40], encoding: .ascii) == "data",
                  header[20] == 3, header[22] == 1, header[34] == 32 else {
                throw ProbeError.message("Áudio original não confere; limpeza cancelada.")
            }
            let size = try file.seekToEnd()
            guard size >= 44, (size-44) % 4 == 0, UInt64(AudioArchive.read32(header, 40)) == size-44 else {
                throw ProbeError.message("Áudio original não confere; limpeza cancelada.")
            }
            var end: UInt64 = 0
            for (index, chunk) in chunks.filter({ $0.source == source }).sorted(by: { $0.index < $1.index }).enumerated() {
                guard chunk.index == index, chunk.start == end, chunk.end*4+44 <= size,
                      chunk.rate == Double(AudioArchive.read32(header, 24)) else {
                    throw ProbeError.message("Áudio original não confere; limpeza cancelada.")
                }
                var copy = header
                let count = (chunk.end-chunk.start)*4
                AudioArchive.put32(UInt32(count+36), in: &copy, at: 4)
                AudioArchive.put32(UInt32(count), in: &copy, at: 40)
                var hash = SHA256(); hash.update(data: copy)
                try file.seek(toOffset: 44+chunk.start*4)
                var remaining = count
                while remaining > 0 {
                    guard let bytes = try file.read(upToCount: Int(min(remaining, 1024*1024))), !bytes.isEmpty else {
                        throw ProbeError.message("Áudio original não confere; limpeza cancelada.")
                    }
                    hash.update(data: bytes); remaining -= UInt64(bytes.count)
                }
                let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
                guard results[chunk.id]?["audioSHA256"] as? String == digest else {
                    throw ProbeError.message("Áudio original não confere; limpeza cancelada.")
                }
                end = chunk.end
            }
            guard end*4+44 == size else { throw ProbeError.message("Áudio original não confere; limpeza cancelada.") }
            archives.append(try entry(source + ".wav", in: directory))
        }
        return archives
    }
    @discardableResult static func execute(_ entries: [Entry], kind: String, id: String, directory: URL,
                                          db: LibraryDatabase, afterRemove: (String) throws -> Void) throws -> UInt64 {
        let json = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        // The durable plan precedes every unlink, including removal of originals.
        try db.execute("INSERT OR IGNORE INTO cleanup VALUES (?,?,?,'pending',NULL)", [id, kind, json])
        let row = try db.rows("SELECT manifest,status FROM cleanup WHERE session_id=? AND kind=?", [id, kind])[0]
        if row[1] == "done" { return 0 }
        let plan = try JSONDecoder().decode([Entry].self, from: Data(row[0].utf8))
        var removed: UInt64 = 0
        for item in plan {
            guard (kind == "audio") == !item.path.hasPrefix("segments/") else {
                throw ProbeError.message("Caminho de áudio inválido; arquivos preservados.")
            }
            let url = try safe(item.path, in: directory)
            guard FileManager.default.fileExists(atPath: url.path) else { continue } // Resume after unlink/crash.
            guard try LibraryMigration.sha(url) == item.sha256 else {
                throw ProbeError.message("Áudio original não confere; limpeza cancelada.")
            }
            try FileManager.default.removeItem(at: url); removed += item.bytes
            try afterRemove(item.path)
        }
        try db.execute("UPDATE cleanup SET status='done',error=NULL WHERE session_id=? AND kind=?", [id, kind])
        return removed
    }
    static func clean(db: LibraryDatabase, library: URL, afterRemove: (String) throws -> Void = { _ in }) -> Report {
        var report = Report()
        do {
            for row in try db.rows("SELECT id FROM sessions WHERE state='completed'") {
                let id = row[0]
                var kind = "segments"
                do {
                    guard UUID(uuidString: id) != nil else { continue }
                    guard let saved = try db.session(id) else { continue }
                    let policy = try AudioRetentionPolicy.forSession(saved.state)
                    let receipts = try db.rows("SELECT kind,status FROM cleanup WHERE session_id=?", [id])
                    let segmentsDone = receipts.contains { $0 == ["segments", "done"] }
                    let audioDone = receipts.contains { $0 == ["audio", "done"] }
                    if segmentsDone && (policy == .keep || audioDone) { continue }
                    let chunks = try chunks(saved.state, saved.transcript)
                    let directory = library.appendingPathComponent("sessions").appendingPathComponent(id)
                    guard try LibraryDatabase.encode(SessionStore.read(directory.appendingPathComponent("transcript.json"))) == LibraryDatabase.encode(saved.transcript),
                          try Data(contentsOf: directory.appendingPathComponent("transcript.txt")) == Data(saved.text.utf8) else {
                        throw ProbeError.message("A transcrição salva não confere; limpeza cancelada.")
                    }
                    var archived: [Entry]?
                    let existing = try db.rows("SELECT status FROM cleanup WHERE session_id=? AND kind='segments'", [id])
                    if existing.isEmpty {
                        archived = try originals(directory: directory, chunks: chunks, transcript: saved.transcript)
                        var fragments: [Entry] = []
                        let results = Dictionary(uniqueKeysWithValues: (saved.transcript["results"] as! [[String: Any]]).map { ($0["id"] as! String, $0) })
                        for chunk in chunks {
                            let url = try safe(chunk.filename, in: directory)
                            if FileManager.default.fileExists(atPath: url.path) {
                                let item = try entry(chunk.filename, in: directory)
                                guard item.sha256 == results[chunk.id]?["audioSHA256"] as? String else {
                                    throw ProbeError.message("Áudio original não confere; limpeza cancelada.")
                                }
                                fragments.append(item)
                            }
                        }
                        report.removedBytes += try execute(fragments, kind: kind, id: id, directory: directory, db: db, afterRemove: afterRemove)
                    } else {
                        report.removedBytes += try execute([], kind: kind, id: id, directory: directory, db: db, afterRemove: afterRemove)
                    }
                    if policy == .deleteAfterTranscription {
                        kind = "audio"
                        if try db.rows("SELECT status FROM cleanup WHERE session_id=? AND kind='audio'", [id]).isEmpty {
                            let files = try archived ?? originals(directory: directory, chunks: chunks, transcript: saved.transcript)
                            report.removedBytes += try execute(files, kind: kind, id: id, directory: directory, db: db, afterRemove: afterRemove)
                        } else {
                            report.removedBytes += try execute([], kind: kind, id: id, directory: directory, db: db, afterRemove: afterRemove)
                        }
                    }
                } catch {
                    try? db.execute("UPDATE cleanup SET status='failed',error=? WHERE session_id=? AND kind=?", [error.localizedDescription, id, kind])
                    report.errors.append(error.localizedDescription)
                }
            }
        } catch { report.errors.append(error.localizedDescription) }
        return report
    }
}
