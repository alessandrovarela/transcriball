import Foundation

enum NativeMeetFallbackValidation {
    static func run(_ check: (Bool, String) throws -> Void) throws {
        func index(_ scopes: [Int?], selected: Int = 1, match: Bool = true) -> Int? {
            NativeMeetAccessibility.documentIndex(selectedCount: selected, scopes: scopes) { _ in match }
        }
        try check(index([nil, 0]) == 1 && index([0, nil]) == 0, "same document survives an extra view")
        try check(index([nil, 0], match: false) == nil, "never seed from an ambiguous window")
        try check(index([0, 1]) == nil && index([nil, nil]) == nil, "no guess among documents")
        try check(index([0], selected: 2) == nil && index([0], selected: 0) == nil, "one selected tab required")
        let controls = MeetControlEvidence(microphone: true, camera: true, hangup: true)
        var view = NativeMeetVisualSample(trusted: true, controls: [controls])
        view.visibleJoinedRooms = ["ephemeral-key"]
        view.tabs = [NativeMeetTab(id: 1, selected: true, retainedState: "joined", roomIdentity: "ephemeral-key")]
        let generation = UUID()
        var report = HiddenDocumentReport(selected: true, tabValid: true, documentValid: true,
            originalMeetDocument: true, controls: controls, state: "joined")
        var integration = NativeHiddenMeetIntegration()
        func merge(_ t: Double, age: Double = 0) -> NativeMeetVisualSample {
            let snapshot = HiddenMeetSnapshot(uptime: t-age, wallTime: 100+t-age, trusted: true,
                readings: [HiddenMeetReading(tabID: 1, generation: generation, report: report)])
            return integration.merge(view, snapshot: snapshot, sessionID: "start",
                eligible: true, now: t, wall: 100+t, observationStart: 0)
        }
        var start = NativeMeetStartPolicy(requireRoomIdentity: true)
        try check(start.update(merge(1), now: 1, wall: 101, enabled: true, occupied: false) == nil &&
                  start.nextCheck(after: 1) == 3, "matched room schedules confirmation")
        try check(start.update(merge(3), now: 3, wall: 103, enabled: true, occupied: false) == [1], "start once after fresh proof")
        start.suppress(persist: true)
        try check(start.update(merge(6), now: 6, wall: 106, enabled: true, occupied: false) == nil &&
                  start.startReason(merge(6)) == "manual-stop", "honor intentional stops")
        try check(merge(8, age: 4).tabs[0].state == nil, "stale read rejected")
        let original = report
        for change in 0..<7 {
            report = original
            switch change {
            case 0: report.selected = false
            case 1: report.originalMeetDocument = false
            case 2: report.selectionChanged = true
            case 3: report.controls = MeetControlEvidence(join: true)
            case 4: report.complete = false
            case 5: report.budgetExceeded = true
            default: report.documentValid = false
            }
            try check(merge(9+Double(change)).tabs[0].state == nil, "reject conflicting retained evidence \(change)")
        }
        var prompt = NativeMeetFallback()
        prompt.update(view, now: 0, allowed: true)
        try check(prompt.deadline == 5 && !prompt.showing, "one fallback deadline")
        prompt.update(view, now: 4.9, allowed: true)
        try check(!prompt.showing, "no early reminder")
        prompt.update(view, now: 5, allowed: true)
        try check(prompt.showing && prompt.deadline == nil, "offer manual recording without polling")
        prompt.dismiss()
        prompt.update(view, now: 10, allowed: true)
        try check(!prompt.showing && prompt.deadline == nil, "no duplicate reminder")
        prompt.update(view, now: 11, allowed: false)
        try check(!prompt.showing && prompt.deadline == nil, "cancel on capture or suppression")
        prompt = NativeMeetFallback()
        view.complete = false
        prompt.update(view, now: 20, allowed: true)
        try check(prompt.deadline == nil, "untrusted or incomplete sample cannot prompt")
        view.complete = true
        view.controls = [MeetControlEvidence(join: true)]
        prompt.update(view, now: 21, allowed: true)
        try check(prompt.deadline == nil, "no lobby reminder")
        let text = String(decoding: try JSONEncoder().encode(view), as: UTF8.self)
        try check(!text.contains("ephemeral-key") && !text.contains("visibleJoinedRooms"), "no room keys in logs")
    }
}
