import Foundation

enum NativeExitReadGapValidation {
    static func run() throws -> [String] {
        var passed: [String] = []
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw ProbeError.message("Exit read gap: " + name) }
            passed.append(name)
        }
        let generation = UUID()
        func sample(_ state: String?, gap: Bool = false) -> NativeMeetVisualSample {
            var v = NativeMeetVisualSample(trusted: true)
            v.tabs = [.init(id: 1, selected: false, state: state, documentGeneration: generation, transientReadGap: gap)]
            return v
        }
        func armed() -> NativeMeetStopPolicy {
            var p = NativeMeetStopPolicy()
            _ = p.update(sample("joined"), sessionID: "s", eligible: true, now: 0)
            for t in [2.0,4] { _ = p.update(sample("left"), sessionID: "s", eligible: true, now: t) }
            return p
        }
        var p = armed()
        for t in [6.0,8,10] {
            try check(!p.update(sample(nil,gap:true),sessionID:"s",eligible:true,now:t),"gap never stops, even at deadline \(t)")
        }
        // Recovery beyond four seconds must start a full new countdown.
        try check(!p.update(sample("left"),sessionID:"s",eligible:true,now:12),"late terminal cannot inherit expired gap")
        for t in [14.0,16,18] { try check(!p.update(sample("left"),sessionID:"s",eligible:true,now:t),"expired gap needs fresh grace \(t)") }
        try check(p.update(sample("left"),sessionID:"s",eligible:true,now:20),"expired gap eventually confirms")
        p = armed()
        _ = p.update(sample(nil,gap:true),sessionID:"s",eligible:true,now:6)
        _ = p.update(sample(nil,gap:true),sessionID:"s",eligible:true,now:8)
        try check(p.update(sample("left"),sessionID:"s",eligible:true,now:10),"fresh terminal within four seconds preserves original deadline")
        try check(!p.update(sample("left"),sessionID:"s",eligible:true,now:12),"recovered stop emitted once")
        for kind in ["joined","preparing","unknown","unavailable","other-document","unmarked","generation","missing-generation","missing-tab","duplicate","untrusted","incomplete","lobby","sleep","new-session","disabled"] {
            p = armed(); var v = sample(nil,gap:true); var time = 8.0; var session = "s"; var eligible = true
            _ = p.update(v,sessionID:"s",eligible:true,now:6)
            switch kind {
            case "unmarked": v.tabs[0].transientReadGap = false
            case "generation": v.tabs[0].documentGeneration = UUID()
            case "missing-generation": v.tabs[0].documentGeneration = nil
            case "missing-tab": v.tabs = []
            case "duplicate": v.tabs.append(v.tabs[0])
            case "untrusted": v.trusted = false
            case "incomplete": v.complete = false
            case "lobby": var e = MeetControlEvidence(); e.join = true; v.controls = [e]
            case "sleep": time = 30
            case "new-session": session = "new"
            case "disabled": eligible = false
            default: v.tabs[0].state = kind
            }
            try check(!p.update(v,sessionID:session,eligible:eligible,now:time,wall:kind == "sleep" ? time + 60 : time),"\(kind) vetoes gap")
            try check(!p.update(sample("left"),sessionID:session,eligible:eligible,now:time+2),"\(kind) cannot finish old countdown")
        }
        p = armed()
        var two = sample(nil,gap:true); two.tabs.append(.init(id:2,selected:true,state:"joined",documentGeneration:UUID()))
        for t in [6.0,8,10] { try check(!p.update(two,sessionID:"s",eligible:true,now:t),"another meeting vetoes stop \(t)") }
        // Exercise enrichment and policy together: visual-to-hidden handoff,
        // selected-tab race and recognized AX read errors on the same document.
        for kind in ["selection", "selection-error", "cannot-complete", "invalid-child", "unknown", "preparing", "replacement", "budget", "unrecognized-error", "stale"] {
            var integration = NativeHiddenMeetIntegration(); var policy = NativeMeetStopPolicy()
            func step(_ t: Double, _ state: String, fault: Bool = false) -> Bool {
                var r = HiddenDocumentReport(); r.tabValid = true; r.documentValid = true
                r.originalMeetDocument = true; r.selected = false; r.state = state
                if state == "joined" { r.controls.hangup = true; r.controls.camera = true; r.controls.microphone = true }
                if state == "left" { r.controls.home = true; r.controls.hostEnded = true }
                var gen = generation; var age = 0.0
                if fault {
                    switch kind {
                    case "selection": r.selected = true
                    case "selection-error": r.complete = false; r.selectionChanged = true; r.state = "unavailable"
                    case "cannot-complete": r.complete = false; r.errors = [-25204]; r.state = "unavailable"
                    case "invalid-child": r.complete = false; r.errors = [-25202]; r.state = "unavailable"
                    case "unknown": r.state = "unknown"; r.controls = MeetControlEvidence()
                    case "preparing": r.state = "preparing"; r.controls = MeetControlEvidence(); r.controls.join = true
                    case "replacement": gen = UUID()
                    case "budget": r.complete = false; r.budgetExceeded = true; r.selectionChanged = true
                    case "unrecognized-error": r.complete = false; r.errors = [-1]
                    default: age = 4
                    }
                }
                var visual = NativeMeetVisualSample(trusted:true)
                visual.tabs = [.init(id:1,selected:false)]
                let snap = HiddenMeetSnapshot(uptime:t-age,wallTime:t-age,trusted:true,readings:[.init(tabID:1,generation:gen,report:r)])
                let merged = integration.merge(visual,snapshot:snap,sessionID:"s",eligible:true,now:t,wall:t)
                return policy.update(merged,sessionID:"s",eligible:true,now:t)
            }
            _ = step(0,"joined"); _ = step(2,"left"); _ = step(4,"left")
            try check(!step(6,"left",fault:true),"integration \(kind) never stops on failed read")
            try check(!step(8,"left"),"integration \(kind) waits minimum eight seconds")
            let expected = ["selection","selection-error","cannot-complete","invalid-child"].contains(kind)
            try check(step(10,"left") == expected,"integration \(kind) preserves only verified short gap")
        }
        return passed
    }
}
