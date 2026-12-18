import Foundation

enum NativeDepartureValidation {
    static func run() throws -> [String] {
        var passed: [String] = []
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw ProbeError.message("Confirmed departure: " + name) }
            passed.append(name)
        }
        let a = UUID(), b = UUID()
        func sample(_ first: String?, _ second: String?, generation: UUID? = nil) -> NativeMeetVisualSample {
            var v = NativeMeetVisualSample(trusted: true)
            v.tabs = [.init(id: 1, selected: false, state: first, documentGeneration: generation ?? a),
                      .init(id: 2, selected: true, state: second, documentGeneration: b)]
            return v
        }
        func armed() -> NativeMeetStopPolicy {
            var p = NativeMeetStopPolicy()
            _ = p.update(sample("joined", "joined"), sessionID: "s", eligible: true, now: 0)
            for t in [2.0,4,6,8,10] { _ = p.update(sample("left", "joined"), sessionID: "s", eligible: true, now: t) }
            return p
        }
        var p = armed()
        try check(p.confirmedDepartureCount == 1, "first room confirms independently while second is joined")
        for t in [12.0,14,16,18] {
            try check(!p.update(sample(nil,"joined"), sessionID:"s",eligible:true,now:t), "redirected room cannot stop remaining room at \(t)")
        }
        for t in stride(from: 20.0, through: 50, by: 2) {
            _ = p.update(sample(nil,"preparing"),sessionID:"s",eligible:true,now:t)
        }
        try check(p.confirmedDepartureCount == 1, "other room reconnect does not erase completed participation")
        _ = p.update(sample(nil,"joined"),sessionID:"s",eligible:true,now:52)
        for t in [54.0,56,58,60] {
            try check(!p.update(sample(nil,"left"),sessionID:"s",eligible:true,now:t), "last room still needs full confirmation at \(t)")
        }
        try check(p.update(sample(nil,"left"),sessionID:"s",eligible:true,now:62), "redirect plus reload of second room ends without closing either tab")
        try check(!p.update(sample(nil,"left"),sessionID:"s",eligible:true,now:64), "redirect receipt emits no duplicate stop")
        p = NativeMeetStopPolicy()
        _ = p.update(sample("joined","joined"),sessionID:"s",eligible:true,now:0)
        for t in [2.0,4,6] { _ = p.update(sample("left","joined"),sessionID:"s",eligible:true,now:t) }
        for t in stride(from:8.0,through:22,by:2) { _ = p.update(sample(nil,"left"),sessionID:"s",eligible:true,now:t) }
        try check(p.status == "tracking", "disappearance before eight seconds never confirms departure")
        for state in ["joined","preparing","unknown","unavailable"] {
            p = armed(); _ = p.update(sample(state,"joined"),sessionID:"s",eligible:true,now:12)
            try check(p.confirmedDepartureCount == 0, "\(state) revokes that tab departure")
            for t in stride(from:14.0,through:28,by:2) { _ = p.update(sample(nil,"left"),sessionID:"s",eligible:true,now:t) }
            try check(p.status == "tracking", "old receipt cannot stop after \(state)")
        }
        p = armed()
        let replacement = UUID()
        _ = p.update(sample(nil,"left",generation:replacement),sessionID:"s",eligible:true,now:12)
        try check(p.confirmedDepartureCount == 0 && p.status == "revalidate", "new document generation requires fresh participation")
        p = armed(); var v = sample(nil,"left"); v.tabs[0].documentGeneration = nil
        _ = p.update(v,sessionID:"s",eligible:true,now:12)
        try check(p.confirmedDepartureCount == 0, "missing retained-reader evidence revokes receipt")
        for kind in ["incomplete","untrusted","missing-tab","duplicate-tab","sleep","explicit-invalidation","new-session","manual"] {
            p = armed(); var v = sample(nil,"left"); var time = 12.0; var session = "s"; var eligible = true
            switch kind {
            case "incomplete": v.complete = false
            case "untrusted": v.trusted = false
            case "missing-tab": v.tabs.removeFirst()
            case "duplicate-tab": v.tabs.append(v.tabs[0])
            case "sleep": time = 60
            case "explicit-invalidation": p.invalidateEvidence()
            case "new-session": session = "new"
            default: eligible = false
            }
            try check(!p.update(v,sessionID:session,eligible:eligible,now:time,wall:kind == "sleep" ? time + 60 : time) && p.confirmedDepartureCount == 0,
                      "\(kind) cannot reuse a departure receipt")
        }
        return passed
    }
}
