import Foundation
import CoreAudio
import Darwin

struct NativeAudioProcess {
    var pid: Int32
    var bundle: String
    var input: Bool
    var output: Bool
}

struct NativeProviderSignal: Codable, Equatable {
    var provider: String
    var input: Bool
    var output: Bool
}

struct NativeAudioSample {
    var processes: [NativeAudioProcess] = []
    var complete = true
    var errors: [Int32] = []
    var unidentifiedInputs = 0
}

enum NativeAudioSampler {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> (UInt32, OSStatus) {
        var property = address(selector), size = UInt32(MemoryLayout<UInt32>.size), value: UInt32 = 0
        let status = AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value)
        return (value, status)
    }
    static func sample() -> NativeAudioSample {
        var result = NativeAudioSample(), property = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size)
        guard status == noErr, size <= 4096 * MemoryLayout<AudioObjectID>.size,
              size % UInt32(MemoryLayout<AudioObjectID>.size) == 0 else {
            result.complete = false; result.errors = [status]; return result
        }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        if size == 0 { return result }
        status = objects.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { result.complete = false; result.errors = [status]; return result }
        for object in objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size) {
            let (pid, pidStatus) = number(object, kAudioProcessPropertyPID)
            if pidStatus == noErr && Int32(bitPattern: pid) == getpid() { continue }
            var bundleProperty = address(kAudioProcessPropertyBundleID)
            var bundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let bundleStatus = AudioObjectGetPropertyData(object, &bundleProperty, 0, nil, &bundleSize, &bundle)
            let identifier = bundle?.takeRetainedValue() as String? ?? ""
            let (input, inputStatus) = number(object, kAudioProcessPropertyIsRunningInput)
            let (output, outputStatus) = number(object, kAudioProcessPropertyIsRunningOutput)
            let failures = [pidStatus, bundleStatus, inputStatus, outputStatus].filter { $0 != noErr }
            if !failures.isEmpty {
                result.complete = false; result.errors.append(contentsOf: failures.prefix(4)); continue
            }
            if identifier.isEmpty && input != 0 { result.unidentifiedInputs += 1; result.complete = false }
            result.processes.append(NativeAudioProcess(pid: Int32(bitPattern: pid), bundle: identifier, input: input != 0, output: output != 0))
        }
        result.errors = Array(Set(result.errors)).sorted().prefix(16).map { $0 }
        return result
    }
}

// This policy produces observations, not start/stop commands. It receives no
// session state, recorder, microphone or inference object.
struct NativeMeetingHypothesis {
    var activeSince: Double?
    var inactiveSince: Double?
    var lastTime: Double?
    var state = "unknown"

    static func provider(_ bundle: String, pid: Int32, ownPID: Int32) -> String? {
        guard pid != ownPID, !bundle.hasPrefix("app.transcriball."), !bundle.hasPrefix("app.transcritor.") else { return nil }
        for (prefix, label) in [("com.google.Chrome", "chrome"), ("com.microsoft.edgemac", "edge"),
                                ("org.mozilla.firefox", "firefox"), ("com.apple.Safari", "safari"),
                                ("us.zoom.xos", "zoom"), ("com.microsoft.teams", "teams"), ("com.microsoft.teams2", "teams")] {
            if bundle == prefix || bundle.hasPrefix(prefix + ".") { return label }
        }
        return nil
    }
    static func signals(_ sample: NativeAudioSample, ownPID: Int32) -> [NativeProviderSignal] {
        var signals: [String: NativeProviderSignal] = [:]
        for process in sample.processes {
            guard let provider = provider(process.bundle, pid: process.pid, ownPID: ownPID) else { continue }
            var item = signals[provider] ?? NativeProviderSignal(provider: provider, input: false, output: false)
            item.input = item.input || process.input; item.output = item.output || process.output
            signals[provider] = item
        }
        return signals.values.sorted { $0.provider < $1.provider }
    }
    mutating func update(_ signals: [NativeProviderSignal], complete: Bool, now: Double) -> String {
        // Sleep, missed samples and errors cannot supply evidence of continuity.
        if let lastTime, now < lastTime || now - lastTime > 6 { activeSince = nil; inactiveSince = nil; state = "unknown" }
        lastTime = now
        guard complete else { activeSince = nil; inactiveSince = nil; state = "unknown"; return state }
        if signals.contains(where: \.input) {
            inactiveSince = nil
            if activeSince == nil { activeSince = now }
            state = now - activeSince! >= 4 ? "possible-call" : "candidate"
        } else {
            activeSince = nil
            if inactiveSince == nil { inactiveSince = now }
            state = now - inactiveSince! >= 8 ? "no-input-evidence" : "uncertain"
        }
        return state
    }
}

struct NativeObservationContext {
    var sessionID: String?
    var sessionState = "idle"
    var silencePrompt = false
    var observedAt = 0.0
    var automaticSession = false
    var nativeStartStatus = "disabled"
    var startReason: String?
    var fallbackStatus: String?

    func isFresh(at now: Double) -> Bool { abs(now - observedAt) <= 5 }

    func canStop(at now: Double) -> Bool {
        isFresh(at: now) && automaticSession && sessionID != nil &&
            (sessionState == "recording" || sessionState == "paused")
    }
}

struct NativeObservationRecord: Codable {
    var schema = 2
    var trigger: String?
    var mode = "native-start-stop-enabled"
    var timestamp: Double
    var uptime: Double
    var hypothesis: String
    var signals: [NativeProviderSignal]
    var complete: Bool
    var errors: [Int32]
    var unidentifiedInputs: Int
    var sessionID: String?
    var sessionState: String
    var silencePrompt: Bool
    var sampleMilliseconds: Double
    var visual: NativeMeetVisualSample?
    var nativeMeetState: String?
    var visualMeetState: String?
    var continuity: NativeMeetContinuityResult?
    var nativeStartStatus: String?
    var startReason: String?
    var fallbackStatus: String?
    var nativeStopStatus: String?
    var nativeStopTrackedTabs: Int?
    var nativeConfirmedDepartures: Int?
    var nativeHiddenAppliedTabs: Int?
}

enum NativeObservationLog {
    static let limit = 2 * 1024 * 1024
    static func append(_ data: Data, root: URL, limit: Int = limit) throws {
        let directory = FileManager.default
        try directory.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let info = try root.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard info.isSymbolicLink != true, info.isDirectory == true else {
            throw ProbeError.message("Unsafe diagnostics directory")
        }
        try directory.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let fm = FileManager.default, current = root.appendingPathComponent("native-observer.jsonl")
        let previous = root.appendingPathComponent("native-observer.previous.jsonl")
        for url in [current, previous] where fm.fileExists(atPath: url.path) {
            guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw ProbeError.message("Unsafe observation log path")
            }
        }
        guard data.count + 1 <= limit else { throw ProbeError.message("Observation too large") }
        let size = (try? current.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size + data.count + 1 > limit {
            if fm.fileExists(atPath: previous.path) { try fm.removeItem(at: previous) }
            try fm.moveItem(at: current, to: previous)
        }
        if !fm.fileExists(atPath: current.path) { fm.createFile(atPath: current.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        let handle = try FileHandle(forWritingTo: current); defer { try? handle.close() }
        try handle.seekToEnd(); try handle.write(contentsOf: data + Data([10]))
    }
}

// AX references are confined to this queue. Only value snapshots cross to
// the main actor. Reading both views within one request prevents a stale
// second timer from supplying the confirmation.
private final class MeetReader: @unchecked Sendable {
    private let queue = DispatchQueue(label: "transcriball.meet-reader", qos: .utility)
    private let visible = NativeMeetAccessibility()
    private let retained = NativeHiddenMeetProbe()

    init(identity: ((String) -> String?)?) {
        visible.roomIdentity = identity
        visible.previouslyAssociated = { [weak retained] in retained?.matches($0) == true }
        visible.observedDocument = { [weak retained] ref in retained?.observe(ref) }
    }

    func read(_ completion: @escaping @MainActor @Sendable (MeetReading) -> Void) {
        queue.async { [self] in
            autoreleasepool {
                let start = ProcessInfo.processInfo.systemUptime
                let wall = Date().timeIntervalSince1970
                let visual = visible.sample()
                let snapshot = retained.snapshot(for: visual)
                let value = MeetReading(visual: visual, snapshot: snapshot, time: start, wall: wall)
                DispatchQueue.main.async { completion(value) }
            }
        }
    }
}

struct MeetReading {
    let visual: NativeMeetVisualSample
    let snapshot: HiddenMeetSnapshot?
    let time: Double
    let wall: Double
}

// Updates are requests, never a periodic source. A read in flight may have
// started before an audio permission was granted. Explicit validation waits
// for a new one. Coalesce work while Chrome is busy.
@MainActor
final class NativeMeetingObserver {
    nonisolated static var root: URL { SessionStore.libraryRoot.appendingPathComponent("diagnostics") }
    private let logQueue = DispatchQueue(label: "transcriball.meet-log", qos: .utility)
    private let events = NativeMeetEvents()
    private let burst = MeetOneShot(), confirmation = MeetOneShot(), warmup = MeetOneShot(), retry = MeetOneShot()
    private var reader: MeetReader?
    private var sleeping = false
    private var generation = 0
    private var busy = false
    private var queued: String?
    private var waiters: [CheckedContinuation<Bool, Never>] = []
    private var stopPolicy = NativeMeetStopPolicy()
    private var hiddenIntegration = NativeHiddenMeetIntegration()
    private var startIntegration = NativeHiddenMeetIntegration()
    private var clock = NativeMeetClock()
    private let root: URL
    private let roomIdentity: ((String) -> String?)?
    private let status: (String) -> Void
    private let context: () -> NativeObservationContext
    private let participation: (NativeMeetVisualSample, Double, Double) -> Double?
    private let invalidateStart: () -> Void
    private let requestStop: (String, Double) -> Void

    init(root: URL, roomIdentity: ((String) -> String?)?,
         context: @escaping () -> NativeObservationContext,
         participation: @escaping (NativeMeetVisualSample, Double, Double) -> Double?,
         invalidateStart: @escaping () -> Void,
         requestStop: @escaping (String, Double) -> Void, status: @escaping (String) -> Void) {
        self.root = root; self.roomIdentity = roomIdentity; self.context = context
        self.status = status; self.requestStop = requestStop
        self.participation = participation; self.invalidateStart = invalidateStart
    }

    func setEnabled(_ enabled: Bool) {
        events.stop()
        invalidate()
        sleeping = false
        stopPolicy = NativeMeetStopPolicy()
        reader = nil
        guard enabled else { status("Observação nativa desativada"); return }
        reader = MeetReader(identity: roomIdentity)
        events.start { [weak self] event in self?.signal(event) }
        request("enable")
    }

    private func invalidate() {
        generation += 1
        burst.cancel(); confirmation.cancel(); warmup.cancel(); retry.cancel()
        queued = nil
        for item in waiters { item.resume(returning: false) }
        waiters.removeAll()
        clock = NativeMeetClock()
        invalidateStart()
        stopPolicy.invalidateEvidence()
        startIntegration = NativeHiddenMeetIntegration()
        hiddenIntegration = NativeHiddenMeetIntegration()
    }

    private func signal(_ event: NativeMeetEvents.Event) {
        switch event {
        case .sleep:
            sleeping = true
            invalidate()
        case .wake, .permission:
            if case .wake = event { sleeping = false }
            invalidate()
            request("lifecycle")
        case .chrome, .workspace:
            guard !sleeping else { return }
            burst.schedule(at: ProcessInfo.processInfo.systemUptime + 0.35) { [weak self] in self?.request("event") }
        }
    }

    func sessionChanged() { request("session") }

    func recheck() async -> Bool {
        guard reader != nil, !sleeping else { return false }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
            request("authorization")
        }
    }

    private func request(_ reason: String) {
        guard let reader, !sleeping else { return }
        guard !busy else { queued = reason; return }
        busy = true
        let callbacks = waiters
        waiters.removeAll()
        let epoch = generation
        let original = context()
        reader.read { [weak self] reading in
            var valid = false
            defer { for callback in callbacks { callback.resume(returning: valid) } }
            guard let self else { return }
            if epoch == self.generation {
                valid = self.apply(reading, reason: reason, original: original)
            }
            self.busy = false
            if let next = self.queued {
                self.queued = nil
                self.request(next)
            }
        }
    }

    private func apply(_ reading: MeetReading, reason: String, original: NativeObservationContext) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime, wall = Date().timeIntervalSince1970
        let start = reading.time, date = reading.wall
        if clock.discontinuity(now: start, wall: date) {
            invalidate()
            request("lifecycle")
            return false
        }
        let current = context()
        guard now >= start, now - start <= 3, abs(wall - date) <= 3,
              original.sessionID == current.sessionID, original.sessionState == current.sessionState else {
            if reason != "retry" { request("retry") }
            return false
        }
        events.reconcile()
        var visual = reading.visual
        if events.failed || reading.snapshot?.trusted == false { visual.complete = false }
        if visual.requestedChromeAccessibility {
            warmup.schedule(at: now + 3.1) { [weak self] in self?.request("warmup") }
        }
        let startSample = startIntegration.merge(visual, snapshot: reading.snapshot, sessionID: "start",
            eligible: true, now: now, wall: wall, observationStart: start)
        let stopSample = hiddenIntegration.merge(visual, snapshot: reading.snapshot, sessionID: current.sessionID,
            eligible: current.canStop(at: wall), now: now, wall: wall, observationStart: start)
        let entryDeadline = participation(startSample, start, date)
        let shouldStop = stopPolicy.update(stopSample, sessionID: current.sessionID,
            eligible: current.canStop(at: wall), now: start, wall: date)
        events.followingMeet = visual.webAreas > 0 || startSample.tabs.contains { $0.documentGeneration != nil }
            || current.automaticSession
        confirmation.cancel()
        if let due = [entryDeadline, stopPolicy.nextCheck(after: start)].compactMap({ $0 }).min() {
            confirmation.schedule(at: due + 0.05) { [weak self] in self?.request("confirmation") }
        }
        // One bounded recovery for an incomplete tree or a transition. A retry
        // cannot enqueue itself. A stable lobby, idle browser or call stays quiet.
        let ambiguous = !visual.complete || startSample.tabs.contains {
            $0.state == "unknown" || $0.transientReadGap || ($0.state == "joined" && $0.documentGeneration == nil)
        } || stopSample.tabs.contains { $0.transientReadGap }
        if !ambiguous { retry.cancel() }
        else if visual.trusted && !visual.requestedChromeAccessibility && reason != "retry" {
            retry.schedule(at: now + 0.9) { [weak self] in self?.request("retry") }
        }

        let state = context()
        var record = NativeObservationRecord(timestamp: date, uptime: start, hypothesis: "events", signals: [],
            complete: visual.complete, errors: visual.errors, unidentifiedInputs: 0,
            sessionID: state.sessionID, sessionState: state.sessionState, silencePrompt: state.silencePrompt,
            sampleMilliseconds: (now - start) * 1000, visual: visual,
            nativeMeetState: startSample.rawState, visualMeetState: visual.rawState)
        record.trigger = reason
        record.nativeStartStatus = state.nativeStartStatus
        record.startReason = state.startReason
        record.fallbackStatus = state.fallbackStatus
        record.nativeHiddenAppliedTabs = max(startIntegration.appliedCount, hiddenIntegration.appliedCount)
        record.nativeStopStatus = stopPolicy.status
        record.nativeStopTrackedTabs = stopPolicy.trackedCount
        record.nativeConfirmedDepartures = stopPolicy.confirmedDepartureCount
        let result = record
        logQueue.async { [weak self, root] in
            do { try NativeObservationLog.append(JSONEncoder().encode(result), root: root) }
            catch { DispatchQueue.main.async { [weak self] in self?.status("Falha no diagnóstico nativo · gravação não afetada") } }
        }
        if !visual.trusted { status("Detecção nativa: falta autorizar Acessibilidade") }
        else if events.failed { status("Leitura do Chrome incompleta. Tentando novamente…") }
        else { status(shouldStop ? "Detecção nativa: parada solicitada após saída confirmada" : "Parada nativa habilitada · saída incerta mantém a gravação") }
        if shouldStop, let id = current.sessionID { requestStop(id, start) }
        return visual.trusted && visual.complete
    }
}
