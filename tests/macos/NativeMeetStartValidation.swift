import Foundation

enum NativeMeetStartValidation {
    static func run() throws {
        var passed: [String] = []
        func check(_ ok: Bool, _ name: String) throws {
            guard ok else { throw ProbeError.message("Native start: " + name) }; passed.append(name)
        }
        try NativeMeetFallbackValidation.run(check)
        let g = UUID(), other = UUID()
        func sample(_ states: [(Int, String?)], complete: Bool = true, trusted: Bool = true,
                    generation: UUID? = nil, closed: Set<Int> = []) -> NativeMeetVisualSample {
            var s = NativeMeetVisualSample(trusted: trusted); s.complete = complete
            s.tabs = states.map { NativeMeetTab(id: $0.0, selected: $0.1 != nil, state: $0.1, documentGeneration: generation ?? g) }
            s.closedTabIDs = closed; return s
        }
        let joined = sample([(1,"joined")]), left = sample([(1,"left")])
        var p = NativeMeetStartPolicy()
        func update(_ s: NativeMeetVisualSample, _ t: Double, enabled: Bool = true, occupied: Bool = false) -> Set<Int>? {
            p.update(s, now: t, wall: 1000+t, enabled: enabled, occupied: occupied)
        }
        for state: String? in ["preparing","unknown","other-document",nil,"left"] {
            p = NativeMeetStartPolicy()
            for t in [0.0,2,4,6] { try check(update(sample([(1,state)]), t) == nil, "no start for \(state ?? "hidden") at \(t)") }
        }
        p = NativeMeetStartPolicy()
        try check(update(joined,0) == nil && update(joined,1.999) == nil, "no start before two full seconds")
        let claim = update(joined,2) ?? []
        try check(claim == [1], "stable entry starts at exactly two seconds")
        try check(p.confirms(claim,now: 2,wall: 1002), "fresh native confirmation")
        try check(!p.confirms(claim,now: 6,wall: 1006), "stale confirmation denied")
        try check(!p.confirms(claim,now: 2,wall: 1010), "wall sleep denied")
        try check(update(joined,6) == nil, "no duplicate before occupied callback")
        p.suppress()
        try check(update(joined,8) == nil, "manual stop suppresses ongoing participation")
        for (t,state) in [(10.0,"preparing"),(12,"unknown"),(14,"joined"),(16,"joined"),(18,"joined")] {
            try check(update(sample([(1,state)]),t) == nil, "reload never rearms consumed participation \(t)")
        }
        for t in [20.0,22,24,26,28] { _ = update(left,t) }
        try check(update(joined,30) == nil && update(joined,32) == [1] && update(joined,34) == nil, "confirmed exit rearms next entry")
        p = NativeMeetStartPolicy(); _ = update(joined,0); _ = update(joined,1)
        try check(update(sample([(1,"joined")],generation: other),4) == nil, "new generation resets stability")
        try check(update(sample([(1,"joined")],generation: other),6) == [1], "new generation stabilizes independently")
        _ = update(joined,10)
        try check(!p.confirms([1],now: 10,wall: 1010), "pending start cannot confirm another document")
        try check(!p.confirms([1],now: 10,wall: 1010,allowReentry: true), "resume after reload needs stable participation")
        _ = update(joined,12,occupied: true)
        try check(!p.confirms([1],now: 12,wall: 1012,allowReentry: true), "resume still waits four seconds")
        _ = update(joined,14,occupied: true)
        try check(p.confirms([1],now: 14,wall: 1014,allowReentry: true), "explicit resume accepts reconfirmed participation")
        for bad in [sample([(1,"joined")],complete: false),sample([(1,"joined")],trusted: false),sample([(1,"joined"),(1,"joined")])] {
            p = NativeMeetStartPolicy(); _ = update(joined,0); _ = update(joined,1)
            try check(update(bad,4) == nil && !p.confirms([1],now: 4,wall: 1004), "invalid sample veto")
            try check(update(joined,6) == nil && update(joined,8) == [1] && update(joined,10) == nil, "invalid sample requires full confirmation")
        }
        p = NativeMeetStartPolicy(); _ = update(joined,0)
        try check(update(joined,20) == nil && update(joined,22) == [1] && update(joined,24) == nil, "time gap resets entry stability")
        p = NativeMeetStartPolicy(); _ = update(joined,0,occupied: true)
        try check(update(joined,2) == nil && update(joined,4) == nil, "manual capture consumes native entry")
        p = NativeMeetStartPolicy(); _ = update(joined,0,enabled: false)
        try check(update(joined,2) == nil && update(joined,4) == nil, "disabled mode does not start existing participation on toggle")
        p = NativeMeetStartPolicy(); _ = update(joined,0); _ = update(joined,2); _ = update(joined,4)
        _ = update(sample([(1,"joined"),(2,"joined")]),6,occupied: true)
        try check(update(sample([(2,"joined")],closed: [1]),8) == nil, "second meeting while recording is consumed")
        _ = update(sample([],closed: [1,2]),10)
        try check(update(sample([(3,"joined")]),12) == nil && update(sample([(3,"joined")]),14) == [3] && update(sample([(3,"joined")]),16) == nil, "new tab can start next session")
        for state: String? in ["preparing", "unknown", "other-document", nil, "left"] {
            p = NativeMeetStartPolicy()
            try check(update(joined,0) == nil && update(sample([(1,state)]),2) == nil,
                      "one joined reading followed by a lost control cannot start")
            try check(update(joined,4) == nil && update(joined,6) == [1],
                      "reconfirm after lost controls")
        }
        var unidentified = joined; unidentified.tabs[0].documentGeneration = nil
        p = NativeMeetStartPolicy()
        try check(update(unidentified,0) == nil && update(unidentified,2) == nil && update(unidentified,4) == nil, "document identity required")
        try check(PreferencesData().autoMeet, "new installations use native automation")
        for enabled in [true, false] {
            for legacy in [true, false] {
                let previous = try JSONSerialization.data(withJSONObject: [
                    "language": "fr", "autoMeet": enabled, "nativeStartMeet": legacy,
                    "nativeStopMeet": !legacy, "observeNativeMeet": false, "autoExport": false
                ])
                let prefs = try JSONDecoder().decode(PreferencesData.self, from: previous)
                try check(prefs.autoMeet == enabled && !prefs.autoExport && prefs.language == "fr",
                          "retain automation and unrelated preferences, enabled=\(enabled), legacy=\(legacy)")
                let next = try JSONEncoder().encode(prefs)
                let fields = try JSONSerialization.jsonObject(with: next) as! [String: Any]
                try check(fields["nativeStartMeet"] == nil && fields["nativeStopMeet"] == nil && fields["observeNativeMeet"] == nil,
                          "discard retired toggles")
                try check(try JSONDecoder().decode(PreferencesData.self, from: next) == prefs, "native preference round trip")
            }
        }
        print(try LibraryDatabase.encode(["passed":passed,"count":passed.count]))
    }
}
