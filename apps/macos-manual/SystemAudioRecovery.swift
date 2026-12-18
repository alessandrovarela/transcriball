import Foundation

enum SystemTapOutcome: String { case switched, originalRecovered, silent, formatChanged, failed }

// Both HAL callbacks share this serial queue. Only the selected stream can
// enqueue into the single-producer ring. Never mix the two streams.
final class SystemTapRouter {
    let queue = DispatchQueue(label: "transcriball.capture.system")
    private var active = 0
    private var candidate: Int?
    private var originalSignal = false
    private var candidateBlocks = 0
    private var originalDelivered = false
    private var candidateDuration = 0.0
    private var previousHost: UInt64 = 0
    private var switching = false

    func begin(_ stream: Int) {
        candidate = stream; originalSignal = false; candidateBlocks = 0
        originalDelivered = false; candidateDuration = 0
    }
    func end() { candidate = nil }
    func choose() -> SystemTapOutcome? {
        guard let candidate else { return nil }
        if originalSignal { return .originalRecovered }
        // With no callbacks at all, a working stream of quiet PCM is a
        // recovery. Never replace a live, silent source with another silent one.
        guard candidateBlocks >= 2 || (!originalDelivered && candidateDuration >= 0.25) else { return nil }
        active = candidate; switching = true
        return .switched
    }
    func receive(_ id: Int, track: Track, _ samples: UnsafePointer<Float>, frames: UInt32,
                 stride: UInt32, rate: Double, host: UInt64, ticksPerFrame: Double) {
        guard frames > 0, stride > 0, id == active || id == candidate else { return }
        if candidate != nil {
            var audible = false
            for i in 0..<Int(frames) where abs(samples[i * Int(stride)]) > 0.00001 {
                audible = true; break
            }
            if id == active {
                originalDelivered = true
                originalSignal = originalSignal || audible
            } else {
                candidateDuration += Double(frames) / rate
                candidateBlocks = audible ? candidateBlocks + 1 : 0
            }
        }
        guard id == active else { return }
        if switching {
            if previousHost > 0 && host > 0 && host <= previousHost { return }
            switching = false
        }
        previousHost = host
        enqueue(track, samples, frames: frames, stride: stride, rate: rate, host: host, ticksPerFrame: ticksPerFrame)
    }
}

// A Chrome output stream can carry digital silence indefinitely. Try a
// parallel tap quietly. Only missing PCM callbacks justify a capture alert.
struct SystemAudioWatch {
    enum Action { case none, checkOutput, recover }
    private var zeroSince: Double?
    private var stalledSince: Double?
    private var lastSample: Double?
    private var lastProbe = -Double.infinity
    private var outputSince: Double?
    private var lastOutput: Double?
    private var nextQuietProbe = -Double.infinity
    private var nextStallProbe = -Double.infinity
    private(set) var warning = false

    mutating func observe(_ level: AudioLevel, now: Double, repairInProgress: Bool = false) -> Action {
        if let lastSample, now < lastSample || now - lastSample > 1.5 {
            zeroSince = nil; outputSince = nil; stalledSince = nil
        }
        lastSample = now
        if level.stalled {
            zeroSince = nil; outputSince = nil
            if stalledSince == nil { stalledSince = now }
            let elapsed = now - stalledSince!
            // Let the replacement deliver buffers before notifying the user.
            if elapsed >= 5 { warning = true }
            // A stall can begin during a quiet probe. Do not consume the
            // retry interval until we can actually start the repair.
            guard !repairInProgress, elapsed >= 1, now >= nextStallProbe else { return .none }
            nextStallProbe = now + 15
            return .recover
        }
        guard level.receiving && level.hasSamples else {
            if !level.receiving { zeroSince = nil; outputSince = nil }
            return .none
        }
        stalledSince = nil
        warning = false
        if level.peak > 0 {
            zeroSince = nil; outputSince = nil
            return .none
        }
        if zeroSince == nil { zeroSince = now }
        guard !repairInProgress, now >= nextQuietProbe, now - zeroSince! >= 10, now - lastProbe >= 2 else { return .none }
        lastProbe = now
        return .checkOutput
    }

    mutating func confirmOutput(_ active: Bool, now: Double) -> Bool {
        guard active, let zeroSince, now - zeroSince >= 10,
              now >= lastProbe, now - lastProbe <= 1.5, now >= nextQuietProbe else {
            outputSince = nil; return false
        }
        if outputSince == nil || now - (lastOutput ?? now) > 4 { outputSince = now }
        lastOutput = now
        guard now - outputSince! >= 3.5 else { return false }
        // A quiet probe does not spend the budget of an actual interruption.
        // Repeat sparingly so later speech can still reveal a stuck zero feed.
        nextQuietProbe = now + 60
        outputSince = nil
        return true
    }
}

// Bound to one device owner. A cancelled capture cannot receive a late probe
// from the previous session, including after pause/resume.
@MainActor
final class SystemAudioMonitor {
    private let owner: CaptureDevices
    private let outputActive: @Sendable () -> Bool
    private let event: (String) -> Void
    private var watch = SystemAudioWatch()
    private var checkingOutput = false
    private(set) var recovering = false
    var warning: Bool { watch.warning }

    init(owner: CaptureDevices, outputActive: @escaping @Sendable () -> Bool,
         event: @escaping (String) -> Void) {
        self.owner = owner; self.outputActive = outputActive; self.event = event
    }

    func receive(_ level: AudioLevel, now: Double) {
        guard !owner.cancellation.isCancelled else { return }
        let before = watch.warning
        let action = watch.observe(level, now: now, repairInProgress: recovering)
        if before != watch.warning { event(watch.warning ? "warning" : "buffers-restored") }
        guard !recovering else { return }
        switch action {
        case .none: break
        case .recover: startRepair("missing-buffers")
        case .checkOutput:
            guard !checkingOutput else { return }
            checkingOutput = true
            Task { [weak self, outputActive] in
                let active = await Task.detached(priority: .utility) { outputActive() }.value
                guard let self, !self.owner.cancellation.isCancelled else { return }
                self.checkingOutput = false
                if !self.recovering && self.watch.confirmOutput(active, now: ProcessInfo.processInfo.systemUptime) {
                    self.startRepair("probing")
                }
            }
        }
    }

    private func startRepair(_ reason: String) {
        recovering = true
        event(reason)
        Task { [weak self, owner] in
            let outcome = (try? await owner.recoverSystem()) ?? .failed
            guard let self, !owner.cancellation.isCancelled else { return }
            self.recovering = false
            self.event(outcome.rawValue)
        }
    }
}
