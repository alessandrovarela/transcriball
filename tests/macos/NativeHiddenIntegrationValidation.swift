import Foundation

enum NativeHiddenIntegrationValidation {
    static func run() throws {
        var passed: [String] = []
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw ProbeError.message("Hidden integration: " + name) }; passed.append(name)
        }
        let generation = UUID(), replacement = UUID()
        func visual(_ ids: [Int] = [1]) -> NativeMeetVisualSample {
            var v = NativeMeetVisualSample(trusted: true)
            v.tabs = ids.map { NativeMeetTab(id: $0, selected: false) }; return v
        }
        func reading(_ id: Int = 1, _ state: String, gen: UUID? = nil) -> HiddenMeetReading {
            var r = HiddenDocumentReport(); r.selected = false; r.tabValid = true; r.documentValid = true
            r.originalMeetDocument = true; r.state = state
            if state == "joined" { r.controls.hangup = true; r.controls.camera = true; r.controls.microphone = true }
            if state == "left" { r.controls.home = true; r.controls.hostEnded = true }
            if state == "preparing" { r.controls.join = true }
            if state == "unavailable" { r.documentValid = false }
            return .init(tabID: id, generation: gen ?? generation, report: r)
        }
        // Switch tabs immediately after the first visible joined observation.
        var reader = NativeHiddenMeetIntegration()
        var start = NativeMeetStartPolicy(requireRoomIdentity: true)
        func entry(_ time: Double, observed: Double, selected: Bool) -> Set<Int>? {
            var v = visual()
            var r = reading(1, "joined")
            r.report.selected = selected
            if selected {
                v.tabs[0].selected = true
                v.tabs[0].state = "joined"
                v.tabs[0].roomIdentity = "test-room"
            }
            let snapshot = HiddenMeetSnapshot(uptime: observed, wallTime: observed, trusted: true, readings: [r])
            let merged = reader.merge(v, snapshot: snapshot, sessionID: "entry", eligible: true, now: time, wall: time)
            return start.update(merged, now: time, wall: time, enabled: true, occupied: false)
        }
        try check(entry(0, observed: 0, selected: true) == nil, "one visible sample cannot start")
        try check(entry(2, observed: 2, selected: false) == [1], "fresh hidden controls confirm the same meeting")
        start = NativeMeetStartPolicy(requireRoomIdentity: true)
        _ = entry(4, observed: 4, selected: true)
        try check(entry(6, observed: 4, selected: false) == nil, "older hidden evidence cannot confirm visible entry")
        start = NativeMeetStartPolicy(requireRoomIdentity: true)
        _ = entry(8, observed: 8, selected: true)
        _ = start.update(visual(), now: 9, wall: 9, enabled: true, occupied: false)
        try check(entry(10, observed: 10, selected: false) == nil && entry(12, observed: 10, selected: false) == nil,
                  "a cached hidden reading cannot confirm itself")
        try check(entry(14, observed: 14, selected: false) == [1], "new hidden observation confirms participation")

        var integration = NativeHiddenMeetIntegration(), policy = NativeMeetStopPolicy()
        func step(_ t: Double, _ readings: [HiddenMeetReading], ids: [Int] = [1], session: String = "s", eligible: Bool = true,
                  age: Double = 0, wallOffset: Double = 0, complete: Bool = true) -> Bool {
            var v = visual(ids); v.complete = complete
            let snapshot = HiddenMeetSnapshot(uptime: t-age, wallTime: t+wallOffset-age, trusted: true, readings: readings)
            let enriched = integration.merge(v, snapshot: snapshot, sessionID: session, eligible: eligible, now: t, wall: t+wallOffset)
            return policy.update(enriched, sessionID: session, eligible: eligible, now: t)
        }
        func reset() { integration = NativeHiddenMeetIntegration(); policy = NativeMeetStopPolicy() }
        _ = step(0, [reading(1,"joined")])
        try check(!step(600,[reading(1,"left")]), "hidden exit after quiet interval waits")
        try check(step(608.1,[reading(1,"left")]), "quiet hidden session remains owned")
        reset()
        _ = step(0, [reading(1,"joined")])
        for t in [2.0,4,6,8] { try check(!step(t,[reading(1,"left")]), "wait 8-second hidden exit confirmation \(t)") }
        try check(step(10,[reading(1,"left")]), "hidden host end stops owned session")
        try check(!step(12,[reading(1,"left")]), "hidden stop emitted once")
        reset()
        for t in stride(from: 0.0, through: 12, by: 2) { try check(!step(t,[reading(1,"left")]), "terminal without joined generation cannot stop \(t)") }
        reset(); _ = step(0,[reading(1,"joined")])
        for t in stride(from: 2.0, through: 12, by: 2) { try check(!step(t,[reading(1,"left",gen:replacement)]), "replacement document cannot inherit ownership \(t)") }
        _ = step(14,[reading(1,"joined",gen:replacement)])
        for t in [16.0,18,20,22] { _ = step(t,[reading(1,"left",gen:replacement)]) }
        try check(step(24,[reading(1,"left",gen:replacement)]), "fresh participation arms replacement")
        for state in ["preparing", "unavailable"] {
            reset(); _ = step(0,[reading(1,"joined")]); _ = step(2,[reading(1,"left")]); _ = step(4,[reading(1,state)])
            for t in [6.0,8,10,12,14] { try check(!step(t,[reading(1,"left")]), "\(state) invalidates hidden ownership \(t)") }
        }
        reset(); _ = step(0,[reading(1,"joined")]); _ = step(2,[reading(1,"left")])
        for t in [4.0,6,8,10,12] {
            try check(!step(t,[reading(1,"unknown")]), "same-document modal uncertainty vetoes stop \(t)")
        }
        for t in [14.0,16,18,20] {
            try check(!step(t,[reading(1,"left")]), "explicit terminal after modal needs new full confirmation \(t)")
        }
        try check(step(22,[reading(1,"left")]), "same-generation modal does not erase observed participation")
        reset(); _ = step(0,[reading(1,"joined")]); _ = step(2,[reading(1,"left")])
        try check(!step(4,[reading(1,"left")],age:4), "stale snapshot cannot advance exit")
        for t in [6.0,8,10,12,14] { try check(!step(t,[reading(1,"left")]), "stale reading requires fresh joined \(t)") }
        reset(); _ = step(0,[reading(1,"joined")]); _ = step(2,[reading(1,"left")])
        for t in [4.0,6,8,10,12,14] { try check(!step(t,[reading(1,"left")],session:"new"), "new session cannot inherit hidden exit \(t)") }
        reset(); _ = step(0,[reading(1,"joined")]); _ = step(2,[reading(1,"left")])
        try check(!step(4,[reading(1,"left")],complete:false), "incomplete inventory vetoes stop")
        try check(!step(6,[reading(1,"left")]), "incomplete inventory invalidates generation participation")
        reset(); _ = step(0,[reading(1,"joined")]); _ = step(2,[reading(1,"left")])
        for t in [4.0,6,8,10,12,14] { try check(!step(t,[reading(1,"left")],wallOffset:3600), "wall-clock sleep invalidates hidden ownership \(t)") }
        reset()
        _ = step(0,[reading(1,"joined"),reading(2,"joined")],ids:[1,2])
        for t in [2.0,4,6,8,10,12] { try check(!step(t,[reading(1,"left"),reading(2,"joined")],ids:[1,2]), "second hidden meeting prevents stop \(t)") }
        for t in [14.0,16,18,20] { _ = step(t,[reading(1,"left"),reading(2,"left")],ids:[1,2]) }
        try check(step(22,[reading(1,"left"),reading(2,"left")],ids:[1,2]), "all owned hidden meetings must leave")
        reset()
        for t in [0.0,2,4,6,8,10,12] { try check(!step(t,[reading(1,t==0 ? "joined":"left")],eligible:false), "manual session never armed \(t)") }
        reset(); _ = step(0,[reading(1,"joined")])
        var selected = visual(); selected.tabs[0].selected = true; selected.tabs[0].state = "preparing"
        let merged = integration.merge(selected,snapshot:.init(uptime:2,wallTime:2,trusted:true,readings:[reading(1,"left")]), sessionID:"s",eligible:true,now:2,wall:2)
        try check(merged.tabs[0].state == "preparing" && integration.appliedCount == 0, "visible reconnect wins over hidden terminal")
        reset(); _ = step(0,[reading(1,"joined")])
        var modal = visual(); modal.tabs[0].selected = true; modal.tabs[0].state = "unknown"
        let modalMerged = integration.merge(modal,snapshot:.init(uptime:2,wallTime:2,trusted:true,readings:[reading(1,"joined")]),sessionID:"s",eligible:true,now:2,wall:2)
        try check(!policy.update(modalMerged,sessionID:"s",eligible:true,now:2) && modalMerged.tabs[0].state == "unknown",
                  "visible modal wins over lagging joined without erasing same-generation participation")
        for t in [4.0,6,8,10] { try check(!step(t,[reading(1,"left")]), "hidden terminal after visible modal waits confirmation \(t)") }
        try check(step(12,[reading(1,"left")]), "visible modal then hidden terminal can finish same participation")
        reset(); _ = step(0,[reading(1,"joined")])
        for t in stride(from: 2.0, through: 3660, by: 2) { _ = step(t,[reading(1,"joined")]) }
        for t in [3662.0,3664,3666,3668] { _ = step(t,[reading(1,"left")]) }
        try check(step(3670,[reading(1,"left")]), "fresh readings remain eligible after one hour")
        reset(); _ = step(0,[reading(1,"joined"),reading(2,"joined")],ids:[1,2])
        // Real host-end path: the dialog temporarily removes semantic controls.
        _ = step(1,[reading(1,"unknown"),reading(2,"joined")],ids:[1,2])
        for t in [2.0,4,6,8,10] { _ = step(t,[reading(1,"left"),reading(2,"joined")],ids:[1,2]) }
        try check(policy.confirmedDepartureCount == 1, "hidden first room departure confirmed independently")
        var redirected = reading(1,"unavailable")
        redirected.report.complete = false; redirected.report.errors = [-25202]
        for t in [12.0,14,16,18] {
            try check(!step(t,[redirected,reading(2,"left")],ids:[1,2]), "invalid old terminal document keeps receipt but waits last room \(t)")
        }
        try check(step(20,[redirected,reading(2,"left")],ids:[1,2]), "hidden redirect after confirmed departure permits final stop")
        for failure in ["timeout","budget","stale","missing","generation"] {
            reset(); _ = step(0,[reading(1,"joined"),reading(2,"joined")],ids:[1,2])
            for t in [2.0,4,6,8,10] { _ = step(t,[reading(1,"left"),reading(2,"joined")],ids:[1,2]) }
            var lost = redirected; var age = 0.0
            if failure == "timeout" { lost.report.errors = [-25204] }
            if failure == "budget" { lost.report.errors = [] }
            if failure == "stale" { age = 4 }
            if failure == "generation" { lost.generation = replacement }
            let readings = failure == "missing" ? [reading(2,"left")] : [lost,reading(2,"left")]
            try check(!step(12,readings,ids:[1,2],age:age) && policy.confirmedDepartureCount == 0,
                      "\(failure) revokes prior hidden departure receipt")
        }
        // Replay of 0.3.14 real Chrome: hiding a joined tab returns a brief
        // cannotComplete, then the host dialog, then the same document's terminal.
        reset(); _ = step(0,[reading(1,"joined")]); _ = step(2,[reading(1,"joined")])
        var transient = reading(1,"unknown")
        transient.report.state = "unavailable"; transient.report.tabValid = false
        transient.report.complete = false; transient.report.errors = [-25204]
        try check(!step(4,[transient]), "transient tab read cannot itself stop")
        try check(!step(6,[reading(1,"unknown")]), "modal after transient read still vetoes")
        for t in [8.0,10,12,14] { try check(!step(t,[reading(1,"left")]), "recovered terminal needs full confirmation \(t)") }
        try check(step(16,[reading(1,"left")]), "same document recovers short tab read failure")
        reset(); _ = step(0,[reading(1,"joined")])
        for t in [2.0,4,6,8] { try check(!step(t,[transient]), "prolonged failure never stops \(t)") }
        for t in [10.0,12,14,16,18,20] { try check(!step(t,[reading(1,"left")]), "prolonged failure requires new participation \(t)") }
        for fault in ["replacement","invalidDocument","invalidElement","unidentifiedError"] {
            reset(); _ = step(0,[reading(1,"joined")]); var bad = transient
            if fault == "replacement" { bad.generation = replacement }
            if fault == "invalidDocument" { bad.report.documentValid = false }
            if fault == "invalidElement" { bad.report.errors = [-25202] }
            if fault == "unidentifiedError" { bad.report.errors = [] }
            _ = step(2,[bad])
            for t in [4.0,6,8,10,12,14] { try check(!step(t,[reading(1,"left")]), "\(fault) cannot retain participation \(t)") }
        }
        // Real 0.3.16: a modal destroys a child, not the retained document.
        // A's terminal must confirm independently while B reloads/rejoins.
        reset(); _ = step(0,[reading(1,"joined"),reading(2,"joined")],ids:[1,2])
        var childFailure = reading(1,"unknown")
        childFailure.report.state = "unavailable"; childFailure.report.complete = false
        childFailure.report.errors = [-25202]
        try check(!step(2,[childFailure,reading(2,"joined")],ids:[1,2]),"invalid child cannot stop")
        try check(!step(4,[reading(1,"unknown"),reading(2,"joined")],ids:[1,2]),"valid modal still vetoes exit")
        for t in [6.0,8,10,12,14] {
            try check(!step(t,[reading(1,"left"),reading(2,"preparing",gen:replacement)],ids:[1,2]),"reloading second room prevents stop \(t)")
        }
        try check(policy.confirmedDepartureCount == 1,"first room confirms despite second room reload")
        try check(!step(16,[redirected,reading(2,"joined",gen:replacement)],ids:[1,2]),"redirect receipt survives second room rejoin")
        for t in [18.0,20,22,24] { try check(!step(t,[redirected,reading(2,"left",gen:replacement)],ids:[1,2]),"final room waits full confirmation \(t)") }
        try check(step(26,[redirected,reading(2,"left",gen:replacement)],ids:[1,2]),"invalid child recovery then reload and redirect stops")
        for fault in ["prolongedChild","invalidDocument","foreignDocument","replacement"] {
            reset(); _ = step(0,[reading(1,"joined")]); var bad = childFailure
            if fault == "invalidDocument" { bad.report.documentValid = false }
            if fault == "foreignDocument" { bad.report.originalMeetDocument = false }
            if fault == "replacement" { bad.generation = replacement }
            for t in [2.0,4,6,8] { try check(!step(t,[bad]),"\(fault) child failure cannot stop \(t)") }
            for t in [10.0,12,14,16,18,20] { try check(!step(t,[reading(1,"left")]),"\(fault) child failure requires new joined \(t)") }
        }
        // 0.3.17: tab selection changed during an otherwise valid 93 ms scan.
        // This must veto the sample but allow a fresh same-document terminal.
        var selectionRace = reading(1,"unknown")
        selectionRace.report.complete = false; selectionRace.report.state = "unavailable"
        selectionRace.report.selectionChanged = true
        reset(); _ = step(0,[reading(1,"joined")])
        try check(!step(2,[selectionRace]),"selection race itself cannot stop")
        _ = step(4,[reading(1,"unknown")])
        for t in [6.0,8,10,12] { try check(!step(t,[reading(1,"left")]),"selection recovery needs eight seconds \(t)") }
        try check(step(14,[reading(1,"left")]),"same document recovers selection transition")
        for fault in ["budget","unknownFailure","invalidTab","prolongedSelection"] {
            reset(); _ = step(0,[reading(1,"joined")]); var bad = selectionRace
            if fault == "budget" { bad.report.budgetExceeded = true }
            if fault == "unknownFailure" { bad.report.selectionChanged = false }
            if fault == "invalidTab" { bad.report.tabValid = false }
            for t in [2.0,4,6,8] { try check(!step(t,[bad]),"\(fault) selection cannot stop \(t)") }
            for t in [10.0,12,14,16,18,20] { try check(!step(t,[reading(1,"left")]),"\(fault) selection requires new participation \(t)") }
        }
        // Real exclusive 0.3.15: complete inventory briefly fails after A
        // already left. B stays joined. Recovery must reconfirm A, not reuse a
        // receipt through uncertainty, then allow A's later home redirect.
        reset(); _ = step(0,[reading(1,"joined"),reading(2,"joined")],ids:[1,2])
        for t in [2.0,4,6,8,10] { _ = step(t,[reading(1,"left"),reading(2,"joined")],ids:[1,2]) }
        var incomplete = visual([1,2]); incomplete.complete = false; incomplete.errors = [-25202]
        let failed = integration.merge(incomplete,snapshot:nil,sessionID:"s",eligible:true,now:12,wall:12)
        try check(!policy.update(failed,sessionID:"s",eligible:true,now:12) && policy.confirmedDepartureCount == 0,
                  "inventory failure revokes receipt and never stops")
        for t in [14.0,16,18,20] {
            try check(!step(t,[reading(1,"left"),reading(2,"joined")],ids:[1,2]) && policy.confirmedDepartureCount == 0,
                      "recovered terminal needs all eight seconds \(t)")
        }
        _ = step(22,[reading(1,"left"),reading(2,"joined")],ids:[1,2])
        try check(policy.confirmedDepartureCount == 1,"fresh same-generation terminal reconfirms historical departure")
        for t in [24.0,26,28,30] { try check(!step(t,[redirected,reading(2,"left")],ids:[1,2]), "redirect still waits final room \(t)") }
        try check(step(32,[redirected,reading(2,"left")],ids:[1,2]),"inventory recovery then hidden redirect can finish")
        for fault in ["prolonged","untrusted","unknownError"] {
            reset(); _ = step(0,[reading(1,"joined")])
            for t in [2.0,4,6,8] {
                var bad = visual(); bad.complete = false; bad.errors = fault == "unknownError" ? [-1] : [-25202]
                bad.trusted = fault != "untrusted"
                let v = integration.merge(bad,snapshot:nil,sessionID:"s",eligible:true,now:t,wall:t)
                try check(!policy.update(v,sessionID:"s",eligible:true,now:t),"\(fault) inventory never stops \(t)")
            }
            for t in [10.0,12,14,16,18,20] { try check(!step(t,[reading(1,"left")]),"\(fault) inventory requires new participation \(t)") }
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: ["count": passed.count, "passed": passed, "realChromeTest": false], options: [.prettyPrinted]), as: UTF8.self))
    }
}
