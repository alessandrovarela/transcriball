import Foundation

enum CaptureDevicesValidation {
    final class Backend: CaptureDeviceBackend {
        var events: [String] = [] // Inspect after awaiting serial operations.
        var failPreparation = false
        var failActivation = false
        var delay = 0.0
        func prepare(tracks: [Track], cancellation: CaptureCancellation) throws {
            precondition(!Thread.isMainThread)
            events.append("prepare")
            Thread.sleep(forTimeInterval: delay) // Simulates an uninterruptible HAL call.
            events.append("returned")
            if failPreparation { throw ProbeError.message("injected preparation failure") }
        }
        func activate() throws {
            precondition(!Thread.isMainThread)
            events.append("activate")
            if failActivation { throw ProbeError.message("injected activation failure") }
        }
        func recoverSystem() throws -> SystemTapOutcome {
            precondition(!Thread.isMainThread)
            events.append("system-only")
            return .switched
        }
        func stop() { precondition(!Thread.isMainThread); events.append("stop") }
    }

    @MainActor static func run() async throws {
        var passed: [String] = []
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw ProbeError.message("Capture lifecycle: \(name)") }
            passed.append(name)
        }
        let delayed = Backend(); delayed.delay = 0.3
        let first = CaptureDevices(backend: delayed)
        let task = Task { try await first.prepare([]) }
        try await Task.sleep(nanoseconds: 40_000_000)
        let cancelAt = ProcessInfo.processInfo.systemUptime
        first.cancel()
        try check(ProcessInfo.processInfo.systemUptime - cancelAt < 0.1, "main actor cancels without waiting for HAL")
        do { try await task.value; throw ProbeError.message("cancelled preparation accepted") }
        catch is CancellationError { passed.append("late preparation rejected") }
        await first.stop(); await first.stop()
        try check(delayed.events == ["prepare", "returned", "stop"], "serialized teardown once, no late activation")

        let timeoutBackend = Backend(); timeoutBackend.delay = 0.2
        let timeout = CaptureDevices(backend: timeoutBackend)
        let expired = CaptureCancellation()
        timeout.armDeadline(seconds: 0.03) { expired.cancel() }
        do { try await timeout.prepare([]); throw ProbeError.message("timeout accepted") }
        catch is CancellationError { passed.append("deadline rejects late HAL return") }
        await timeout.stop()
        try check(expired.isCancelled && timeoutBackend.events == ["prepare", "returned", "stop"], "timeout signals and rolls back")

        let successful = Backend(); let normal = CaptureDevices(backend: successful)
        normal.armDeadline(seconds: 0.15) { preconditionFailure("completed attempt timed out") }
        try await normal.prepare([])
        try check(successful.events == ["prepare", "returned"], "prepare does not activate before Meet reconciliation")
        try await normal.activate(); try normal.completeStartup()
        try await Task.sleep(nanoseconds: 220_000_000)
        try check(!normal.cancellation.isCancelled, "successful startup disarms deadline")
        await normal.stop()
        try check(successful.events == ["prepare", "returned", "activate", "stop"], "normal lifecycle remains ordered")

        let ended = Backend(); let revoked = CaptureDevices(backend: ended)
        try await revoked.prepare([]); revoked.cancel()
        do { try await revoked.activate(); throw ProbeError.message("revoked activation accepted") }
        catch is CancellationError { passed.append("cancellation between prepare and activate prevents start") }
        await revoked.stop()
        try check(!ended.events.contains("activate"), "no device start after revoked permission")

        for duringActivation in [false, true] {
            let backend = Backend()
            backend.failPreparation = !duringActivation; backend.failActivation = duringActivation
            let owner = CaptureDevices(backend: backend)
            do {
                try await owner.prepare([]); try await owner.activate()
                preconditionFailure("injected failure not propagated")
            } catch is ProbeError { passed.append(duringActivation ? "activation failure propagated" : "partial setup failure propagated") }
            await owner.stop(); await owner.stop()
            try check(backend.events.filter { $0 == "stop" }.count == 1, "failure teardown idempotent: \(duringActivation)")
        }
        let repairBackend = Backend()
        let active = CaptureDevices(backend: repairBackend)
        try await active.prepare([]); try await active.activate(); try active.completeStartup()
        try check(try await active.recoverSystem() == .switched, "system-only repair reached backend")
        active.cancel()
        do { _ = try await active.recoverSystem(); throw ProbeError.message("repair after stop allowed") }
        catch is CancellationError { passed.append("queued repair rejected after cancellation") }
        await active.stop()
        try check(repairBackend.events == ["prepare", "returned", "activate", "system-only", "stop"], "repair never shuts down microphone or restarts the session")
        passed += try SystemAudioRecoveryValidation.run()
        print(String(decoding: try JSONSerialization.data(withJSONObject: ["passed": passed, "count": passed.count, "hardwareCapture": false], options: [.prettyPrinted]), as: UTF8.self))
    }
}
