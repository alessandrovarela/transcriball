import Foundation

enum BrandMigration {
    // Compatibility names are intentional: never rewrite an existing recording.
    static let formerName = "Transcritor"
    static func run(in support: URL) throws {
        let fm = FileManager.default
        let old = support.appendingPathComponent(formerName)
        let new = support.appendingPathComponent("Transcriball")
        guard fm.fileExists(atPath: old.path) else { return }
        guard !fm.fileExists(atPath: new.path) else {
            throw ProbeError.message("Existem duas bibliotecas. Feche os aplicativos e preserve ambas para revisar a migração.")
        }
        let lease = try LibraryLease(old)
        defer { withExtendedLifetime(lease) {} }
        // Same parent/volume: atomic rename, including SQLite WAL and SHM, no copy.
        try fm.moveItem(at: old, to: new)
    }
    static func exportFolder(_ saved: String) -> String {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return saved == documents.appendingPathComponent(formerName + "/Exports").path
            ? documents.appendingPathComponent("Transcriball/Exports").path : saved
    }
}
