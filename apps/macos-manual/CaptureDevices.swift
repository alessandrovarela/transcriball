import Foundation
import AVFoundation

// A HAL call cannot be forcibly interrupted safely. Cancellation revokes the
// attempt immediately; its serial owner tears down after the call returns.
// Keep that owner (and its tracks) alive until teardown has drained callbacks.
final class CaptureCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var stage = "created"
    private var stages: [[String: String]] = []
    func mark(_ value: String) {
        lock.lock(); defer { lock.unlock() }; stage = value
        stages.append(["stage": value, "at": ISO8601DateFormatter().string(from: Date())])
    }
    var trace: [[String: String]] { lock.lock(); defer { lock.unlock() }; return stages }
    var currentStage: String { lock.lock(); defer { lock.unlock() }; return stage }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func check() throws { if isCancelled { throw CancellationError() } }
}

protocol CaptureDeviceBackend: AnyObject {
    func prepare(tracks: [Track], cancellation: CaptureCancellation) throws
    func activate() throws
    func recoverSystem() throws -> SystemTapOutcome
    func stop()
}
extension CaptureDeviceBackend {
    func recoverSystem() throws -> SystemTapOutcome { .failed }
}

final class LocalCaptureBackend: CaptureDeviceBackend {
    private var system: SystemCapture?
#if SYSTEM_AUDIO_HARDWARE_TEST
    func interruptTestTap() { system?.stop() }
    var initialTapForTest: SystemCapture? { system }
    var testExcludedProcesses: [AudioObjectID] = []
#endif
    private var systemTrack: Track?
    private var microphone: AVAudioEngine?
    private var microphoneTapInstalled = false
    private var cancellation: CaptureCancellation?

    func prepare(tracks: [Track], cancellation: CaptureCancellation) throws {
        self.cancellation = cancellation
        try cancellation.check()
        if let track = tracks.first(where: { $0.name == "system" }) {
            systemTrack = track
            let capture = SystemCapture(); system = capture
#if SYSTEM_AUDIO_HARDWARE_TEST
            capture.testExcludedProcesses = testExcludedProcesses
#endif
            try capture.prepare(track: track, cancellation: cancellation)
        }
        try cancellation.check()
        if let track = tracks.first(where: { $0.name == "microphone" }) {
            cancellation.mark("microphone-engine")
            let engine = AVAudioEngine(); microphone = engine
            cancellation.mark("microphone-input")
            let input = engine.inputNode, format = input.outputFormat(forBus: 0)
            try cancellation.check()
            guard format.sampleRate > 0, format.channelCount > 0 else { throw ProbeError.message("Microfone indisponível") }
            let ticks = Double(AVAudioTime.hostTime(forSeconds: 1)) / format.sampleRate
            cancellation.mark("microphone-tap")
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { audio, timestamp in
                guard !cancellation.isCancelled, let channels = audio.floatChannelData else { return }
                enqueue(track, channels[0], frames: audio.frameLength,
                        stride: audio.format.isInterleaved ? audio.format.channelCount : 1,
                        rate: audio.format.sampleRate, host: timestamp.isHostTimeValid ? timestamp.hostTime : 0,
                        ticksPerFrame: ticks)
            }
            microphoneTapInstalled = true
        }
    }
    func activate() throws {
        try cancellation?.check()
        try system?.activate()
        try cancellation?.check()
        cancellation?.mark("microphone-start")
        try microphone?.start()
        try cancellation?.check()
    }
    func recoverSystem() throws -> SystemTapOutcome {
        guard let current = system, let track = systemTrack, let cancellation else { return .failed }
        let router = current.router
        let candidate = SystemCapture(router: router, streamID: current.streamID + 1)
        defer { if system !== candidate { candidate.stop() } }
        try candidate.prepare(track: track, cancellation: cancellation)
        guard current.rate == candidate.rate else { return .formatChanged }
        try cancellation.check()
        router.queue.sync { router.begin(candidate.streamID) }
        defer { router.queue.sync { router.end() } }
        try candidate.activate()
        // Only the lifecycle queue waits. The existing tap and microphone keep
        // delivering PCM. A pause or stop invalidates both callbacks immediately.
        for _ in 0..<80 {
            try cancellation.check()
            if let outcome = router.queue.sync(execute: { router.choose() }) {
                if outcome == .switched { system = candidate; current.stop() }
                return outcome
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return .silent
    }
    func stop() {
        system?.stop(); system = nil
        systemTrack = nil
        if let microphone {
            microphone.stop()
            if microphoneTapInstalled { microphone.inputNode.removeTap(onBus: 0) }
        }
        microphoneTapInstalled = false; microphone = nil
    }
}

final class CaptureDevices: @unchecked Sendable {
    private let queue = DispatchQueue(label: "transcriball.capture.lifecycle", qos: .userInitiated)
    let cancellation = CaptureCancellation()
    private let backend: CaptureDeviceBackend
    private var stopped = false // Access only on queue.
    private let deadlineLock = NSLock()
    private var deadline: DispatchWorkItem?
    private var timedOut = false
    var didTimeOut: Bool { deadlineLock.lock(); defer { deadlineLock.unlock() }; return timedOut }

    init(backend: CaptureDeviceBackend = LocalCaptureBackend()) { self.backend = backend }
    func armDeadline(seconds: Double = 20, expired: @escaping () -> Void) {
        let item = DispatchWorkItem { [self] in
            deadlineLock.lock()
            guard deadline != nil else { deadlineLock.unlock(); return }
            deadline = nil; timedOut = true
            cancellation.mark("timeout-at-" + cancellation.currentStage)
            cancellation.cancel()
            deadlineLock.unlock()
            expired()
        }
        deadlineLock.lock(); deadline = item; deadlineLock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: item)
    }
    func disarmDeadline() {
        deadlineLock.lock(); deadline?.cancel(); deadline = nil; deadlineLock.unlock()
    }
    func cancel() { cancellation.cancel(); disarmDeadline() }
    private func perform(_ operation: @escaping () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try self.cancellation.check(); try operation(); try self.cancellation.check(); result.resume() }
                catch { result.resume(throwing: error) }
            }
        }
    }
    func prepare(_ tracks: [Track]) async throws {
        cancellation.mark("prepare")
        try await perform { try self.backend.prepare(tracks: tracks, cancellation: self.cancellation) }
    }
    func activate() async throws {
        cancellation.mark("activate")
        try await perform { try self.backend.activate() }
    }
#if SYSTEM_AUDIO_HARDWARE_TEST
    func interruptTestTap() async throws {
        try await perform { (self.backend as? LocalCaptureBackend)?.interruptTestTap() }
    }
#endif
    func recoverSystem() async throws -> SystemTapOutcome {
        try await withCheckedThrowingContinuation { result in
            queue.async {
                do {
                    try self.cancellation.check()
                    let outcome = try self.backend.recoverSystem()
                    try self.cancellation.check()
                    result.resume(returning: outcome)
                } catch { result.resume(throwing: error) }
            }
        }
    }
    func completeStartup() throws {
        disarmDeadline()
        try cancellation.check()
        cancellation.mark("ready")
    }
    func stop() async {
        cancel()
        await withCheckedContinuation { result in
            queue.async {
                if !self.stopped {
                    self.cancellation.mark("teardown")
                    self.backend.stop(); self.stopped = true
                    self.cancellation.mark("stopped")
                }
                result.resume()
            }
        }
    }
}
