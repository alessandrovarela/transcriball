import Foundation

final class ManualSession: @unchecked Sendable {
    struct Work {
        let chunk: ManualChunk
        let final: Bool
        let path: URL
        let request: [String: Any]
    }
    let directory: URL
    let tracks: [Track]
    private let consumer = DispatchQueue(label: "transcriball.manual.consumer", qos: .userInitiated)
    private let condition = NSCondition()
    private let worker = ManualWorker()
    private var timer: DispatchSourceTimer?
    private var captureReady = false
    private var workerStarted = false
    private var waiting: [Work] = []
    private var inFlight: Work?
    private var closed = false
    private var workerFailed = false
    private var workerDone = false
    private var paused = false
    private var chunks: [ManualChunk] = []
    private var cursor: [String: UInt64] = [:]
    private var nextPreview: [String: Double] = [:]
    private var results: [String: [String: Any]] = [:]
    private var state: [String: Any]
    private var engineError: String?
    private var captureError: String?
    private var lastCheckpoint = 0.0
    private var stoppedReports: [[String: Any]]?
    private var fatalNotified = false
    private let onChange: ([String: Any], String) -> Void
    private let onFatal: (String) -> Void
    private let onLevels: ([String: AudioLevel]) -> Void
    private var lastLevels = 0.0

    init(directory: URL, title: String, tracks: [Track], onChange: @escaping ([String: Any], String) -> Void,
         onFatal: @escaping (String) -> Void = { _ in }, persistInitial: Bool = true,
         onLevels: @escaping ([String: AudioLevel]) -> Void = { _ in }, exportFolder: String? = nil,
         audioRetention: AudioRetentionPolicy? = nil, origin: String = "manual", startTrigger: String? = nil,
         createdAt: Date = Date(), recordingTimeZone: TimeZone = .autoupdatingCurrent, titleKind: String = "custom") throws {
        self.directory = directory; self.tracks = tracks; self.onChange = onChange; self.onFatal = onFatal
        self.onLevels = onLevels
        self.state = ["schemaVersion": 1, "title": title, "titleKind": titleKind,
                      "createdAt": ISO8601DateFormatter().string(from: createdAt), "recordingTimeZone": recordingTimeZone.identifier,
                      "state": "recording", "origin": origin, "engine": "parakeet", "decoder": "gain-finalize-safe300",
                      "chunkSeconds": 60,
                      "timeline": "per-source recorded audio; pauses excluded", "pauseEvents": []]
        if let startTrigger { self.state["startTrigger"] = startTrigger }
        if let exportFolder { self.state["autoExportFolder"] = exportFolder }
        if let audioRetention { self.state["audioRetention"] = audioRetention.rawValue }
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("segments"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent(".previews"), withIntermediateDirectories: true)
        if persistInitial { try persist() }
    }

    static func retry(directory: URL, onChange: @escaping ([String: Any], String) -> Void) throws -> ManualSession {
        let saved = try SessionStore.snapshot(directory)
        let original = saved.state
        if SessionStore.managed(directory), let db = SessionStore.database,
           !(try db.rows("SELECT status FROM cleanup WHERE session_id=? AND kind='audio'", [directory.lastPathComponent])).isEmpty {
            throw ProbeError.message("Áudio excluído conforme a retenção. A transcrição permanece disponível.")
        }
        let restored = try (original["chunks"] as? [[String: Any]] ?? []).map { try ManualChunk($0) }
        let transcript = saved.transcript
        let session = try ManualSession(directory: directory, title: original["title"] as? String ?? "Sessão", tracks: [], onChange: onChange, persistInitial: false)
        session.state = original; session.closed = true; session.state["state"] = "transcribing"
        session.captureError = original["captureIssue"] as? String
        session.chunks = restored
        for r in transcript["results"] as? [[String: Any]] ?? [] where r["final"] as? Bool == true {
            if let id = r["id"] as? String { session.results[id] = r }
        }
        for source in ["system", "microphone"] {
            let archive = directory.appendingPathComponent(source + ".wav")
            guard FileManager.default.fileExists(atPath: archive.path) else { continue }
            let (frames, rate) = try AudioArchive.repair(archive)
            var end: UInt64 = 0, index = 0
            for chunk in restored.filter({ $0.source == source }).sorted(by: { $0.index < $1.index }) {
                guard chunk.index == index, chunk.start == end, chunk.end <= frames, chunk.rate == rate else {
                    throw ProbeError.message("Sequência de áudio salva inconsistente")
                }
                end = chunk.end; index += 1
            }
            while end < frames {
                let next = min(frames, end + UInt64(rate*60))
                session.chunks.append(ManualChunk(source: source, index: index, start: end, end: next, rate: rate))
                end = next; index += 1
            }
        }
        for chunk in session.chunks where session.results[chunk.id] == nil {
            let file = directory.appendingPathComponent(chunk.filename)
            try AudioArchive.slice(directory.appendingPathComponent(chunk.source + ".wav"), chunk: chunk, destination: file)
            session.enqueue(chunk, final: true, file: file)
        }
        try session.persist(); session.start(realtime: false); return session
    }

    // Arm the sole consumer BEFORE any device can publish audio. Device startup
    // may block (permissions, hardware); the other source must still be drained.
    func prepareCapture() {
        consumer.sync {
            guard timer == nil, !closed else { return }
            let source = DispatchSource.makeTimerSource(queue: consumer)
            source.schedule(deadline: .now(), repeating: .milliseconds(50))
            source.setEventHandler { [weak self] in self?.pump() }; timer = source; source.resume()
        }
    }
    // Read on the sole consumer; callbacks publishing zero-valued samples count
    // as a healthy source. Speech/volume is not a startup requirement.
    var captureFrameCounts: [UInt64] {
        consumer.sync {
            // After device teardown there may still be PCM queued ahead of the
            // next timer tick. Recovery must see it before deciding to retry.
            tracks.forEach { $0.drain() }
            return tracks.map(\.frames)
        }
    }
    var captureHasIssue: Bool {
        consumer.sync { tracks.contains { $0.issue != nil || tx_probe_dropped($0.queue) > 0 } }
    }
    func start(realtime: Bool = true) {
        if realtime { prepareCapture() }
        let launch = consumer.sync { () -> Bool in
            captureReady = true
            guard !workerStarted else { return false }
            workerStarted = true; return true
        }
        guard launch else { return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var failure: String?
            do { try worker.run(directory: directory, next: { try self.next() }, receive: { try self.accept($0) }) }
            catch { failure = error.localizedDescription }
            consumer.sync {
                engineError = failure; workerDone = true
                condition.lock(); workerFailed = failure != nil
                for work in waiting where !work.final { try? FileManager.default.removeItem(at: work.path) }
                waiting = []; inFlight = nil; condition.broadcast(); condition.unlock()
                let previews = directory.appendingPathComponent(".previews")
                for file in (try? FileManager.default.contentsOfDirectory(at: previews, includingPropertiesForKeys: nil)) ?? [] {
                    try? FileManager.default.removeItem(at: file)
                }
                do { try persist() } catch { notifyFatal(error.localizedDescription) }
            }
        }
    }

    private func enqueue(_ chunk: ManualChunk, final: Bool, file: URL) {
        let work = Work(chunk: chunk, final: final, path: file,
                        request: ["protocol": 1, "type": "transcribe", "id": chunk.id + "-" + UUID().uuidString,
                                  "source": chunk.source, "audio": file.path])
        condition.lock(); defer { condition.unlock() }
        if final {
            let obsolete = waiting.filter { !$0.final && $0.chunk.id == chunk.id }
            waiting.removeAll { !$0.final && $0.chunk.id == chunk.id }
            for draft in obsolete { try? FileManager.default.removeItem(at: draft.path) }
        }
        if workerFailed { if !final { try? FileManager.default.removeItem(at: file) }; return }
        waiting.append(work); condition.broadcast()
    }
    private func next() throws -> [String: Any]? {
        condition.lock(); defer { condition.unlock() }
        while waiting.isEmpty && !closed && !workerFailed { condition.wait() }
        if workerFailed { throw ProbeError.message("Transcrição interrompida") }
        guard !waiting.isEmpty else { return nil }
        // Final files have priority over disposable previews.
        let index = waiting.firstIndex(where: { $0.final }) ?? 0
        inFlight = waiting.remove(at: index); return inFlight!.request
    }
    private func accept(_ result: [String: Any]) throws {
        condition.lock(); let work = inFlight; condition.unlock()
        guard let work, let seconds = result["audioSeconds"] as? Double,
              abs(seconds - Double(work.chunk.end-work.chunk.start)/work.chunk.rate) < 1/work.chunk.rate else {
            throw ProbeError.message("Motor respondeu com duração inconsistente")
        }
        try consumer.sync {
            var value = result; value["id"] = work.chunk.id; value["final"] = work.final
            let offset = Double(work.chunk.start)/work.chunk.rate
            value["startSeconds"] = offset; value["endSeconds"] = Double(work.chunk.end)/work.chunk.rate
            value["tokens"] = (result["tokens"] as? [[String: Any]] ?? []).map { token -> [String: Any] in
                var shifted = token
                shifted["start"] = (token["start"] as? Double ?? 0) + offset
                shifted["end"] = (token["end"] as? Double ?? 0) + offset
                return shifted
            }
            if work.final || results[work.chunk.id]?["final"] as? Bool != true { results[work.chunk.id] = value }
            if !work.final { try? FileManager.default.removeItem(at: work.path) }
            try persist()
        }
        condition.lock(); inFlight = nil; condition.broadcast(); condition.unlock()
    }
    private func closeChunk(_ track: Track, through end: UInt64) throws {
        let start = cursor[track.name] ?? 0
        guard end > start else { return }
        let chunk = ManualChunk(source: track.name, index: chunks.filter { $0.source == track.name }.count,
                                start: start, end: end, rate: track.sampleRate)
        let file = directory.appendingPathComponent(chunk.filename)
        try track.snapshot(from: start, through: end, to: file)
        chunks.append(chunk); cursor[track.name] = end
        // Persist the durable job before allowing the worker to consume it.
        try persist(); enqueue(chunk, final: true, file: file)
    }
    private func pump() {
        do {
            for track in tracks {
                track.drain()
                if let issue = track.issue { throw ProbeError.message(issue) }
                if tx_probe_dropped(track.queue) > 0 { throw ProbeError.message("Fila de áudio excedida; sessão interrompida para preservar o que foi gravado") }
                // During device preparation, archive arriving PCM but postpone
                // previews and UI updates until all requested devices are ready.
                guard captureReady || closed else { continue }
                guard track.sampleRate > 0 else { continue }
                let block = UInt64(track.sampleRate * 60)
                while track.frames - (cursor[track.name] ?? 0) >= block {
                    try closeChunk(track, through: (cursor[track.name] ?? 0) + block)
                }
                let seconds = Double(track.frames)/track.sampleRate
                if !paused && !closed && seconds >= (nextPreview[track.name] ?? 4) {
                    nextPreview[track.name] = (floor(seconds/4)+1)*4
                    condition.lock()
                    let busy = workerFailed || waiting.contains { $0.chunk.source == track.name } || inFlight?.chunk.source == track.name
                    condition.unlock()
                    let start = cursor[track.name] ?? 0
                    if !busy && track.frames > start {
                        let chunk = ManualChunk(source: track.name, index: chunks.filter { $0.source == track.name }.count,
                                                start: start, end: track.frames, rate: track.sampleRate)
                        let file = directory.appendingPathComponent(".previews/\(UUID().uuidString).wav")
                        try track.snapshot(from: start, through: track.frames, to: file); enqueue(chunk, final: false, file: file)
                    }
                }
            }
            guard captureReady || closed else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if !paused && !closed && now-lastLevels >= 0.1 {
                lastLevels = now
                onLevels(Dictionary(uniqueKeysWithValues: tracks.map { ($0.name, $0.meter.take(now: now)) }))
            }
            if now-lastCheckpoint >= 2 {
                if !paused && !closed {
                    try StorageBudget.require(StorageBudget.available(at: directory), minimum: StorageBudget.reserveBytes)
                }
                for track in tracks { try track.checkpoint() }
                lastCheckpoint = now; try persist()
            }
        } catch { notifyFatal(error.localizedDescription) }
    }
    private func notifyFatal(_ message: String) {
        captureError = message
        if !fatalNotified { fatalNotified = true; onFatal(message) }
    }
    private func persist() throws {
        let complete = closed && workerDone && engineError == nil && captureError == nil &&
            chunks.allSatisfy { results[$0.id]?["final"] as? Bool == true }
        state["state"] = closed ? (workerDone ? (complete ? "completed" : "needsTranscription") : "finishing") : (paused ? "paused" : "recording")
        state["chunks"] = chunks.map(\.json)
        state["captureIssue"] = captureError as Any? ?? NSNull()
        state["message"] = captureError ?? engineError ?? (closed ? (complete ? "Sessão salva" : "Finalizando transcrição…") : (paused ? "Pausada" : "Gravando"))
        let seconds = tracks.map { $0.sampleRate > 0 ? Double($0.frames)/$0.sampleRate : 0 }.max() ??
            (state["recordedSeconds"] as? Double ?? 0)
        state["recordedSeconds"] = seconds
        state["pendingChunks"] = chunks.filter { results[$0.id]?["final"] as? Bool != true }.count
        let values = Array(results.values).sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }
        let transcript: [String: Any] = ["schemaVersion": 1, "complete": complete, "engine": "parakeet",
            "timeline": "per-source recorded audio; pauses excluded", "sourcesAreSpeakers": false,
            "results": values, "quality": "Review the transcript for omissions at language switches and segment boundaries."]
        let text = SessionStore.text(values)
        try SessionStore.checkpoint(directory: directory, state: state, transcript: transcript, text: text)
        onChange(state, text)
    }
    // Audio producers must already be stopped before pause/finish.
    func pause() throws {
        try consumer.sync {
            paused = true; pump()
            for track in tracks { try closeChunk(track, through: track.frames); try track.checkpoint() }
            var events = state["pauseEvents"] as? [[String: Any]] ?? []
            events.append(["type": "pause", "at": ISO8601DateFormatter().string(from: Date())]); state["pauseEvents"] = events
            try persist()
        }
    }
    func resume() throws {
        try consumer.sync {
            for track in tracks { track.meter.reset() }
            paused = false
            var events = state["pauseEvents"] as? [[String: Any]] ?? []
            events.append(["type": "resume", "at": ISO8601DateFormatter().string(from: Date())]); state["pauseEvents"] = events
            try persist()
        }
    }
    func recordSystemEvent(_ event: String) {
        consumer.async { [self] in
            guard !closed else { return }
            var events = state["systemAudioEvents"] as? [[String: String]] ?? []
            events.append(["event": event, "at": ISO8601DateFormatter().string(from: Date())])
            state["systemAudioEvents"] = Array(events.suffix(64))
        }
    }
    func finish(reason: String? = nil, cause: String? = nil) {
        consumer.sync {
            guard !closed else { return }
            if let cause { state["stopReason"] = cause }
            timer?.cancel(); timer = nil; paused = true; pump(); captureError = captureError ?? reason
            do {
                for track in tracks { try closeChunk(track, through: track.frames) }
            } catch { captureError = error.localizedDescription }
            stoppedReports = tracks.map { $0.finish() }
            if tracks.contains(where: { $0.frames == 0 || $0.issue != nil || tx_probe_dropped($0.queue) > 0 }) {
                captureError = captureError ?? "Uma fonte não entregou áudio completo. Arquivos preservados."
            }
            condition.lock(); closed = true; condition.broadcast(); condition.unlock()
            do {
                try SessionStore.write(["tracks": stoppedReports ?? [], "error": captureError as Any? ?? NSNull()],
                                       to: directory.appendingPathComponent("capture.json"))
                try persist()
            } catch { notifyFatal(error.localizedDescription) }
        }
    }
    func cancelInference() {
        condition.lock(); workerFailed = true; condition.broadcast(); condition.unlock(); worker.cancel()
    }
    // Offline harness hooks: no device capture or model behavior changes.
    func pumpForTest() { consumer.sync { pump() } }
    func waitForTest() throws {
        condition.lock(); defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(120)
        while !waiting.isEmpty || inFlight != nil {
            if workerFailed { throw ProbeError.message("Worker falhou no replay") }
            if !condition.wait(until: deadline) { throw ProbeError.message("Timeout no replay") }
        }
    }
    func waitFinishedForTest() throws {
        for _ in 0..<1200 {
            let done = consumer.sync { workerDone }
            if done { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw ProbeError.message("Timeout ao finalizar replay")
    }
}
