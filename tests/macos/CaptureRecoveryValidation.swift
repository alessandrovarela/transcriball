import Foundation

// Exercises the same startup coordinator used by ManualModel; no real devices.
enum CaptureRecoveryValidation {
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        private var count: UInt64 = 0
        private var allowed = true
        func event(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
        var events: [String] { lock.lock(); defer { lock.unlock() }; return values }
        var frames: [UInt64] { lock.lock(); defer { lock.unlock() }; return [count] }
        var valid: Bool { lock.lock(); defer { lock.unlock() }; return allowed }
        func revoke() { lock.lock(); allowed = false; lock.unlock() }
        func receive() { lock.lock(); count += 48; lock.unlock() }
    }
    final class Backend: CaptureDeviceBackend {
        let index: Int, state: State
        var queuedTrack: Track?
        let slow: Bool, receiveEarly: Bool, fail: Bool, revokeOnStop: Bool, produce: Bool
        init(_ index: Int, _ state: State, slow: Bool = false, receiveEarly: Bool = false,
             fail: Bool = false, revokeOnStop: Bool = false, produce: Bool = true) {
            self.index = index; self.state = state; self.slow = slow; self.receiveEarly = receiveEarly
            self.fail = fail; self.revokeOnStop = revokeOnStop; self.produce = produce
        }
        func prepare(tracks: [Track], cancellation: CaptureCancellation) throws {
            state.event("prepare\(index)"); cancellation.mark("fake-hal-callback")
            if receiveEarly { state.receive() }
            if let queuedTrack {
                let samples = [Float](repeating: 0.1, count: 48)
                samples.withUnsafeBufferPointer { enqueue(queuedTrack, $0.baseAddress!, frames: 48, stride: 1, rate: 48000, host: 1, ticksPerFrame: 1) }
            }
            if slow { Thread.sleep(forTimeInterval: 0.08) }
            if fail { throw ProbeError.message("injected backend error") }
        }
        func activate() throws { state.event("activate\(index)"); if produce { state.receive() } }
        func stop() { state.event("stop\(index)"); if revokeOnStop { state.revoke() } }
    }
    @MainActor static func run() async throws {
        var passed: [String] = []
        func check(_ value: Bool, _ label: String) throws {
            guard value else { throw ProbeError.message("Capture recovery: " + label) }; passed.append(label)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("transcriball-recovery-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let track = try Track("system", directory: root)
        let config = CaptureStartup(deadlineSeconds: 0.025, bufferSeconds: 0.01, pollNanoseconds: 1_000_000)
        for scenario in ["recover", "cancel", "ended", "partial", "twice", "error", "no-buffers", "normal", "archive-error", "queued"] {
            let state = State(); var owners: [CaptureDevices] = []; var reports: [String] = []; var retries = 0
            var error: Error?
            do {
                try await config.run(tracks:[track], make: {
                    let index = owners.count + 1
                    let slow = (index == 1 && !["error","normal","no-buffers"].contains(scenario)) || scenario == "twice"
                    let backend = Backend(index, state, slow: slow,
                        receiveEarly: scenario == "partial", fail: scenario == "error",
                        revokeOnStop: scenario == "cancel", produce: scenario != "no-buffers")
                    if scenario == "queued" { backend.queuedTrack = track }
                    let owner = CaptureDevices(backend: backend)
                    owners.append(owner); return owner
                }, valid: { state.valid }, confirm: {
                    if scenario == "ended" && state.events.contains("stop1") { throw ProbeError.message("meeting ended") }
                }, frames: {
                    if scenario == "queued" { track.drain(); return [track.frames] }
                    return state.frames
                }, assigned: { _ in }, expired: { _ in },
                retrying: { retries += 1 }, retryAllowed: { scenario != "archive-error" }, report: { _,owner,outcome in
                    reports.append(outcome)
                    if owner.didTimeOut {
                        precondition(owner.cancellation.trace.contains { $0["stage"] == "timeout-at-fake-hal-callback" })
                    }
                })
            } catch let caught { error = caught }
            if ["recover", "normal"].contains(scenario) {
                try check(error == nil, "\(scenario): startup succeeds")
                try check(reports.last == "ready", "\(scenario): success reported after buffers")
            } else { try check(error != nil, "\(scenario): failure stays visible") }
            let expected = ["recover", "twice"].contains(scenario) ? 2 : 1
            try check(owners.count == expected, "\(scenario): bounded number of owners")
            try check(retries == expected-1, "\(scenario): no unrequested retries")
            if expected == 2 {
                try check(state.events.firstIndex(of:"stop1")! < state.events.firstIndex(of:"prepare2")!, "\(scenario): teardown before new prepare")
                try check(!state.events.contains("activate1"), "\(scenario): timed out owner never activates late")
            }
            if scenario == "queued" { try check(track.frames == 48, "queued: pending PCM is counted before retry decision") }
            if scenario == "partial" { try check(state.frames == [48], "partial: received audio is not discarded or replayed") }
            if scenario == "cancel" { try check(error is CancellationError, "manual cancellation wins over timeout recovery") }
            for owner in owners { await owner.stop() }
            for index in 1...owners.count { try check(state.events.filter { $0 == "stop\(index)" }.count == 1, "\(scenario): teardown once \(index)") }
        }
        print(try LibraryDatabase.encode(["count":passed.count,"passed":passed,"hardwareCapture":false]))
    }
}
