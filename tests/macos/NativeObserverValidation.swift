import Foundation

enum NativeObserverValidation {
    static func run() throws {
        var passed: [String] = []
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw ProbeError.message("Native observation test failed: " + name) }; passed.append(name)
        }
        let input = NativeProviderSignal(provider: "chrome", input: true, output: true)
        let playback = NativeProviderSignal(provider: "chrome", input: false, output: true)
        var p = NativeMeetingHypothesis()
        try check(p.update([input], complete: true, now: 0) == "candidate", "input is only a candidate initially")
        _ = p.update([input], complete: true, now: 2)
        try check(p.update([input], complete: true, now: 4) == "possible-call", "sustained input yields hypothesis only")
        try check(p.update([playback], complete: true, now: 6) == "uncertain", "input loss is not meeting end")
        for t in [8.0, 10, 12] { _ = p.update([playback], complete: true, now: t) }
        try check(p.update([playback], complete: true, now: 14) == "no-input-evidence", "playback alone is not a call")
        try check(p.update([input], complete: false, now: 16) == "unknown", "API failure cannot confirm call or end")
        try check(p.update([input], complete: true, now: 18) == "candidate", "failure resets continuity")
        _ = p.update([input], complete: true, now: 20)
        _ = p.update([input], complete: true, now: 22)
        try check(p.update([input], complete: true, now: 100) == "candidate", "wake after missing samples resets continuity")
        try check(p.update([input], complete: true, now: 99) == "candidate", "backwards time resets continuity")
        let raw = NativeAudioSample(processes: [
            NativeAudioProcess(pid: 1, bundle: "app.transcriball.manual", input: true, output: true),
            NativeAudioProcess(pid: 9, bundle: "com.google.Chrome", input: true, output: true),
            NativeAudioProcess(pid: 2, bundle: "com.google.Chrome.helper", input: true, output: false),
            NativeAudioProcess(pid: 3, bundle: "com.google.Chrome", input: false, output: true),
            NativeAudioProcess(pid: 4, bundle: "com.example.music", input: true, output: true)])
        let signals = NativeMeetingHypothesis.signals(raw, ownPID: 9)
        try check(signals == [input], "helpers merge by provider; own process and unrelated apps excluded")
        try check(NativeMeetingHypothesis.provider("com.google.ChromeEvil", pid: 2, ownPID: 9) == nil, "bundle prefix boundary")
        let record = NativeObservationRecord(timestamp: 100, uptime: 100, hypothesis: "possible-call", signals: signals,
            complete: true, errors: [], unidentifiedInputs: 0, sessionID: nil, sessionState: "idle", silencePrompt: false, sampleMilliseconds: 1)
        let data = try JSONEncoder().encode(record), text = String(decoding: data, as: UTF8.self)
        try check(!text.contains("com.google") && !text.contains("extensionReference") && !text.contains("comparison"),
                  "log omits raw process identities and retired fields")
        let decoded = try JSONDecoder().decode(NativeObservationRecord.self, from: data)
        try check(decoded.schema == 2 && decoded.mode == "native-start-stop-enabled", "native-only diagnostics")
        var context = NativeObservationContext(sessionID: "a", sessionState: "recording", observedAt: 100)
        try check(!context.canStop(at: 100), "manual session is always protected")
        context.automaticSession = true
        try check(context.canStop(at: 105) && !context.canStop(at: 106), "stale UI state never stops capture")
        context.sessionState = "paused"
        try check(context.canStop(at: 101), "paused automatic meeting is tracked")
        context.sessionState = "preparing"
        try check(!context.canStop(at: 101), "no stop during setup")
        context.sessionState = "recording"; context.sessionID = nil
        try check(!context.canStop(at: 101), "session identity required")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("transcriball-observer-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for _ in 0..<5 { try NativeObservationLog.append(data, root: root, limit: data.count + 2) }
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])
        try check(files.count == 2, "rotation keeps only current and previous")
        let bounded = try files.allSatisfy { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize! <= data.count + 2 }
        try check(bounded, "rotation bounds disk usage")
        let alias = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        var rejectedRoot = false
        do { try NativeObservationLog.append(data, root: alias) } catch { rejectedRoot = true }
        try check(rejectedRoot, "unsafe diagnostics directory is rejected")
        // A path collision must not write through a symlink.
        let current = root.appendingPathComponent("native-observer.jsonl"), victim = root.appendingPathComponent("protected")
        try Data("untouched".utf8).write(to: victim)
        try FileManager.default.removeItem(at: current)
        try FileManager.default.createSymbolicLink(at: current, withDestinationURL: victim)
        var rejected = false
        do { try NativeObservationLog.append(data, root: root) } catch { rejected = true }
        let protected = try String(contentsOf: victim)
        try check(rejected && protected == "untouched", "unsafe log path is rejected")
        print(try LibraryDatabase.encode(["passed": passed, "count": passed.count, "controlsRecording": false, "deviceCapture": false]))
    }
}
