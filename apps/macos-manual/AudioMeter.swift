import Foundation

// Consumer-only statistics. Never read a Rust queue from the UI or alter PCM.
struct AudioMeter {
    private var squares = 0.0
    private var frames: UInt64 = 0
    private var peak = 0.0
    private var lastReceived: Double?
    private var started = ProcessInfo.processInfo.systemUptime

    mutating func receive(rms: Float, peak: Float, frames: UInt32, now: Double) {
        guard rms.isFinite, peak.isFinite, frames > 0 else { return }
        squares += Double(rms) * Double(rms) * Double(frames)
        self.frames += UInt64(frames)
        self.peak = max(self.peak, Double(peak))
        lastReceived = now
    }
    mutating func reset(now: Double = ProcessInfo.processInfo.systemUptime) {
        self = AudioMeter(); started = now
    }
    mutating func take(now: Double) -> AudioLevel {
        let rms = frames > 0 ? sqrt(squares / Double(frames)) : 0
        let level = rms > 0 ? min(1, max(0, (20 * log10(rms) + 60) / 60)) : 0
        let fresh = lastReceived.map { now - $0 <= 1 } ?? false
        let reading = AudioLevel(level: fresh ? level : 0, peak: fresh ? peak : 0,
                                 rmsDB: rms > 0 ? 20 * log10(rms) : -120,
                                 receiving: fresh, stalled: !fresh && now - started >= 5,
                                 hasSamples: frames > 0)
        squares = 0; frames = 0; peak = 0
        return reading
    }
}

struct AudioLevel: Sendable {
    var level = 0.0
    var peak = 0.0
    var rmsDB = -120.0
    var receiving = false
    var stalled = false
    var hasSamples = false
}

enum StorageBudget {
    static let startBytes: UInt64 = 512 * 1024 * 1024
    static let reserveBytes: UInt64 = 256 * 1024 * 1024
    static func available(at directory: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        guard let bytes = attributes[.systemFreeSize] as? NSNumber else {
            throw ProbeError.message("Não foi possível verificar o espaço livre para gravar.")
        }
        return bytes.uint64Value
    }
    static func require(_ available: UInt64, minimum: UInt64) throws {
        guard available >= minimum else {
            throw ProbeError.message("Pouco espaço em disco. Libere espaço antes de gravar; os arquivos existentes foram preservados.")
        }
    }
}
