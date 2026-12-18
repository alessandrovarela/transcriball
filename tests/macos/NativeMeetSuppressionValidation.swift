import Foundation

enum NativeMeetSuppressionValidation {
    // Launched as distinct OS processes by the regression script. No app model,
    // real library, browser, permissions or audio devices are initialized.
    static func process(root: URL, stage: String) throws {
        let store = try NativeMeetSuppressionStore(root: root)
        let route = ["relaunch", "reenter"].contains(stage) ? "/meet/" : "/"
        guard let room = NativeMeetSuppressionStore.identity("https://meet.google.com" + route + "abc-defg-hij", key: store.identityKey)
        else { throw ProbeError.message("Missing room identity for " + stage) }
        var policy = NativeMeetStartPolicy(suppressedRooms: store.rooms, requireRoomIdentity: true)
        var sample = NativeMeetVisualSample(trusted: true)
        let id = Int.random(in: 1...999999)
        sample.tabs = [.init(id: id, selected: true, state: stage == "release" ? "left" : "joined",
                             documentGeneration: UUID(), roomIdentity: room)]
        var starts = 0
        for t in stride(from: 0.0, through: 12, by: 2) {
            if policy.update(sample, now: t, wall: 1000+t, enabled: true, occupied: false) != nil { starts += 1 }
        }
        switch stage {
        case "stop":
            guard starts == 1 else { throw ProbeError.message("Initial capture missing") }
            policy.suppress(persist: true)
        case "relaunch":
            guard starts == 0, policy.suppressedRooms == [room] else { throw ProbeError.message("Restart bypassed stop") }
        case "release":
            guard starts == 0, policy.suppressedRooms.isEmpty else { throw ProbeError.message("Exit failed to release") }
        case "reenter":
            guard starts == 1 else { throw ProbeError.message("Fresh entry blocked") }
        default: throw ProbeError.message("Unknown isolated probe stage")
        }
        try store.save(policy.suppressedRooms)
        print(try LibraryDatabase.encode(["stage":stage,"starts":starts,"pid":ProcessInfo.processInfo.processIdentifier,"passed":true]))
    }
    static func run() throws {
        var passed: [String] = []
        func check(_ ok: Bool, _ name: String) throws {
            guard ok else { throw ProbeError.message("Native suppression: " + name) }
            passed.append(name)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("transcriball-suppression-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try NativeMeetSuppressionStore(root: root)
        let room = NativeMeetSuppressionStore.identity("https://meet.google.com/abc-defg-hij?authuser=0", key: store.identityKey)!
        let other = NativeMeetSuppressionStore.identity("https://meet.google.com/klm-nopq-rst", key: store.identityKey)!
        try check(room == NativeMeetSuppressionStore.identity("https://meet.google.com/abc-defg-hij/", key: store.identityKey), "same room ignores account query and trailing slash")
        guard let alias = NativeMeetSuppressionStore.identity("https://meet.google.com/meet/abc-defg-hij/?authuser=1", key: store.identityKey)
        else { throw ProbeError.message("Missing /meet/ identity") }
        try check(alias == room, "both Meet paths share a persisted fingerprint")
        try check(room != other, "independent rooms have different fingerprints")
        try check(NativeMeetSuppressionStore.identity("https://example.com/abc-defg-hij", key: store.identityKey) == nil, "unrelated host cannot create room identity")
        let secondRoot = root.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
        let second = try NativeMeetSuppressionStore(root: secondRoot)
        try check(room != NativeMeetSuppressionStore.identity("https://meet.google.com/abc-defg-hij", key: second.identityKey), "different installations unlink fingerprints")
        let g = UUID()
        func sample(_ state: String?, id: Int = 1, room: String? = room, complete: Bool = true, trusted: Bool = true, generation: UUID = g) -> NativeMeetVisualSample {
            var s = NativeMeetVisualSample(trusted: trusted); s.complete = complete
            s.tabs = [.init(id: id, selected: state != nil, state: state, documentGeneration: generation, roomIdentity: room)]
            return s
        }
        func advance(_ p: inout NativeMeetStartPolicy, _ s: NativeMeetVisualSample, _ t: Double) -> Set<Int>? {
            p.update(s, now: t, wall: 1000+t, enabled: true, occupied: false)
        }
        var recurrence = NativeMeetStartPolicy(requireRoomIdentity: true)
        try check(advance(&recurrence, sample("preparing", room: alias), 0) == nil &&
                  advance(&recurrence, sample("preparing", room: alias), 5) == nil, "lobby cannot start capture")
        try check(advance(&recurrence, sample("joined", room: alias), 6) == nil &&
                  advance(&recurrence, sample("joined", room: alias), 7.99) == nil &&
                  advance(&recurrence, sample("joined", room: alias), 8) == [1], "confirmed /meet/ participation starts once")
        try check(advance(&recurrence, sample("joined"), 10) == nil &&
                  advance(&recurrence, sample("joined"), 12) == nil, "switching routes cannot restart the same call")
        recurrence.suppress(persist: true)
        try check(recurrence.suppressedRooms == [room], "manual stop on either path applies to both")
        var p = NativeMeetStartPolicy(requireRoomIdentity: true)
        try check(advance(&p, sample("joined"), 0) == nil, "one reading cannot start")
        try check(advance(&p, sample("joined"), 2) == [1], "initial capture allowed")
        _ = advance(&p, sample(nil,room:nil), 6)
        p.suppress(persist: true); try store.save(p.suppressedRooms)
        try check(store.rooms == [room], "stop while tab hidden persists known participation")
        let bytes = try Data(contentsOf: root.appendingPathComponent("native-meet-suppression.json"))
        let raw = String(decoding: bytes, as: UTF8.self)
        try check(!raw.contains("abc-defg-hij") && !raw.contains("https:") && !raw.contains(g.uuidString), "disk contains no URL room code or AX identity")
        let log = String(decoding: try JSONEncoder().encode(sample("joined")), as: UTF8.self)
        try check(!log.contains(room), "diagnostics exclude fingerprint")
        let attrs = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("native-meet-suppression.json").path)
        try check((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "suppression file owner-only")
        let reopened = try NativeMeetSuppressionStore(root: root)
        p = NativeMeetStartPolicy(suppressedRooms: reopened.rooms, requireRoomIdentity: true)
        let rejoined = sample("joined",id:77,generation:UUID())
        for t in [0.0,2,4,6] { try check(advance(&p,rejoined,t) == nil, "relaunch new AX identity stays stopped \(t)") }
        for (t,state) in [(8.0,"preparing"),(10,"unknown"),(12,"joined"),(14,"joined"),(16,"joined")] {
            try check(advance(&p,sample(state,id:77),t) == nil,"reload does not release room \(t)")
        }
        for t in [30.0,32,34] { try check(advance(&p,rejoined,t) == nil,"sleep gap retains decision \(t)") }
        _ = advance(&p,sample("left",id:77),36); _ = advance(&p,sample("left",id:77),38)
        _ = advance(&p,sample("left",id:77,complete:false),40)
        for t in [42.0,44,46,48] { _ = advance(&p,sample("left",id:77),t); try check(p.suppressedRooms == [room],"incomplete sample resets exit timer \(t)") }
        _ = advance(&p,sample("left",id:77),50); try reopened.save(p.suppressedRooms)
        try check(try NativeMeetSuppressionStore(root: root).rooms.isEmpty, "confirmed exit durably releases room")
        _ = advance(&p,rejoined,52)
        try check(advance(&p,rejoined,54) == [77], "new entry after explicit exit starts")
        p = NativeMeetStartPolicy(suppressedRooms:[room],requireRoomIdentity:true)
        _ = advance(&p,sample("joined",room:other),0)
        try check(advance(&p,sample("joined",room:other),2) == [1], "unrelated room still starts after restart")
        for intermediate in [true, false] {
            p = NativeMeetStartPolicy(requireRoomIdentity:true)
            for t in [0.0,2,4] { _ = advance(&p,sample("joined"),t) }
            p.suppress(persist:true)
            if intermediate { _ = advance(&p,sample("other-document",room:nil),6) }
            let next = sample("joined",room:other,generation:intermediate ? UUID() : g)
            try check(advance(&p,next,8) == nil && advance(&p,next,9.999) == nil, "changed room needs new confirmation")
            try check(advance(&p,next,10) == [1], "new meeting in reused tab starts once")
            try check(advance(&p,next,14) == nil, "no duplicate for second room")
            try check(p.suppressedRooms == [room], "original manual stop still applies")
            for t in [16.0,18,20,22] {
                try check(advance(&p,sample("joined"),t) == nil, "return to manually stopped room stays suppressed")
            }
        }
        p = NativeMeetStartPolicy(requireRoomIdentity:true)
        for t in [0.0,2,4] { _ = advance(&p,sample("joined"),t) }
        _ = advance(&p,sample("joined",room:other),6)
        try check(!p.confirms([1],now:6,wall:1006), "old permission wait cannot start a new room in the same document")
        try check(advance(&p,sample("joined",room:other),7.999) == nil, "different room cannot inherit stability")
        try check(advance(&p,sample("joined",room:other),8) == [1], "new room without intervening left can start after stability")
        p = NativeMeetStartPolicy(suppressedRooms:[room],requireRoomIdentity:true)
        for t in [0.0,2,4,6] { try check(advance(&p,sample("joined",room:nil),t) == nil,"unidentified room never bypasses suppression \(t)") }
        p = NativeMeetStartPolicy(suppressedRooms:[room],requireRoomIdentity:true)
        var pair = sample("left"); pair.tabs.append(.init(id:2,selected:false,state:"joined",documentGeneration:g,roomIdentity:room))
        for t in [0.0,2,4,6,8,10] { _ = advance(&p,pair,t) }
        try check(p.suppressedRooms == [room],"departure of one alias does not release another ongoing tab")
        pair.tabs=[];pair.closedTabIDs=[1,2]; _ = advance(&p,pair,12)
        try check(p.suppressedRooms.isEmpty,"all tracked aliases closed releases room")
        p = NativeMeetStartPolicy(suppressedRooms:[room],requireRoomIdentity:true)
        for t in [0.0,2,4,6] { _ = advance(&p,sample("left"),t) }
        _ = advance(&p,sample("left",generation:UUID()),8)
        try check(p.suppressedRooms == [room],"replacement document cannot inherit exit timer")
        _ = advance(&p,sample("left",trusted:false),10)
        try check(p.suppressedRooms == [room],"permission loss cannot release persisted stop")
        try store.save([room]); let path = root.appendingPathComponent("native-meet-suppression.json")
        try Data("broken".utf8).write(to:path)
        var failed = false
        do { _ = try NativeMeetSuppressionStore(root:root) } catch { failed = true }
        try check(failed && (try String(contentsOf:path)) == "broken", "corrupt state fails closed without overwriting")
        // Unwritable destination: policy retains suppression and caller must veto start.
        try FileManager.default.removeItem(at:path);try FileManager.default.createDirectory(at:path,withIntermediateDirectories:false)
        failed = false
        do { try store.save([]) } catch { failed = true }
        try check(failed && store.rooms == [room], "failed write preserves previous decision")
        print(try LibraryDatabase.encode(["passed":passed,"count":passed.count]))
    }
}
