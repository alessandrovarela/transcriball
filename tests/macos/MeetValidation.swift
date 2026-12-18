import Foundation

enum MeetValidation {
    @MainActor static func run() throws {
        var passed: [String] = []
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw ProbeError.message("Meet test failed: " + name) }; passed.append(name)
        }
        let one = MeetOneShot()
        var calls = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 0.05
        for _ in 0..<200 { one.schedule(at: deadline) { calls += 1 } }
        one.schedule(at: deadline + 0.1) { calls += 100 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        try check(calls == 1, "one coalesced read, no heartbeat")
        one.schedule(at: ProcessInfo.processInfo.systemUptime + 0.05) { calls += 1 }
        one.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        try check(calls == 1, "disabled automation cancels pending work")
        try check(NativeMeetEvents.wants("AXTitleChanged", following: false), "Chrome title can trigger discovery")
        try check(!NativeMeetEvents.wants("AXValueChanged", following: false), "ignore typing when no room is known")
        try check(NativeMeetEvents.wants("AXUIElementDestroyed", following: true), "destruction wakes a tracked tab")
        var clock = NativeMeetClock()
        _ = clock.discontinuity(now: 10, wall: 100)
        try check(!clock.discontinuity(now: 610, wall: 700), "quiet time is not sleep")
        try check(clock.discontinuity(now: 612, wall: 754), "clock divergence invalidates evidence")

        // A complete native lifecycle using the production policies with synthetic Chrome samples.
        let generation = UUID()
        func visual(_ state: String) -> NativeMeetVisualSample {
            var sample = NativeMeetVisualSample(trusted: true)
            sample.complete = true
            sample.tabs = [NativeMeetTab(id: 1, selected: true, state: state,
                documentGeneration: generation, roomIdentity: "room-a")]
            return sample
        }
        var start = NativeMeetStartPolicy(requireRoomIdentity: true)
        var stop = NativeMeetStopPolicy()
        var context = NativeObservationContext()
        var starts = 0, stops = 0
        for i in 0...18 {
            let t = Double(i * 2)
            let state = i < 2 ? "preparing" : i == 7 ? "unknown" : i == 8 || i >= 12 ? "left" : "joined"
            let sample = visual(state)
            let candidate = start.update(sample, now: t, wall: 1000+t, enabled: true, occupied: context.sessionID != nil)
            if let candidate {
                try check(i == 3, "start on the second joined poll after the lobby")
                try check(start.confirms(candidate, now: t, wall: 1000+t), "reconfirm before capture")
                starts += 1
                context = NativeObservationContext(sessionID: "test", sessionState: "recording", automaticSession: true)
            }
            context.observedAt = 1000+t
            if stop.update(sample, sessionID: context.sessionID, eligible: context.canStop(at: 1000+t), now: t) {
                stops += 1
                try check(i > 12, "a brief loss or reconnection never stops capture")
            }
        }
        try check(starts == 1 && stops == 1, "one start and one confirmed stop")

        var quiet = NativeMeetStopPolicy()
        var idleStart = NativeMeetStartPolicy(requireRoomIdentity: true)
        func enter(_ s: String, _ t: Double) -> Set<Int>? {
            idleStart.update(visual(s), now: t, wall: 1000+t, enabled: true, occupied: false)
        }
        try check(enter("preparing", 0) == nil && idleStart.nextCheck(after: 0) == nil, "lobby stays quiet")
        try check(enter("joined", 100) == nil && idleStart.nextCheck(after: 100) == 102, "one entry deadline")
        try check(enter("joined", 102.1) == [1] && idleStart.nextCheck(after: 102.1) == nil, "no repeated entry")
        _ = quiet.update(visual("joined"), sessionID: "auto", eligible: true, now: 103, wall: 1103)
        try check(quiet.nextCheck(after: 103) == nil, "no scans for a stable meeting")
        _ = enter("left", 600)
        try check(idleStart.nextCheck(after: 600) == 608, "room release has a deadline")
        _ = enter("left", 608.1)
        try check(idleStart.nextCheck(after: 608.1) == nil, "release stops scheduling")
        _ = enter("joined", 610)
        try check(enter("joined", 612.1) == [1], "same room can start after explicit exit")
        _ = quiet.update(visual("left"), sessionID: "auto", eligible: true, now: 600, wall: 1600)
        try check(quiet.nextCheck(after: 600) == 608, "quiet owner still needs exit confirmation")
        try check(quiet.update(visual("left"), sessionID: "auto", eligible: true, now: 608.1, wall: 1608.1), "quiet exit confirmed by a fresh read")
        try check(quiet.nextCheck(after: 608.1) == nil, "exit stops scheduling")
        var closed = visual("joined")
        closed.tabs = []; closed.closedTabIDs = [1]
        quiet = NativeMeetStopPolicy()
        _ = quiet.update(visual("joined"), sessionID: "s", eligible: true, now: 1)
        _ = quiet.update(closed, sessionID: "s", eligible: true, now: 120)
        try check(quiet.nextCheck(after: 120) == 128, "closed tab schedules one fresh check")
        _ = quiet.update(visual("joined"), sessionID: "s", eligible: true, now: 125)
        try check(quiet.nextCheck(after: 125) == nil, "reconnection cancels deadline")
        _ = quiet.update(visual("left"), sessionID: "s", eligible: true, now: 126)
        try check(!quiet.update(visual("left"), sessionID: "s", eligible: true, now: 134, wall: 200),
                  "suspension during exit vetoes stop")
        idleStart.invalidateEvidence()
        try check(!idleStart.confirms([1], now: 612.2, wall: 1612.2), "disable or sleep invalidates permission callback")
        idleStart = NativeMeetStartPolicy(requireRoomIdentity: true)
        _ = enter("joined", 0); let pending = enter("joined", 2) ?? []
        _ = enter("left", 3)
        try check(pending == [1] && !idleStart.confirms(pending, now: 3, wall: 1003),
                  "exit during microphone prompt revokes pending claim")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("transcriball-brand-" + UUID().uuidString)
        let fm = FileManager.default; defer { try? fm.removeItem(at: root) }
        let old = root.appendingPathComponent(BrandMigration.formerName), new = root.appendingPathComponent("Transcriball")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        let original = Data("original bytes and preferences".utf8)
        try original.write(to: old.appendingPathComponent("library.sqlite"))
        var lease: LibraryLease? = try LibraryLease(old)
        do { try BrandMigration.run(in: root); throw ProbeError.message("Moved an open library") }
        catch { try check(fm.fileExists(atPath: old.path), "open old library is preserved") }
        withExtendedLifetime(lease) {}; lease = nil
        try BrandMigration.run(in: root)
        let moved = try Data(contentsOf: new.appendingPathComponent("library.sqlite"))
        try check(moved == original && !fm.fileExists(atPath: old.path), "rename preserves bytes without duplicate")
        try BrandMigration.run(in: root)
        try check(fm.fileExists(atPath: new.path), "brand migration idempotent")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        do { try BrandMigration.run(in: root); throw ProbeError.message("Merged conflicting libraries") }
        catch { try check(fm.fileExists(atPath: old.path) && fm.fileExists(atPath: new.path), "conflicting libraries preserved") }
        print(try LibraryDatabase.encode(["passed": passed, "count": passed.count, "audioCapture": false]))
    }
}
