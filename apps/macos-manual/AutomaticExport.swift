import Foundation

enum AutomaticExport {
    // A completed export is immutable. A new chosen destination does not rewrite it.
    static func runPending(db: LibraryDatabase, library: URL) throws -> Int {
        var done = 0
        for row in try db.rows("SELECT e.session_id,e.destination,e.folder_name FROM exports e JOIN sessions s ON s.id=e.session_id WHERE e.status!='done' AND s.state='completed'") {
            let id = row[0]
            do {
                guard let session = try db.session(id) else { continue }
                let root = URL(fileURLWithPath: row[1]).standardizedFileURL.resolvingSymlinksInPath()
                let privateRoot = library.standardizedFileURL.resolvingSymlinksInPath()
                guard root.path != privateRoot.path, !root.path.hasPrefix(privateRoot.path + "/") else {
                    throw ProbeError.message("Escolha uma pasta de exportação fora da biblioteca.")
                }
                let fm = FileManager.default
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                let legacyName = "Transcriball-" + id
                let folderName = row[2].isEmpty
                    ? (fm.fileExists(atPath: root.appendingPathComponent(legacyName).path)
                       ? legacyName : SessionNaming.exportName(id: id, state: session.state))
                    : row[2]
                // Save the chosen basename before filesystem writes, so retries
                // remain idempotent even if the Mac changes timezone afterwards.
                if row[2].isEmpty { try db.execute("UPDATE exports SET folder_name=? WHERE session_id=?", [folderName, id]) }
                let destination = root.appendingPathComponent(folderName)
                let text = Data(session.text.utf8)
                let json = try JSONSerialization.data(withJSONObject: session.transcript, options: [.prettyPrinted, .sortedKeys])
                if fm.fileExists(atPath: destination.path) {
                    // Covers crash after atomic rename and before the SQLite receipt.
                    guard try Data(contentsOf: destination.appendingPathComponent("transcript.txt")) == text,
                          try Data(contentsOf: destination.appendingPathComponent("transcript.json")) == json else {
                        throw ProbeError.message("A pasta de exportação já contém arquivos diferentes; nada foi sobrescrito.")
                    }
                } else {
                    let stage = root.appendingPathComponent(".transcriball-" + UUID().uuidString)
                    try fm.createDirectory(at: stage, withIntermediateDirectories: false)
                    defer { try? fm.removeItem(at: stage) }
                    try text.write(to: stage.appendingPathComponent("transcript.txt"), options: .atomic)
                    try json.write(to: stage.appendingPathComponent("transcript.json"), options: .atomic)
                    try fm.moveItem(at: stage, to: destination)
                }
                try db.execute("UPDATE exports SET status='done',error=NULL WHERE session_id=?", [id])
                done += 1
            } catch {
                try db.execute("UPDATE exports SET status='failed',error=? WHERE session_id=?", [error.localizedDescription, id])
            }
        }
        return done
    }
}
