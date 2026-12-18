import Foundation

// One session owns both attempts. Never overlap HAL owners, discard captured
// samples, retry permission denial, or revive a manually cancelled participation.
@MainActor
struct CaptureStartup {
    var deadlineSeconds: Double = 20
    var bufferSeconds: Double = 5
    var pollNanoseconds: UInt64 = 100_000_000

    func run(tracks: [Track], make: () -> CaptureDevices = { CaptureDevices() },
             valid: () -> Bool, confirm: () async throws -> Void, frames: () -> [UInt64],
             assigned: (CaptureDevices) -> Void,
             expired: @escaping (CaptureDevices) -> Void,
             retrying: () -> Void, retryAllowed: () -> Bool = { true },
             report: (Int, CaptureDevices, String) -> Void = { _, _, _ in }) async throws {
        let baseline = frames()
        for attempt in 0...1 {
            guard valid(), !Task.isCancelled else { throw CancellationError() }
            try await confirm()
            guard valid(), !Task.isCancelled else { throw CancellationError() }
            let owner = make(); assigned(owner)
            owner.armDeadline(seconds: deadlineSeconds) { expired(owner) }
            do {
                try await owner.prepare(tracks)
                guard valid(), !Task.isCancelled else { throw CancellationError() }
                try await confirm()
                guard valid(), !Task.isCancelled else { throw CancellationError() }
                try await owner.activate()
                let bufferDeadline = ProcessInfo.processInfo.systemUptime + bufferSeconds
                owner.cancellation.mark("first-buffers")
                while true {
                    guard valid(), !Task.isCancelled else { throw CancellationError() }
                    try owner.cancellation.check()
                    let current = frames()
                    if current.count == tracks.count && baseline.count == tracks.count &&
                        zip(current, baseline).allSatisfy({ $0 > $1 }) { break }
                    guard ProcessInfo.processInfo.systemUptime < bufferDeadline else {
                        throw ProbeError.message("Uma fonte não enviou áudio em 5 segundos. Verifique as permissões e os dispositivos.")
                    }
                    try await Task.sleep(nanoseconds: pollNanoseconds)
                }
                try await confirm()
                guard valid(), !Task.isCancelled else { throw CancellationError() }
                try owner.completeStartup()
                report(attempt, owner, "ready")
                return
            } catch {
                // This await may wait for HAL, but never blocks the main actor.
                // A stopped or cancelled app can revoke valid() while it waits.
                await owner.stop()
                report(attempt, owner, owner.didTimeOut ? "timeout" : "failed-or-cancelled")
                guard valid(), !Task.isCancelled else { throw CancellationError() }
                if owner.didTimeOut && attempt == 0 && frames() == baseline && retryAllowed() {
                    try await confirm() // Fresh authority/participation required after teardown.
                    retrying()
                    continue
                }
                if owner.didTimeOut {
                    throw ProbeError.message("Não foi possível iniciar o áudio após a espera do macOS. Os dados recebidos foram preservados. Tente novamente.")
                }
                throw error
            }
        }
    }
}
