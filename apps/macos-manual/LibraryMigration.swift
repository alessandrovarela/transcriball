import Foundation
import CryptoKit
import Darwin

enum LibraryMigration {
    static func sha(_ file: URL) throws -> String {
        let reader = try FileHandle(forReadingFrom: file); defer { try? reader.close() }
        var hash = SHA256()
        while let bytes = try reader.read(upToCount: 1024*1024), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func manifest(_ root: URL) throws -> [String: String] {
        let fm = FileManager.default
        var result: [String: String] = [:]
        var enumerationError: Error?
        guard let files = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey],
                                       errorHandler: { _, error in enumerationError = error; return false }) else { throw ProbeError.message("Não foi possível ler os arquivos da sessão.") }
        for case let file as URL in files {
            let info = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard info.isSymbolicLink != true else { throw ProbeError.message("A migração não aceita links simbólicos.") }
            if info.isRegularFile == true { result[String(file.path.dropFirst(root.path.count+1))] = try sha(file) }
        }
        if let enumerationError { throw enumerationError }
        return result
    }
    static func digest(_ manifest: [String: String]) throws -> String {
        SHA256.hash(data: try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]))
            .map { String(format: "%02x", $0) }.joined()
    }
    static func migrate(from legacy: URL, to root: URL, db: LibraryDatabase) throws -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacy.path), legacy.standardizedFileURL != root.standardizedFileURL else { return 0 }
        let folders = try fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: [.isSymbolicLinkKey])
        var count = 0
        for source in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard fm.fileExists(atPath: source.appendingPathComponent("session.json").path) else { continue }
            guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw ProbeError.message("A migração não aceita links simbólicos.")
            }
            let id = source.lastPathComponent
            guard UUID(uuidString: id) != nil else { throw ProbeError.message("Identificador de sessão inválido na migração.") }
            let state = try SessionStore.read(source.appendingPathComponent("session.json"))
            guard !["recording", "paused", "finishing", "transcribing"].contains(state["state"] as? String ?? "") else {
                throw ProbeError.message("Encerre a gravação na versão anterior antes de migrar.")
            }
            let before = try manifest(source), hash = try digest(before)
            if let imported = try db.rows("SELECT source_hash FROM migrations WHERE origin=?", [source.path]).first {
                guard imported[0] == hash, try db.session(id) != nil,
                      fm.fileExists(atPath: root.appendingPathComponent(id).path) else {
                    throw ProbeError.message("A origem da migração mudou ou o destino está ausente. Os originais foram preservados.")
                }
                continue
            }
            guard try db.session(id) == nil else { throw ProbeError.message("Conflito de migração; nenhuma sessão foi sobrescrita.") }
            let destination = root.appendingPathComponent(id)
            if fm.fileExists(atPath: destination.path) {
                guard try manifest(destination) == before else { throw ProbeError.message("Conflito de migração; nenhuma sessão foi sobrescrita.") }
            } else {
                let stage = root.appendingPathComponent(".incoming-" + id)
                if fm.fileExists(atPath: stage.path) { try fm.removeItem(at: stage) }
                try fm.copyItem(at: source, to: stage)
                guard try manifest(stage) == before, try manifest(source) == before else {
                    throw ProbeError.message("A verificação da cópia falhou. Os originais foram preservados.")
                }
                try fm.moveItem(at: stage, to: destination)
            }
            let transcript = try SessionStore.read(destination.appendingPathComponent("transcript.json"))
            let text = try String(contentsOf: destination.appendingPathComponent("transcript.txt"), encoding: .utf8)
            guard try manifest(source) == before else { throw ProbeError.message("A verificação da cópia falhou. Os originais foram preservados.") }
            try db.transaction {
                try db.save(id: id, state: state, transcript: transcript, text: text)
                try db.execute("INSERT INTO migrations VALUES (?,?,?)", [source.path, id, hash])
            }
            count += 1
        }
        return count
    }
}

final class LibraryLease {
    private var fd: Int32 = -1
    init(_ root: URL) throws {
        fd = open(root.appendingPathComponent(".library.lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if fd >= 0 { close(fd); fd = -1 }
            throw ProbeError.message("A biblioteca já está aberta em outra instância do Transcriball.")
        }
    }
    deinit { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
}
