import Foundation
import AVFoundation

enum ManualValidation {
    // Accelerated capture, no microphone, wall-clock wait or model inference.
    static func hourBoundary() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let track = try Track("system", directory: folder)
        let marker = [Float](repeating: 0.25, count: 4000)
        for block in 0..<(3605 * 2) {
            marker.withUnsafeBufferPointer {
                enqueue(track, $0.baseAddress!, frames: 4000, stride: 1, rate: 8000, host: 0, ticksPerFrame: 0)
            }
            track.drain()
            if block == 7199 { try track.checkpoint() }
        }
        let end = UInt64(3605 * 8000)
        precondition(track.frames == end && track.issue == nil && tx_probe_dropped(track.queue) == 0)
        let after = folder.appendingPathComponent("tail.wav")
        try track.snapshot(from: 3600 * 8000, through: end, to: after)
        _ = track.finish()
        let (frames, rate) = try AudioArchive.repair(folder.appendingPathComponent("system.wav"))
        let tail = try Data(contentsOf: after)
        precondition(frames == end && rate == 8000 && tail.count == 44 + 5 * 8000 * 4)
        precondition(tail.suffix(4) == Data([0, 0, 128, 62]))
        precondition(SessionStore.clock(Double(frames)/rate) == "01:00:05")
        precondition(Track.fitsWave(Track.maxWaveFrames - 1, adding: 1))
        precondition(!Track.fitsWave(Track.maxWaveFrames, adding: 1))
        print(#"{"seconds":3605,"tailSeconds":5,"wavBoundary":true,"dropped":0,"deviceCapture":false}"#)
    }
    static func startupTest() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let track = try Track("system", directory: folder)
        let samples = [Float](repeating: 0.125, count: 512)
        // Reproduce the old ordering: more callbacks than the bounded queue can
        // hold while a second device is still starting.
        let baseline = tx_probe_queue_new()!
        for _ in 0..<200 {
            samples.withUnsafeBufferPointer { _ = tx_probe_push(baseline, $0.baseAddress!, 512, 1, 48000, 0) }
        }
        let oldDrops = tx_probe_dropped(baseline); tx_probe_queue_free(baseline)
        precondition(oldDrops > 0)
        let session = try ManualSession(directory: folder, title: "Startup test", tracks: [track], onChange: { _, _ in })
        session.prepareCapture(); session.prepareCapture() // Idempotent, one consumer.
        for _ in 0..<200 {
            samples.withUnsafeBufferPointer { enqueue(track, $0.baseAddress!, frames: 512, stride: 1, rate: 48000, host: 0, ticksPerFrame: 0) }
            Thread.sleep(forTimeInterval: 0.01) // Simulated hardware startup delay.
        }
        // Simulate failure of the second device. Stop producer, preserve all PCM.
        session.finish(reason: "Injected second-device startup failure")
        precondition(track.frames == 200*512 && tx_probe_dropped(track.queue) == 0)
        let audio = try AVAudioFile(forReading: folder.appendingPathComponent("system.wav"))
        precondition(audio.length == 200*512)
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: UInt32(audio.length))!
        try audio.read(into: buffer)
        precondition(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)).allSatisfy { $0 == 0.125 })
        print("{\"startupDrain\":true,\"oldOrderingDroppedBlocks\":\(oldDrops),\"newOrderingDroppedBlocks\":0,\"preservedFramesAfterStartupFailure\":\(track.frames),\"pcmExact\":true,\"deviceCapture\":false}")
    }
    static func selfTest() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let track = try Track("system", directory: folder)
        let data = (0..<9600).map { Float($0 % 100)/100 }
        data.withUnsafeBufferPointer { enqueue(track, $0.baseAddress!, frames: 9600, stride: 1, rate: 48000, host: 42, ticksPerFrame: 500) }
        track.drain(); try track.checkpoint()
        let level = track.meter.take(now: ProcessInfo.processInfo.systemUptime)
        precondition(level.receiving && level.level > 0 && !level.stalled)
        data.withUnsafeBufferPointer { enqueue(track, $0.baseAddress!, frames: 9600, stride: 1, rate: 48000, host: 42, ticksPerFrame: 500) }
        track.drain()
        // Recover bytes written after the latest header checkpoint, without truncation.
        let recovered = try AudioArchive.repair(folder.appendingPathComponent("system.wav"))
        precondition(recovered.0 == 19200 && recovered.1 == 48000)
        let slice = folder.appendingPathComponent("slice.wav")
        try track.snapshot(from: 8000, through: 12000, to: slice)
        let file = try AVAudioFile(forReading: slice)
        precondition(file.length == 4000)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4000)!
        try file.read(into: buffer)
        let expected = Array((data+data)[8000..<12000])
        precondition(Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: 4000)) == expected)
        do { try track.snapshot(from: 10, through: 99999, to: slice); preconditionFailure("Invalid snapshot accepted") } catch {}
        let report = track.finish(); precondition(report["droppedBlocks"] as? UInt64 == 0)
        let chunk = ManualChunk(source: "system", index: 0, start: 0, end: 19200, rate: 48000)
        let json = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: chunk.json)) as! [String: Any]
        let decoded = try ManualChunk(json); precondition(decoded.end == 19200)
        // Silence with arriving samples is healthy; absent callbacks are distinct.
        var meter = AudioMeter(); meter.reset(now: 0)
        precondition(!meter.take(now: 0).stalled)
        meter.receive(rms: 0, peak: 0, frames: 4800, now: 6)
        let silence = meter.take(now: 6)
        precondition(silence.receiving && silence.level == 0 && !silence.stalled)
        precondition(meter.take(now: 8).stalled)
        meter.reset(now: 9); precondition(!meter.take(now: 9).stalled)
        meter.receive(rms: 0.01, peak: 0.1, frames: 4800, now: 10)
        let quiet = meter.take(now: 10)
        meter.receive(rms: 0.5, peak: 0.9, frames: 4800, now: 10.1)
        let loud = meter.take(now: 10.1)
        precondition(quiet.level > 0 && loud.level > quiet.level && loud.level <= 1)
        var other = AudioMeter(); other.reset(now: 0)
        precondition(other.take(now: 10).level == 0) // Independent source.
        try StorageBudget.require(StorageBudget.startBytes, minimum: StorageBudget.startBytes)
        do {
            try StorageBudget.require(StorageBudget.reserveBytes-1, minimum: StorageBudget.reserveBytes)
            preconditionFailure("Low disk accepted")
        } catch {}
        print("{\"audioMeters\":true,\"silenceDistinctFromStall\":true,\"sourceIsolation\":true,\"diskReserve\":true,\"manualSelfTest\":true,\"checkpointRecoveryFrames\":19200,\"boundedSnapshotExact\":true,\"rustHandoff\":true}")
    }

    static func replay(_ source: URL, output: URL) throws {
        if CommandLine.arguments.contains("--test-retention") {
            guard SessionStore.database != nil, SessionStore.managed(output),
                  UUID(uuidString: output.lastPathComponent) != nil else {
                throw ProbeError.message("Retention tests require a temporary library and a UUID session directory.")
            }
        }
        guard !FileManager.default.fileExists(atPath: output.path) else { throw ProbeError.message("Use uma pasta nova") }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let file = try AVAudioFile(forReading: source), format = file.processingFormat
        guard format.channelCount == 1, Double(file.length)/format.sampleRate >= 125 else { throw ProbeError.message("Replay requer 125 s de áudio mono") }
        let tracks = try ["system", "microphone"].map { try Track($0, directory: output) }
        var meterUpdates = 0
        var meteredSources = Set<String>()
        var exportFolder: String?
        if let i = CommandLine.arguments.firstIndex(of: "--export-root"), CommandLine.arguments.count > i+1 {
            exportFolder = CommandLine.arguments[i+1]
        }
        let session = try ManualSession(directory: output, title: "Replay público · duas fontes simuladas", tracks: tracks, onChange: { _, _ in }, onLevels: { values in
            meterUpdates += 1
            for (source, reading) in values where reading.receiving { meteredSources.insert(source) }
        }, exportFolder: exportFolder,
            audioRetention: CommandLine.arguments.contains("--test-retention") ? .deleteAfterTranscription : nil)
        session.start(realtime: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        let target = AVAudioFramePosition(125*format.sampleRate)
        var nextPump = 4.0, didPause = false, killed = false
        let injectFailure = CommandLine.arguments.contains("--fail-worker")
        while file.framePosition < target {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(4096, target-file.framePosition)))
            for track in tracks {
                enqueue(track, buffer.floatChannelData![0], frames: buffer.frameLength, stride: 1,
                        rate: format.sampleRate, host: 0, ticksPerFrame: 0)
            }
            session.pumpForTest()
            let seconds = Double(file.framePosition)/format.sampleRate
            if seconds >= nextPump {
                if !killed { try session.waitForTest() }; nextPump += 4
            }
            if seconds >= 35 && !didPause {
                try session.pause(); let before = tracks.map(\.frames)
                session.pumpForTest(); precondition(tracks.map(\.frames) == before)
                try session.resume(); didPause = true
            }
            if injectFailure && !killed && seconds >= 70 { session.cancelInference(); killed = true }
        }
        session.finish(); try session.waitFinishedForTest()
        let first = try SessionStore.read(output.appendingPathComponent("session.json"))
        if injectFailure {
            precondition(first["state"] as? String == "needsTranscription")
            if CommandLine.arguments.contains("--test-retention"), let db = SessionStore.database {
                let before = try LibraryMigration.manifest(output)
                let cleanup = AudioRetention.clean(db: db, library: SessionStore.libraryRoot)
                let after = try LibraryMigration.manifest(output)
                precondition(cleanup.errors.isEmpty && cleanup.removedBytes == 0 && before == after)
            }
            let retry = try ManualSession.retry(directory: output, onChange: { _, _ in })
            try retry.waitFinishedForTest()
        }
        let state = try SessionStore.read(output.appendingPathComponent("session.json"))
        guard state["state"] as? String == "completed" else {
            throw ProbeError.message("Replay não concluído: \(state["message"] as? String ?? "consulte o log do motor"). Verifique acesso ao Metal/GPU e o worker local.")
        }
        let chunks = try (state["chunks"] as! [[String: Any]]).map { try ManualChunk($0) }
        for name in ["system", "microphone"] {
            var end: UInt64 = 0
            for chunk in chunks.filter({ $0.source == name }).sorted(by: { $0.index < $1.index }) {
                precondition(chunk.start == end && chunk.end-chunk.start <= UInt64(format.sampleRate*60)); end = chunk.end
            }
            precondition(end == UInt64(target))
            let saved = try AVAudioFile(forReading: output.appendingPathComponent(name+".wav"))
            precondition(saved.length == target)
        }
        let results = try SessionStore.read(output.appendingPathComponent("transcript.json"))["results"] as! [[String: Any]]
        precondition(results.count == chunks.count && results.allSatisfy { $0["final"] as? Bool == true })
        precondition(meterUpdates > 0 && meteredSources == Set(["system", "microphone"]))
        if SessionStore.managed(output) {
            let snapshot = try SessionStore.snapshot(output)
            precondition(snapshot.state["state"] as? String == "completed")
            precondition((snapshot.transcript["results"] as? [[String: Any]])?.count == chunks.count)
            if let db = SessionStore.database, exportFolder != nil {
                let count = try AutomaticExport.runPending(db: db, library: SessionStore.libraryRoot)
                precondition(count == 1)
            }
        }
        if CommandLine.arguments.contains("--test-retention"), let db = SessionStore.database {
            let before = try LibraryMigration.manifest(output)
            precondition(before["system.wav"] != nil && before["microphone.wav"] != nil)
            let cleanup = AudioRetention.clean(db: db, library: SessionStore.libraryRoot)
            precondition(cleanup.errors.isEmpty && cleanup.removedBytes > 0)
            precondition(!FileManager.default.fileExists(atPath: output.appendingPathComponent("system.wav").path))
            precondition(!FileManager.default.fileExists(atPath: output.appendingPathComponent("microphone.wav").path))
            let after = try LibraryMigration.manifest(output)
            for name in ["session.json", "transcript.json", "transcript.txt", "capture.json"] { precondition(before[name] == after[name]) }
        }
        let report: [String: Any] = ["passed": true, "retentionCleanup": CommandLine.arguments.contains("--test-retention"), "meterUpdates": meterUpdates, "meteredSources": meteredSources.sorted(), "audioSecondsPerSource": 125, "simulatedSources": 2,
            "pauseResume": didPause, "workerKilled": killed, "pendingRetryCompleted": injectFailure,
            "chunks": chunks.count, "duplicateFinals": false, "deviceCapture": false]
        try SessionStore.write(report, to: output.appendingPathComponent("manual-validation.json"))
        print(String(data: try JSONSerialization.data(withJSONObject: report, options: .sortedKeys), encoding: .utf8)!)
    }
}
