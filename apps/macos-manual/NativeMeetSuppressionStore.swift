import Foundation
import CryptoKit

// Separate from diagnostics: local keyed room fingerprints, never URLs, titles,
// browser/AX IDs or transcripts. A malformed/unwritable store vetoes auto-start.
final class NativeMeetSuppressionStore {
    private struct State: Codable {
        var schema = 1
        var key: Data
        var rooms: Set<String> = []
    }
    private let url: URL
    private var state: State
    var rooms: Set<String> { state.rooms }
    var identityKey: Data { state.key }

    init(root: URL) throws {
        url = root.appendingPathComponent("native-meet-suppression.json")
        if FileManager.default.fileExists(atPath: url.path) {
            state = try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
            guard state.schema == 1, state.key.count == 32,
                  state.rooms.allSatisfy({ $0.count == 64 && $0.allSatisfy { $0.isHexDigit } }) else {
                throw ProbeError.message("Invalid native suppression state")
            }
        } else {
            state = State(key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
            try write(state)
        }
    }
    func save(_ rooms: Set<String>) throws {
        guard rooms != state.rooms else { return }
        var next = state; next.rooms = rooms
        try write(next); state = next
    }
    private func write(_ value: State) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    static func identity(_ address: String, key: Data) -> String? {
        guard let room = NativeMeetAccessibility.roomCode(address) else { return nil }
        return HMAC<SHA256>.authenticationCode(for: Data(room.utf8), using: SymmetricKey(data: key))
            .map { String(format: "%02x", $0) }.joined()
    }
}
